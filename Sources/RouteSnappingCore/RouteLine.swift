import CoreLocation

/// The route line a position is snapped to: one floor's polyline, as the directions renderer draws it.
public struct RouteLine: Sendable {
    /// The closest point on the line to some position.
    public struct Projection: Sendable {
        /// The closest point on the line.
        public let coordinate: CLLocationCoordinate2D
        /// How far along the line that point is, in metres from its first point.
        public let distanceAlong: Double
        /// The distance from the position to that point, in metres.
        public let offset: Double
    }

    /// The line's points, with sequential duplicates removed.
    public let coordinates: [CLLocationCoordinate2D]
    /// The floor the line is on.
    public let floorIndex: Int
    /// The line's length in metres.
    public var length: Double { cumulativeDistances[cumulativeDistances.count - 1] }

    private let plane: LocalPlane
    private let points: [PlanePoint]
    /// Distance along the line at each point; the first is `0`.
    private let cumulativeDistances: [Double]

    /// Creates a line, or `nil` when a coordinate is not a valid position, or fewer than two distinct points
    /// remain after removing sequential duplicates.
    public init?(coordinates: [CLLocationCoordinate2D], floorIndex: Int) {
        guard coordinates.allSatisfy(CLLocationCoordinate2DIsValid) else { return nil }
        var unique: [CLLocationCoordinate2D] = []
        unique.reserveCapacity(coordinates.count)
        for coordinate in coordinates where unique.last.map({ !$0.isSameLocation(as: coordinate) }) ?? true {
            unique.append(coordinate)
        }
        guard unique.count >= 2 else { return nil }

        let plane = LocalPlane(origin: unique[0])
        let points = unique.map(plane.point(for:))
        var cumulative = [0.0]
        cumulative.reserveCapacity(points.count)
        for index in 1..<points.count {
            cumulative.append(cumulative[index - 1] + (points[index] - points[index - 1]).length)
        }

        self.coordinates = unique
        self.floorIndex = floorIndex
        self.plane = plane
        self.points = points
        self.cumulativeDistances = cumulative
    }

    /// The closest point on the whole line.
    public func project(_ coordinate: CLLocationCoordinate2D) -> Projection {
        // The full range always overlaps the line, so there is always a result.
        project(coordinate, within: 0...length) ?? Projection(coordinate: coordinates[0], distanceAlong: 0, offset: .infinity)
    }

    /// A preference for the part of the line near a distance along it, used when two parts are about equally
    /// close to a position, such as the two sides of a U-turn.
    ///
    /// A segment's point further than ``tolerance`` from ``reference`` along the line is treated as ``weight``
    /// metres further away per metre beyond the tolerance, up to ``limit`` metres. Parts within the tolerance
    /// compete on distance alone, as the two sides of a corner should, and a part that is closer by more
    /// than the limit always wins.
    public struct Preference: Sendable {
        public var reference: Double
        public var weight: Double
        public var tolerance: Double
        public var limit: Double

        public init(reference: Double, weight: Double, tolerance: Double, limit: Double) {
            self.reference = reference
            self.weight = weight
            self.tolerance = tolerance
            self.limit = limit
        }

        func penalty(atDistance distanceAlong: Double) -> Double {
            min(weight * max(0, abs(distanceAlong - reference) - tolerance), limit)
        }
    }

    /// The closest point on the part of the line between two distances along it, or `nil` when the range
    /// misses the line. With a `preference`, the segment is chosen by distance plus the preference's penalty;
    /// the point returned is still the closest point on the chosen segment.
    public func project(_ coordinate: CLLocationCoordinate2D, within range: ClosedRange<Double>, preferring preference: Preference? = nil) -> Projection? {
        let lower = max(range.lowerBound, 0)
        let upper = min(range.upperBound, length)
        guard lower <= upper else { return nil }

        let target = plane.point(for: coordinate)
        var best: (point: PlanePoint, distanceAlong: Double, offset: Double, cost: Double)?
        for index in 0..<(points.count - 1) {
            let segmentStart = cumulativeDistances[index]
            let segmentEnd = cumulativeDistances[index + 1]
            guard segmentEnd >= lower, segmentStart <= upper else { continue }
            let segmentLength = segmentEnd - segmentStart
            guard segmentLength > 0 else { continue }

            // Clip the segment to the range, then project onto the clipped part.
            let a = points[index]
            let direction = points[index + 1] - a
            let minT = max(0, (lower - segmentStart) / segmentLength)
            let maxT = min(1, (upper - segmentStart) / segmentLength)
            let t = min(max((target - a).dot(direction) / (segmentLength * segmentLength), minT), maxT)
            let point = PlanePoint(x: a.x + direction.x * t, y: a.y + direction.y * t)
            let offset = (target - point).length
            let distanceAlong = segmentStart + t * segmentLength
            let cost = offset + (preference?.penalty(atDistance: distanceAlong) ?? 0)
            if cost < best?.cost ?? .infinity {
                best = (point, distanceAlong, offset, cost)
            }
        }
        return best.map { Projection(coordinate: plane.coordinate(for: $0.point), distanceAlong: $0.distanceAlong, offset: $0.offset) }
    }

    /// The point a given distance along the line, clamped to its ends.
    public func coordinate(atDistance distance: Double) -> CLLocationCoordinate2D {
        let clamped = min(max(distance, 0), length)
        // The last segment whose start is at or before the distance.
        var index = 0
        while index < points.count - 2, cumulativeDistances[index + 1] <= clamped {
            index += 1
        }
        let segmentLength = cumulativeDistances[index + 1] - cumulativeDistances[index]
        let t = segmentLength > 0 ? (clamped - cumulativeDistances[index]) / segmentLength : 0
        let a = points[index]
        let b = points[index + 1]
        return plane.coordinate(for: PlanePoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t))
    }
}

extension RouteLine: Equatable {
    public static func == (lhs: RouteLine, rhs: RouteLine) -> Bool {
        lhs.floorIndex == rhs.floorIndex
            && lhs.coordinates.count == rhs.coordinates.count
            && zip(lhs.coordinates, rhs.coordinates).allSatisfy { $0.isSameLocation(as: $1) }
    }
}

extension CLLocationCoordinate2D {
    func isSameLocation(as other: CLLocationCoordinate2D) -> Bool {
        latitude == other.latitude && longitude == other.longitude
    }
}
