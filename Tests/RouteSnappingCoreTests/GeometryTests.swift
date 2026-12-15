import CoreLocation
import Testing

@testable import RouteSnappingCore

@Suite("Geometry")
struct GeometryTests {
    /// An L: 10 m east, then 10 m north.
    let lLine = Venue.line([(0, 0), (10, 0), (10, 10)])

    @Test("Plane distances agree with Core Location to the centimetre", arguments: [0.0, 30.0, 57.0479, 70.0])
    func planeDistanceMatchesCoreLocation(latitude: Double) {
        let origin = CLLocationCoordinate2D(latitude: latitude, longitude: 10)
        let plane = LocalPlane(origin: origin)
        let originLocation = CLLocation(latitude: origin.latitude, longitude: origin.longitude)
        for (x, y) in [(200.0, 0.0), (0.0, 200.0), (-150.0, 120.0)] {
            let coordinate = plane.coordinate(for: PlanePoint(x: x, y: y))
            let expected = originLocation.distance(from: CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude))
            #expect(abs((x * x + y * y).squareRoot() - expected) < 0.01)
        }
    }

    @Test("Coordinates survive a round trip through the plane")
    func planeRoundTrip() {
        let coordinate = CLLocationCoordinate2D(latitude: 57.0491, longitude: 9.9211)
        let back = Venue.plane.coordinate(for: Venue.plane.point(for: coordinate))
        #expect(abs(back.latitude - coordinate.latitude) < 1e-12)
        #expect(abs(back.longitude - coordinate.longitude) < 1e-12)
    }

    @Test("Length is the sum of the segments")
    func length() {
        #expect(abs(lLine.length - 20) < 0.01)
    }

    @Test("Sequential duplicates are removed")
    func duplicatesRemoved() throws {
        let a = Venue.coordinate(0, 0)
        let b = Venue.coordinate(10, 0)
        let line = try #require(RouteLine(coordinates: [a, a, b, b, b], floorIndex: 1))
        #expect(line.coordinates.count == 2)
    }

    @Test("A coordinate that is not a real position makes no line")
    func invalidCoordinate() {
        let a = Venue.coordinate(0, 0)
        #expect(RouteLine(coordinates: [a, CLLocationCoordinate2D(latitude: .nan, longitude: 9)], floorIndex: 1) == nil)
        #expect(RouteLine(coordinates: [a, CLLocationCoordinate2D(latitude: 95, longitude: 9)], floorIndex: 1) == nil)
    }

    @Test("A preference picks the part of the line near its reference, up to its limit")
    func preference() throws {
        let uLine = Venue.line([(0, 0), (40, 0), (40, 3), (0, 3)])
        // 1 m from the return corridor (73 m along), 2 m from the outbound one (10 m along).
        let position = Venue.coordinate(10, 2)
        let near = RouteLine.Preference(reference: 10, weight: 0.5, tolerance: 3, limit: 5)
        #expect(abs(try #require(uLine.project(position, within: 0...uLine.length, preferring: near)).distanceAlong - 10) < 0.01)
        // With a limit below the 1 m difference, the closer part wins.
        let weak = RouteLine.Preference(reference: 10, weight: 0.5, tolerance: 3, limit: 0.5)
        #expect(abs(try #require(uLine.project(position, within: 0...uLine.length, preferring: weak)).distanceAlong - 73) < 0.01)
        // Within the tolerance nothing is preferred.
        let wide = RouteLine.Preference(reference: 10, weight: 0.5, tolerance: 100, limit: 5)
        #expect(abs(try #require(uLine.project(position, within: 0...uLine.length, preferring: wide)).distanceAlong - 73) < 0.01)
    }

    @Test("Fewer than two distinct points make no line")
    func tooFewPoints() {
        let a = Venue.coordinate(0, 0)
        #expect(RouteLine(coordinates: [], floorIndex: 1) == nil)
        #expect(RouteLine(coordinates: [a], floorIndex: 1) == nil)
        #expect(RouteLine(coordinates: [a, a], floorIndex: 1) == nil)
    }

    @Test(
        "Projection onto the line",
        arguments: [
            // x, y, expected distance along, expected offset
            (5.0, 3.0, 5.0, 3.0),  // beside the first segment
            (-4.0, 0.0, 0.0, 4.0),  // before the start
            (13.0, 14.0, 20.0, 5.0),  // past the end
            (12.0, -2.0, 10.0, 8.0.squareRoot()),  // outside the corner
            (7.0, 6.0, 16.0, 3.0),  // beside the second segment
        ])
    func projection(x: Double, y: Double, distanceAlong: Double, offset: Double) {
        let projection = lLine.project(Venue.coordinate(x, y))
        #expect(abs(projection.distanceAlong - distanceAlong) < 0.01)
        #expect(abs(projection.offset - offset) < 0.01)
        #expect(abs(lLine.project(projection.coordinate).offset) < 0.01)
    }

    @Test("A window keeps the projection on its part of the line")
    func windowedProjection() throws {
        let uLine = Venue.line([(0, 0), (40, 0), (40, 3), (0, 3)])
        let position = Venue.coordinate(10, 2)

        // The whole line: the return corridor is nearer.
        let anywhere = uLine.project(position)
        #expect(abs(anywhere.distanceAlong - 73) < 0.01)
        #expect(abs(anywhere.offset - 1) < 0.01)

        // Only the first 20 m: the outbound corridor.
        let nearby = try #require(uLine.project(position, within: 0...20))
        #expect(abs(nearby.distanceAlong - 10) < 0.01)
        #expect(abs(nearby.offset - 2) < 0.01)

        // A window that clips a segment projects onto the clipped part only.
        let clipped = try #require(uLine.project(Venue.coordinate(30, 0), within: 0...20))
        #expect(abs(clipped.distanceAlong - 20) < 0.01)
    }

    @Test("A window beyond the line finds nothing")
    func windowMissesLine() {
        #expect(lLine.project(Venue.coordinate(0, 0), within: 100...200) == nil)
    }

    @Test("Points along the line, clamped to its ends")
    func coordinateAtDistance() {
        #expect(Venue.distance(lLine.coordinate(atDistance: 15), Venue.coordinate(10, 5)) < 0.01)
        #expect(Venue.distance(lLine.coordinate(atDistance: 10), Venue.coordinate(10, 0)) < 0.01)
        #expect(Venue.distance(lLine.coordinate(atDistance: -5), Venue.coordinate(0, 0)) < 0.01)
        #expect(Venue.distance(lLine.coordinate(atDistance: 1000), Venue.coordinate(10, 10)) < 0.01)
    }
}
