import CoreLocation
import Foundation
import Testing

@testable import RouteSnappingCore

@Suite("Generated walks")
struct SyntheticTraceTests {
    struct Outcome {
        let trace: SnapTrace
        let results: [SnapResult]
        let line: RouteLine

        init(_ scenario: WalkScenario, configuration: SnapConfiguration = SnapConfiguration()) {
            trace = scenario.trace()
            results = trace.replay(configuration: configuration)
            line = Venue.line(scenario.route)
        }

        func truth(_ index: Int) -> CLLocationCoordinate2D {
            let pair = trace.truth?[index] ?? []
            return CLLocationCoordinate2D(latitude: pair[0], longitude: pair[1])
        }

        func rawCoordinate(_ index: Int) -> CLLocationCoordinate2D {
            trace.fixes[index].positionFix.coordinate
        }

        var snappedShare: Double {
            Double(results.filter(\.isSnapped).count) / Double(results.count)
        }
    }

    @Test("Following the route keeps the dot on the line and nearer the truth", arguments: [1.0, 2.0, 3.0], Array(UInt64(1)...10))
    func followRoute(sigma: Double, seed: UInt64) {
        let outcome = Outcome(Scenarios.followRoute(sigma: sigma, seed: seed))
        #expect(outcome.snappedShare >= 0.9)

        var rawError = 0.0
        var snappedError = 0.0
        for (index, result) in outcome.results.enumerated() {
            rawError += Venue.distance(outcome.rawCoordinate(index), outcome.truth(index))
            snappedError += Venue.distance(result.coordinate, outcome.truth(index))
        }
        #expect(snappedError < rawError)
    }

    @Test("A detour up a side corridor lets go, and snapping resumes back on the route", arguments: [1.0, 2.0, 3.0], Array(UInt64(1)...10))
    func detour(sigma: Double, seed: UInt64) {
        let outcome = Outcome(Scenarios.detour(sigma: sigma, seed: seed))
        var afterReturn: [SnapResult] = []
        for (index, result) in outcome.results.enumerated() {
            let truth = Venue.point(outcome.truth(index))
            if truth.y >= 20 {
                // Deep in the side corridor: never on the line.
                #expect(!result.isSnapped, "position \(index) at \(truth) is snapped")
            }
            if truth.x >= 26 {
                afterReturn.append(result)
            }
        }
        #expect(!afterReturn.isEmpty)
        let shareAfterReturn = Double(afterReturn.filter { $0.isSnapped }.count) / Double(max(afterReturn.count, 1))
        #expect(shareAfterReturn >= 0.9)
    }

    @Test("Walking a U-turn stays on the right corridor", arguments: Array(UInt64(1)...30))
    func uTurn(seed: UInt64) throws {
        let outcome = Outcome(Scenarios.uTurn(sigma: 1, seed: seed))
        #expect(outcome.snappedShare >= 0.95)
        for (index, result) in outcome.results.enumerated() where result.isSnapped {
            let trueDistance = outcome.line.project(outcome.truth(index)).distanceAlong
            let distance = try #require(result.distanceAlong)
            #expect(abs(distance - trueDistance) <= 8, "position \(index): \(distance) m along, truth \(trueDistance) m")
        }
    }

    @Test("A burst of positions on the wrong floor is shown raw, then snapping resumes")
    func wrongFloorBurst() {
        var scenario = Scenarios.followRoute(sigma: 1)
        scenario.wrongFloor = 10..<13
        let outcome = Outcome(scenario)
        for index in 10..<13 {
            #expect(!outcome.results[index].isSnapped)
        }
        #expect(outcome.results[14].isSnapped)
    }

    @Test("Single outliers 30 m away hold the dot on the line")
    func outliers() {
        var scenario = Scenarios.followRoute(sigma: 1)
        scenario.outliers = [10: (0, 30), 25: (0, -30), 40: (30, 0)]
        let outcome = Outcome(scenario)
        for index in scenario.outliers.keys {
            #expect(outcome.results[index].isSnapped)
            #expect(Venue.distance(outcome.results[index].coordinate, outcome.truth(index)) < 6)
        }
        #expect(outcome.snappedShare == 1)
    }

    @Test("A trace with a malformed point has no line there, not a shifted one")
    func malformedPoint() {
        var trace = Scenarios.detour(sigma: 2).trace()
        trace.lines[0].points[1] = [57.0]
        #expect(trace.routeLine(at: 0) == nil)
        let allRaw = trace.replay().allSatisfy { !$0.isSnapped }
        #expect(allRaw)
    }

    @Test("Dropped positions do not lose the match")
    func droppedPositions() {
        var scenario = Scenarios.followRoute(sigma: 1)
        scenario.dropped = 20..<35
        let outcome = Outcome(scenario)
        #expect(outcome.snappedShare >= 0.95)
    }

    @Test("Sending every position twice gives the same result as sending it once")
    func repeatedPositions() {
        let once = Outcome(Scenarios.detour(sigma: 2))
        var scenario = Scenarios.detour(sigma: 2)
        scenario.repeatsEachFix = true
        let twice = Outcome(scenario)
        #expect(twice.results.count == once.results.count * 2)
        for (index, result) in once.results.enumerated() {
            let first = twice.results[index * 2]
            let second = twice.results[index * 2 + 1]
            #expect(first.isSnapped == result.isSnapped && second.isSnapped == result.isSnapped)
            #expect(Venue.distance(first.coordinate, result.coordinate) < 1e-6)
            #expect(Venue.distance(second.coordinate, result.coordinate) < 1e-6)
        }
    }

    @Test("Generated traces survive a JSON round trip")
    func jsonRoundTrip() throws {
        let trace = Scenarios.detour(sigma: 2).trace()
        let decoded = try SnapTrace.decode(from: trace.encoded())
        #expect(decoded.fixes.count == trace.fixes.count)
        #expect(decoded.routeLine(at: 0) == trace.routeLine(at: 0))
        let before = trace.replay()
        let after = decoded.replay()
        #expect(before.count == after.count)
        for (a, b) in zip(before, after) {
            #expect(a.isSnapped == b.isSnapped)
            #expect(a.coordinate.latitude == b.coordinate.latitude && a.coordinate.longitude == b.coordinate.longitude)
        }
    }

    /// Writes generated traces as JSON, for the recorded-trace fixtures. Runs only when
    /// `SNAP_EXPORT_TRACE_DIR` is set (`TEST_RUNNER_SNAP_EXPORT_TRACE_DIR` through xcodebuild).
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SNAP_EXPORT_TRACE_DIR"] != nil))
    func exportTraces() throws {
        let directory = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["SNAP_EXPORT_TRACE_DIR"]))
        var detour = Scenarios.detour(sigma: 2, seed: 7).trace()
        detour.name = "Generated: detour up a side corridor"
        detour.notes = "Made by SyntheticTraceTests.exportTraces. Straight 60 m route, 30 m side corridor at 20 m, sigma 2 m."
        detour.expect = SnapTrace.Expectations(minSnappedShare: 0.6, maxTransitionsPer100: 6)
        detour.truth = nil
        try detour.encoded().write(to: directory.appendingPathComponent("generated-detour.json"))
    }
}
