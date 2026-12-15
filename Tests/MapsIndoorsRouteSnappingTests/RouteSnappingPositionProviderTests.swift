import CoreLocation
import Foundation
import MapsIndoors
import MapsIndoorsCore
import RouteSnappingCore
import Testing
import UIKit

@testable import MapsIndoorsRouteSnapping

/// Positions in metres east (`x`) and north (`y`) of an origin.
private enum Place {
    static let origin = CLLocationCoordinate2D(latitude: 57.0479, longitude: 9.9187)
    static let metresPerDegreeLatitude = 111_320.0
    static let metresPerDegreeLongitude = 111_320.0 * cos(origin.latitude * .pi / 180)

    static func coordinate(_ x: Double, _ y: Double) -> CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: origin.latitude + y / metresPerDegreeLatitude, longitude: origin.longitude + x / metresPerDegreeLongitude)
    }

    static func distance(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Double {
        let dx = (a.longitude - b.longitude) * metresPerDegreeLongitude
        let dy = (a.latitude - b.latitude) * metresPerDegreeLatitude
        return (dx * dx + dy * dy).squareRoot()
    }

    static func json(_ x: Double, _ y: Double, floor: Int) -> String {
        let c = coordinate(x, y)
        return #"{"lat": \#(c.latitude), "lng": \#(c.longitude), "zLevel": \#(floor)}"#
    }
}

/// A route with two legs: on floor 1, 20 m east then 20 m north (in two steps, with a repeated point), and on
/// floor 2, 20 m east.
private func makeRoute() throws -> MPRoute {
    let json = """
        {"legs": [
          {"end_location": \(Place.json(20, 20, floor: 1)),
           "steps": [
             {"geometry": [\(Place.json(0, 0, floor: 1)), \(Place.json(20, 0, floor: 1))]},
             {"geometry": [\(Place.json(20, 0, floor: 1)), \(Place.json(20, 20, floor: 1))]}
           ]},
          {"end_location": \(Place.json(40, 20, floor: 2)),
           "steps": [
             {"geometry": [\(Place.json(20, 20, floor: 2)), \(Place.json(40, 20, floor: 2))]}
           ]}
        ]}
        """
    return try JSONDecoder().decode(MPRouteInternal.self, from: Data(json.utf8))
}

final class FakeUpstream: NSObject, MPPositionProvider, @unchecked Sendable {
    weak var delegate: MPPositionProviderDelegate?
    var latestPosition: MPPositionResult?
}

final class CollectingDelegate: NSObject, MPPositionProviderDelegate, @unchecked Sendable {
    var positions: [MPPositionResult] = []

    func onPositionUpdate(position: MPPositionResult) {
        positions.append(position)
    }
}

/// A directions renderer that only holds the state the provider reads. `render()` and `clear()` set
/// `isRouteShown` as the SDK's renderer does.
final class FakeRenderer: NSObject, MPDirectionsRenderer, @unchecked Sendable {
    var contextualInfoSettings: MPContextualInfoSettings?
    weak var delegate: MPDirectionsRendererDelegate?
    var fitBounds = true
    var showRouteLegButtons = true
    var fitMode: MPCameraViewFitMode = .firstStepAligned
    var isRouteShown = false
    var isRouteVisible = true
    var padding = UIEdgeInsets.zero
    var pathColor: UIColor?
    var backgroundColor: UIColor?
    var options = MPDirectionsRendererOptions()
    var route: MPRoute?
    var routeLegIndex = 0
    var routeStepIndex = 0
    var animationDuration: TimeInterval = 0
    var defaultRouteStopIcon: MPRouteStopIconProvider?

    func animate(duration: TimeInterval) {}
    func clear() { isRouteShown = false }
    func finishGuidance() {}
    func finishGuidance(usagePercentage: Double) {}
    func nextLeg() -> Bool { false }
    func previousLeg() -> Bool { false }
    func nextStep() -> Bool { false }
    func previousStep() -> Bool { false }
    func update() {}
    func render() { isRouteShown = route != nil }
    func render(stopIcons: [Int: MPRouteStopIconProvider]) { render() }
}

/// Lets the main queue run what is already on it; the provider handles positions there.
private func drainMainQueue() async {
    await withCheckedContinuation { continuation in
        DispatchQueue.main.async { continuation.resume() }
    }
}

