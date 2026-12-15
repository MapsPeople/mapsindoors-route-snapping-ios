import CoreLocation
import Foundation

@testable import RouteSnappingCore

/// Seeded random numbers (SplitMix64), so a generated walk is the same on every run.
struct SeededRandom: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    /// A normally distributed value (Box–Muller).
    mutating func normal(sigma: Double) -> Double {
        let u1 = Double.random(in: Double.ulpOfOne..<1, using: &self)
        let u2 = Double.random(in: 0..<1, using: &self)
        return sigma * (-2 * log(u1)).squareRoot() * cos(2 * .pi * u2)
    }
}

/// A made-up venue: positions are given in metres east (`x`) and north (`y`) of an origin.
enum Venue {
    static let origin = CLLocationCoordinate2D(latitude: 57.0479, longitude: 9.9187)
    static let plane = LocalPlane(origin: origin)
    static let floor = 1

    static func coordinate(_ x: Double, _ y: Double) -> CLLocationCoordinate2D {
        plane.coordinate(for: PlanePoint(x: x, y: y))
    }

    static func point(_ coordinate: CLLocationCoordinate2D) -> PlanePoint {
        plane.point(for: coordinate)
    }

    static func line(_ points: [(Double, Double)], floor: Int = floor) -> RouteLine {
        guard let line = RouteLine(coordinates: points.map { coordinate($0.0, $0.1) }, floorIndex: floor) else {
            preconditionFailure("A test line needs two distinct points")
        }
        return line
    }

    static func fix(_ x: Double, _ y: Double, t: Double, floor: Int = floor) -> PositionFix {
        PositionFix(coordinate: coordinate(x, y), floorIndex: floor, time: Date(timeIntervalSince1970: 1_765_000_000 + t))
    }

    /// The distance in metres between two coordinates, on the venue plane.
    static func distance(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Double {
        (point(a) - point(b)).length
    }
}

/// A walk past a route, with positioning noise and faults, turned into a ``SnapTrace``.
struct WalkScenario {
    var name: String
    /// The route line, in venue metres.
    var route: [(Double, Double)]
    /// Where the user walks, in venue metres.
    var walk: [(Double, Double)]
    var speed = 1.3
    var interval = 1.0
    /// Positioning noise per axis, in metres.
    var sigma = 2.0
    var seed: UInt64 = 1
    /// Extra offsets added to single positions, by position index.
    var outliers: [Int: (Double, Double)] = [:]
    /// Positions reported one floor up.
    var wrongFloor: Range<Int>?
    /// Positions that never arrive.
    var dropped: Range<Int>?
    /// Sends every position twice, as a compass update would.
    var repeatsEachFix = false

    func trace() -> SnapTrace {
        let walkLine = Venue.line(walk)
        let count = Int(walkLine.length / (speed * interval)) + 1
        var random = SeededRandom(seed: seed)
        var trace = SnapTrace(name: name)
        trace.lines = [
            SnapTrace.Line(
                floorIndex: Venue.floor,
                points: route.map { pair in
                    let coordinate = Venue.coordinate(pair.0, pair.1)
                    return [coordinate.latitude, coordinate.longitude]
                })
        ]
        var truth: [[Double]] = []

        for index in 0..<count {
            let truePoint = Venue.point(walkLine.coordinate(atDistance: Double(index) * speed * interval))
            // Draw the noise even for dropped positions, so dropping does not change the others.
            var x = truePoint.x + random.normal(sigma: sigma)
            var y = truePoint.y + random.normal(sigma: sigma)
            if dropped?.contains(index) == true { continue }
            if let outlier = outliers[index] {
                x += outlier.0
                y += outlier.1
            }
            let floor = wrongFloor?.contains(index) == true ? Venue.floor + 1 : Venue.floor
            let measured = Venue.coordinate(x, y)
            let trueCoordinate = Venue.coordinate(truePoint.x, truePoint.y)
            let t = 1_765_000_000 + Double(index) * interval
            for repeatIndex in 0..<(repeatsEachFix ? 2 : 1) {
                trace.fixes.append(SnapTrace.Fix(t: t + Double(repeatIndex) * 0.2, lat: measured.latitude, lng: measured.longitude, floor: floor, accuracy: 10, line: 0))
                truth.append([trueCoordinate.latitude, trueCoordinate.longitude])
            }
        }
        trace.truth = truth
        return trace
    }
}

/// Routes and walks used by several tests, in venue metres.
enum Scenarios {
    /// An L-shaped route, walked as drawn.
    static func followRoute(sigma: Double, seed: UInt64 = 1) -> WalkScenario {
        let route = [(0.0, 0.0), (60.0, 0.0), (60.0, 40.0)]
        return WalkScenario(name: "Follow route, sigma \(sigma)", route: route, walk: route, sigma: sigma, seed: seed)
    }

    /// A straight route, with a walk up a side corridor and back half way along.
    static func detour(sigma: Double, seed: UInt64 = 1) -> WalkScenario {
        WalkScenario(name: "Detour, sigma \(sigma)", route: [(0, 0), (60, 0)], walk: [(0, 0), (20, 0), (20, 30), (20, 0), (60, 0)], sigma: sigma, seed: seed)
    }

    /// A route out along a corridor and back along a parallel one 3 m away.
    static func uTurn(sigma: Double, seed: UInt64 = 1) -> WalkScenario {
        let route = [(0.0, 0.0), (40.0, 0.0), (40.0, 3.0), (0.0, 3.0)]
        return WalkScenario(name: "U-turn, sigma \(sigma)", route: route, walk: route, sigma: sigma, seed: seed)
    }
}
