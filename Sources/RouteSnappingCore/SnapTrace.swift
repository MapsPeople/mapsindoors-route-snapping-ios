import CoreLocation
import Foundation

/// A recorded walk: the route lines that were shown, and the raw positions received.
///
/// Recorded in the field with `SnapTraceRecorder`, then replayed with ``replay(configuration:)`` to tune a
/// ``SnapConfiguration`` or to test the snapping without walking the building again.
public struct SnapTrace: Codable, Sendable {
    /// A route line as it was shown. Points are `[latitude, longitude]`.
    public struct Line: Codable, Sendable {
        public var floorIndex: Int
        public var points: [[Double]]

        public init(floorIndex: Int, points: [[Double]]) {
            self.floorIndex = floorIndex
            self.points = points
        }
    }

    /// One raw position.
    public struct Fix: Codable, Sendable {
        /// Seconds since 1970.
        public var t: Double
        public var lat: Double
        public var lng: Double
        public var floor: Int
        public var accuracy: Double?
        /// Index into ``SnapTrace/lines`` of the line shown at this position, or `nil` when none was.
        public var line: Int?

        public init(t: Double, lat: Double, lng: Double, floor: Int, accuracy: Double? = nil, line: Int? = nil) {
            self.t = t
            self.lat = lat
            self.lng = lng
            self.floor = floor
            self.accuracy = accuracy
            self.line = line
        }
    }

    /// Optional pass marks for a trace, checked by the tests.
    public struct Expectations: Codable, Sendable {
        /// The smallest share of positions that should end up on the line, from `0` to `1`.
        public var minSnappedShare: Double?
        /// The most switches between on and off the line per 100 positions.
        public var maxTransitionsPer100: Double?

        public init(minSnappedShare: Double? = nil, maxTransitionsPer100: Double? = nil) {
            self.minSnappedShare = minSnappedShare
            self.maxTransitionsPer100 = maxTransitionsPer100
        }
    }

    public var name: String
    public var notes: String?
    public var lines: [Line] = []
    public var fixes: [Fix] = []
    /// Where the user really was at each position, `[latitude, longitude]`. Only known for generated traces.
    public var truth: [[Double]]?
    public var expect: Expectations?

    public init(name: String, notes: String? = nil) {
        self.name = name
        self.notes = notes
    }

    /// Adds a position, and the line shown with it when that line is new.
    ///
    /// Pass `startsNewLine` as `true` when the snapping started afresh with this position, even on a line with
    /// the same points as the one before; ``replay(configuration:)`` then starts afresh there too.
    public mutating func append(_ fix: PositionFix, accuracy: Double?, line: RouteLine?, startsNewLine: Bool = false) {
        var lineIndex: Int?
        if let line {
            if !startsNewLine, let last = lines.last, last.matches(line) {
                lineIndex = lines.count - 1
            } else {
                lines.append(Line(floorIndex: line.floorIndex, points: line.coordinates.map { [$0.latitude, $0.longitude] }))
                lineIndex = lines.count - 1
            }
        }
        fixes.append(Fix(t: fix.time.timeIntervalSince1970, lat: fix.coordinate.latitude, lng: fix.coordinate.longitude, floor: fix.floorIndex, accuracy: accuracy, line: lineIndex))
    }

    /// The route line at an index of ``lines``, or `nil` when a point is not a `[latitude, longitude]` pair or
    /// the line has fewer than two distinct points.
    public func routeLine(at index: Int) -> RouteLine? {
        guard lines.indices.contains(index) else { return nil }
        let line = lines[index]
        let coordinates = line.points.compactMap(Self.coordinate)
        guard coordinates.count == line.points.count else { return nil }
        return RouteLine(coordinates: coordinates, floorIndex: line.floorIndex)
    }

    /// Runs every position through a ``RouteSnapper``, starting a new one whenever the shown line changes,
    /// as the position provider does. Returns one result per position.
    public func replay(configuration: SnapConfiguration = SnapConfiguration()) -> [SnapResult] {
        let routeLines = lines.indices.map(routeLine(at:))
        var currentLine: Int?
        var snapper = RouteSnapper(line: nil, configuration: configuration)
        return fixes.map { fix in
            if fix.line != currentLine {
                currentLine = fix.line
                snapper = RouteSnapper(line: fix.line.flatMap { routeLines.indices.contains($0) ? routeLines[$0] : nil }, configuration: configuration)
            }
            return snapper.snap(fix.positionFix)
        }
    }

    public static func decode(from data: Data) throws -> SnapTrace {
        try JSONDecoder().decode(SnapTrace.self, from: data)
    }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(self)
    }

    static func coordinate(_ pair: [Double]) -> CLLocationCoordinate2D? {
        guard pair.count == 2 else { return nil }
        return CLLocationCoordinate2D(latitude: pair[0], longitude: pair[1])
    }
}

extension SnapTrace.Line {
    /// Whether this is the given line: the same floor and points.
    func matches(_ line: RouteLine) -> Bool {
        floorIndex == line.floorIndex
            && points.count == line.coordinates.count
            && zip(points, line.coordinates).allSatisfy { $0.count == 2 && $0[0] == $1.latitude && $0[1] == $1.longitude }
    }
}

extension SnapTrace.Fix {
    public var positionFix: PositionFix {
        PositionFix(coordinate: CLLocationCoordinate2D(latitude: lat, longitude: lng), floorIndex: floor, time: Date(timeIntervalSince1970: t))
    }
}