@MainActor
@Suite("Route snapping position provider")
struct RouteSnappingPositionProviderTests {
    let upstream = FakeUpstream()
    let output = CollectingDelegate()
    let renderer = FakeRenderer()
    let provider: RouteSnappingPositionProvider
    let route: MPRoute

    init() throws {
        provider = RouteSnappingPositionProvider(upstream: upstream)
        provider.delegate = output
        provider.directionsRenderer = renderer
        route = try makeRoute()
    }

    /// Puts the fake renderer in the state a real one has with this route and leg on the map.
    func show(_ route: MPRoute?, leg: Int = 0, isVisible: Bool = true) {
        renderer.route = route
        renderer.routeLegIndex = leg
        renderer.isRouteVisible = isVisible
        renderer.render()
    }

    /// Sends a position through the upstream provider's delegate and returns what came out.
    @discardableResult
    func send(_ x: Double, _ y: Double, floor: Int = 1, accuracy: Double = 7, bearing: Double = 90, timestamp: Date? = nil) async throws -> MPPositionResult {
        let position = MPPositionResult(coordinate: Place.coordinate(x, y), floorIndex: floor, accuracy: accuracy, bearing: bearing, timestamp: timestamp)
        let delegate = try #require(upstream.delegate)
        delegate.onPositionUpdate(position: position)
        await drainMainQueue()
        return try #require(output.positions.last)
    }

    func isAt(_ position: MPPositionResult, _ x: Double, _ y: Double) -> Bool {
        Place.distance(position.coordinate, Place.coordinate(x, y)) < 0.05
    }

    @Test("It becomes the upstream provider's delegate")
    func becomesUpstreamDelegate() {
        #expect(upstream.delegate === provider)
    }

    @Test("A leg's line is its steps joined, on the leg's floor")
    func lineFromLeg() throws {
        let line = try #require(RouteLine(leg: route.legs[0]))
        #expect(line.coordinates.count == 3)
        #expect(line.floorIndex == 1)
        #expect(abs(line.length - 40) < 0.2)
        #expect(try #require(RouteLine(leg: route.legs[1])).floorIndex == 2)
    }

    @Test("Without a shown route, positions pass through with all their values")
    func passesThroughWithoutRoute() async throws {
        let timestamp = Date(timeIntervalSince1970: 1_765_000_000)
        let result = try await send(10, 3, floor: 1, accuracy: 7, bearing: 45, timestamp: timestamp)
        #expect(isAt(result, 10, 3))
        #expect(result.floorIndex == 1)
        #expect(result.accuracy == 7)
        #expect(result.bearing == 45)
        #expect(result.timestamp == timestamp)
    }

    @Test("A position near the shown leg is snapped; floor, accuracy and bearing are kept")
    func snapsToShownLeg() async throws {
        show(route)
        let result = try await send(10, 3, accuracy: 10, bearing: 90)
        #expect(isAt(result, 10, 0))
        #expect(result.floorIndex == 1)
        #expect(result.accuracy == 10)
        #expect(result.bearing == 90)
        #expect(provider.latestPosition === result)
    }

    @Test("Changing a position after reporting it does not change what was sent on")
    func copiesBeforeHopping() async throws {
        let position = MPPositionResult(coordinate: Place.coordinate(10, 3), floorIndex: 1, accuracy: 7, bearing: 0)
        let delegate = try #require(upstream.delegate)
        delegate.onPositionUpdate(position: position)
        position.coordinate = Place.coordinate(50, 50)
        position.floorIndex = 3
        await drainMainQueue()
        let result = try #require(output.positions.last)
        #expect(result !== position)
        #expect(isAt(result, 10, 3))
        #expect(result.floorIndex == 1)
    }

    @Test("Every position sent on is a new object")
    func newObjectEachTime() async throws {
        show(route)
        let first = try await send(10, 1)
        let second = try await send(10, 1)
        #expect(first !== second)
    }

    @Test("A leg on another floor stops the snapping on this floor")
    func legChange() async throws {
        show(route, leg: 0)
        #expect(isAt(try await send(10, 3), 10, 0))
        show(route, leg: 1)
        #expect(isAt(try await send(10, 3), 10, 3))
    }

    @Test("A hidden or cleared route is not snapped to")
    func hiddenOrCleared() async throws {
        show(route, isVisible: false)
        #expect(isAt(try await send(10, 3), 10, 3))
        show(route)
        #expect(isAt(try await send(11, 3), 11, 0))
        renderer.clear()
        #expect(isAt(try await send(12, 3), 12, 3))
    }

    @Test("A new route starts the snapping afresh")
    func routeSwapResets() async throws {
        show(route)
        _ = try await send(10, 0)
        // One far position while snapped holds the dot on the line.
        #expect(isAt(try await send(12, 11), 10, 0))
        // The same far place on a new route: a fresh snapper is free and leaves it raw.
        show(try makeRoute())
        #expect(isAt(try await send(12, 11.5), 12, 11.5))
    }

    @Test("New tuning values start the snapping afresh")
    func configurationChangeResets() async throws {
        show(route)
        _ = try await send(10, 0)
        #expect(isAt(try await send(12, 11), 10, 0))
        provider.configuration = SnapConfiguration(snapDistance: 4)
        #expect(isAt(try await send(12, 11.5), 12, 11.5))
    }

    @Test("Turned off, positions pass through; turned on again, the snapping starts afresh")
    func disabled() async throws {
        show(route)
        _ = try await send(10, 0)
        provider.isEnabled = false
        #expect(isAt(try await send(11, 3), 11, 3))
        provider.isEnabled = true
        // A fresh snapper is free: 11 m from the line stays raw, where the old one would have held the dot at 10.
        #expect(isAt(try await send(12, 11), 12, 11))
        #expect(isAt(try await send(13, 3), 13, 0))
    }

    @Test("Odd tuning values are corrected, not a crash")
    func oddConfiguration() async throws {
        show(route)
        provider.configuration = SnapConfiguration(snapDistance: .nan, releaseDistance: -1, releaseCount: 0, maxBacktrack: -20, lookAhead: -50, maxWalkingSpeed: .infinity)
        #expect(isAt(try await send(10, 3), 10, 0))
        #expect(isAt(try await send(11, 3), 11, 0))
    }

    @Test("The delegate and the latest position can be read and set off the main thread")
    func propertiesOffMain() async throws {
        show(route)
        let sent = try await send(10, 3)
        let provider = provider
        let (latest, delegate): (MPPositionResult?, MPPositionProviderDelegate?) = await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                nonisolated(unsafe) let values = (provider.latestPosition, provider.delegate)
                continuation.resume(returning: values)
            }
        }
        #expect(latest === sent)
        #expect(delegate === output)

        let other = CollectingDelegate()
        await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                provider.delegate = other
                continuation.resume()
            }
        }
        let count = output.positions.count
        upstream.delegate?.onPositionUpdate(position: MPPositionResult(coordinate: Place.coordinate(11, 3), floorIndex: 1, accuracy: 7, bearing: 0))
        await drainMainQueue()
        #expect(other.positions.count == 1)
        #expect(output.positions.count == count)
    }

    @Test("The shown leg needs a shown, visible route and a leg in range")
    func shownLegRules() throws {
        #expect(ShownLeg(route: route, legIndex: 0, isShown: true, isVisible: true) != nil)
        #expect(ShownLeg(route: nil, legIndex: 0, isShown: true, isVisible: true) == nil)
        #expect(ShownLeg(route: route, legIndex: 0, isShown: false, isVisible: true) == nil)
        #expect(ShownLeg(route: route, legIndex: 0, isShown: true, isVisible: false) == nil)
        #expect(ShownLeg(route: route, legIndex: 2, isShown: true, isVisible: true) == nil)
    }

    @Test("It follows the renderer: a route set but not rendered, rendered, hidden, another leg, cleared")
    func readsRenderer() async throws {
        renderer.route = route
        #expect(isAt(try await send(10, 3), 10, 3), "set but not rendered: not shown")
        renderer.render()
        #expect(isAt(try await send(11, 3), 11, 0))
        renderer.isRouteVisible = false
        #expect(isAt(try await send(12, 3), 12, 3))
        renderer.isRouteVisible = true
        renderer.routeLegIndex = 1
        #expect(isAt(try await send(13, 3), 13, 3), "leg 1 is on floor 2")
        renderer.routeLegIndex = 0
        #expect(isAt(try await send(14, 3), 14, 0))
        renderer.clear()
        #expect(isAt(try await send(15, 3), 15, 3))
    }

    @Test("The renderer reference is weak: a released renderer stops the snapping")
    func rendererIsWeak() async throws {
        do {
            let renderer = FakeRenderer()
            renderer.route = route
            renderer.render()
            provider.directionsRenderer = renderer
            #expect(isAt(try await send(10, 3), 10, 0))
        }
        #expect(provider.directionsRenderer == nil)
        #expect(isAt(try await send(11, 3), 11, 3))
    }

    @Test("Repeated positions with a new bearing keep the snapped coordinate, update the bearing, and do not count again")
    func compassTicks() async throws {
        show(route)
        _ = try await send(10, 0)
        // One far position: held on the line.
        let held = try await send(12, 11, bearing: 90)
        #expect(isAt(held, 10, 0))
        // The same position again with new bearings, as a compass would send.
        for bearing in [100.0, 110, 120, 130] {
            let tick = try await send(12, 11, bearing: bearing)
            #expect(isAt(tick, 10, 0))
            #expect(tick.bearing == bearing)
        }
        // Only the second distinct far position: still held.
        #expect(isAt(try await send(13, 11), 10, 0))
    }

    @Test("A position delivered on a background thread is handled on main")
    func backgroundDelivery() async throws {
        show(route)
        nonisolated(unsafe) let delegate = try #require(upstream.delegate)
        nonisolated(unsafe) let position = MPPositionResult(coordinate: Place.coordinate(10, 3), floorIndex: 1, accuracy: 7, bearing: 0)
        await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                delegate.onPositionUpdate(position: position)
                continuation.resume()
            }
        }
        await drainMainQueue()
        #expect(isAt(try #require(output.positions.last), 10, 0))
    }

    @Test("Without a provider timestamp the fix time is the arrival time, and none is invented")
    func noTimestamp() async throws {
        var samples: [SnapSample] = []
        provider.onSample = { samples.append($0) }
        let before = Date()
        let result = try await send(10, 3, timestamp: nil)
        let after = Date()
        #expect(result.timestamp == nil)
        let time = try #require(samples.last?.fix.time)
        #expect(time >= before && time <= after)
    }

    @Test("Route keys compare route objects, not geometry")
    func keyIdentity() throws {
        let sameAgain = try #require(ShownLeg(route: route, legIndex: 0, isShown: true, isVisible: true))
        let first = try #require(ShownLeg(route: route, legIndex: 0, isShown: true, isVisible: true))
        let twin = try #require(ShownLeg(route: try makeRoute(), legIndex: 0, isShown: true, isVisible: true))
        #expect(first.key == sameAgain.key)
        #expect(first.key != twin.key)
    }

    @Test("A new route with the same geometry is its own line in the trace, so the replay matches what happened")
    func replayMatchesLive() async throws {
        let recorder = SnapTraceRecorder(name: "test")
        var live: [SnapResult] = []
        provider.onSample = { sample in
            live.append(sample.result)
            recorder.record(sample)
        }
        show(route)
        try await send(10, 0)
        // Held on the line: one far position while snapped.
        try await send(12, 11)
        // The same geometry in a new route object: the live snapper starts afresh and leaves this raw.
        show(try makeRoute())
        try await send(12, 11.5)

        let trace = try SnapTrace.decode(from: recorder.traceData())
        #expect(trace.lines.count == 2)
        let replayed = trace.replay()
        #expect(live.map(\.isSnapped) == [true, true, false])
        #expect(replayed.map(\.isSnapped) == live.map(\.isSnapped))
        for (a, b) in zip(live, replayed) {
            #expect(Place.distance(a.coordinate, b.coordinate) < 0.001)
        }
    }

    @Test("The recorder captures positions and the shown line")
    func recorder() async throws {
        let recorder = SnapTraceRecorder(name: "test")
        recorder.attach(to: provider)
        show(route)
        try await send(5, 1)
        try await send(6, 1)
        show(nil)
        try await send(7, 1)

        let trace = try SnapTrace.decode(from: recorder.traceData())
        #expect(trace.lines.count == 1)
        #expect(trace.fixes.map(\.line) == [0, 0, nil])
        #expect(trace.fixes[0].accuracy == 7)
        #expect(trace.routeLine(at: 0) == RouteLine(leg: route.legs[0]))
    }
}
