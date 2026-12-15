import CoreLocation
import Testing

@testable import RouteSnappingCore

@Suite("Route snapper rules")
struct RouteSnapperTests {
    /// 100 m straight east.
    let straight = Venue.line([(0, 0), (100, 0)])
    /// Out 40 m east, 3 m north, back 40 m west.
    let uLine = Venue.line([(0, 0), (40, 0), (40, 3), (0, 3)])

    /// Snaps the fixes in order, one second apart, and returns the results.
    func run(_ snapper: inout RouteSnapper, _ points: [(Double, Double)], from start: Double = 0) -> [SnapResult] {
        points.enumerated().map { index, point in
            snapper.snap(Venue.fix(point.0, point.1, t: start + Double(index)))
        }
    }

    func isAt(_ result: SnapResult, _ x: Double, _ y: Double) -> Bool {
        Venue.distance(result.coordinate, Venue.coordinate(x, y)) < 0.01
    }

    @Test("A position within the snap distance snaps")
    func entersWithinSnapDistance() throws {
        var snapper = RouteSnapper(line: straight)
        let result = snapper.snap(Venue.fix(10, 4.9, t: 0))
        #expect(result.isSnapped)
        #expect(isAt(result, 10, 0))
        #expect(abs(try #require(result.distanceAlong) - 10) < 0.01)
    }

    @Test("A position beyond the snap distance stays raw")
    func staysFreeBeyondSnapDistance() throws {
        var snapper = RouteSnapper(line: straight)
        let result = snapper.snap(Venue.fix(10, 6, t: 0))
        #expect(!result.isSnapped)
        #expect(isAt(result, 10, 6))
        #expect(abs(try #require(result.offset) - 6) < 0.01)
    }

    @Test("A snapped position stays snapped between the snap and release distances")
    func hysteresis() {
        var snapper = RouteSnapper(line: straight)
        let results = run(&snapper, [(10, 0), (11, 8), (12, 9.9)])
        let allSnapped = results.allSatisfy { $0.isSnapped }
        #expect(allSnapped)
        #expect(isAt(results[2], 12, 0))
    }

    @Test("It lets go after exactly the release count of far positions")
    func releasesAfterReleaseCount() {
        var snapper = RouteSnapper(line: straight)
        let results = run(&snapper, [(10, 0), (11, 11), (12, 11), (13, 11)])
        #expect(results[1].isSnapped)
        #expect(results[2].isSnapped)
        #expect(!results[3].isSnapped)
        #expect(isAt(results[3], 13, 11))
        #expect(!snapper.isSnapped)
    }

    @Test("A single outlier holds the last snapped point, and a good position resets the count")
    func outlierHolds() {
        var snapper = RouteSnapper(line: straight)
        let results = run(&snapper, [(10, 0), (11, 0), (12, 30), (13, 0), (14, 30), (15, 30), (16, 0)])
        #expect(isAt(results[2], 11, 0))
        #expect(results[2].isSnapped)
        #expect(isAt(results[3], 13, 0))
        // Two far positions after the reset are fewer than three: still snapped.
        #expect(results[4].isSnapped && results[5].isSnapped)
        #expect(isAt(results[6], 16, 0))
    }

    @Test("Repeated positions do not count again")
    func repeatsDoNotCount() {
        var snapper = RouteSnapper(line: straight)
        _ = snapper.snap(Venue.fix(10, 0, t: 0))
        _ = snapper.snap(Venue.fix(11, 20, t: 1))
        for index in 0..<5 {
            #expect(snapper.snap(Venue.fix(11, 20, t: 1.2 + Double(index) * 0.2)).isSnapped)
        }
        #expect(snapper.snap(Venue.fix(12, 20, t: 3)).isSnapped)
        #expect(!snapper.snap(Venue.fix(13, 20, t: 4)).isSnapped)
    }

    @Test("A position on another floor is raw, and snapping resumes on the line's floor")
    func wrongFloor() {
        var snapper = RouteSnapper(line: straight)
        #expect(snapper.snap(Venue.fix(10, 1, t: 0)).isSnapped)
        let other = snapper.snap(Venue.fix(11, 1, t: 1, floor: 2))
        #expect(!other.isSnapped)
        #expect(isAt(other, 11, 1))
        #expect(snapper.snap(Venue.fix(12, 1, t: 2)).isSnapped)
    }

    @Test("Without a line every position is raw")
    func noLine() {
        var snapper = RouteSnapper(line: nil)
        let result = snapper.snap(Venue.fix(10, 0, t: 0))
        #expect(!result.isSnapped)
        #expect(isAt(result, 10, 0))
    }

    @Test("Walking out along a U-turn does not jump to the return corridor")
    func uTurnStaysOnBranch() throws {
        var snapper = RouteSnapper(line: uLine)
        // Each position is nearer the return corridor (1 m) than the outbound one (2 m).
        let results = run(&snapper, [(0, 0), (2, 2), (4, 2), (6, 2), (8, 2), (10, 2), (12, 2)])
        for result in results {
            #expect(result.isSnapped)
            #expect(try #require(result.distanceAlong) < 40)
        }
    }

    @Test("Near the end of a U-turn the position does not cross to the return corridor early")
    func uTurnEndStaysOnBranch() throws {
        var snapper = RouteSnapper(line: uLine)
        _ = run(&snapper, [(0, 0), (8, 0), (16, 0), (24, 0), (32, 0), (36, 0)])
        // Nearer the return corridor (0.8 m) than the outbound one (2.2 m), and both are in the window.
        let result = snapper.snap(Venue.fix(37, 2.2, t: 6))
        #expect(abs(try #require(result.distanceAlong) - 37) < 0.01)

        var noPreference = RouteSnapper(line: uLine, configuration: SnapConfiguration(progressWeight: 0))
        _ = run(&noPreference, [(0, 0), (8, 0), (16, 0), (24, 0), (32, 0), (36, 0)])
        // Without the preference it crosses: the test above guards something real.
        #expect(try #require(noPreference.snap(Venue.fix(37, 2.2, t: 6)).distanceAlong) > 40)
    }

    @Test("Past a corner the position moves onto the next segment, not held on the corner")
    func cornerDoesNotHold() throws {
        let lShape = Venue.line([(0, 0), (50, 0), (50, 40)])
        var snapper = RouteSnapper(line: lShape)
        _ = run(&snapper, [(40, 0), (45, 0), (50, 0)])
        // 5 m past the corner, 4 m off the second segment; the corner itself is 6.4 m away.
        let result = snapper.snap(Venue.fix(54, 5, t: 3))
        #expect(abs(try #require(result.distanceAlong) - 55) < 0.01)
    }

    @Test("Release is judged on the closest distance, not on the preferred segment")
    func releaseUsesClosestDistance() throws {
        let lShape = Venue.line([(0, 0), (50, 0), (50, 40)])
        var snapper = RouteSnapper(line: lShape)
        _ = run(&snapper, [(40, 0), (45, 0), (50, 0)])
        // 9.5 m off the second segment (inside the 10 m release distance), 10.3 m from the corner.
        let result = snapper.snap(Venue.fix(59.5, 4, t: 3))
        #expect(result.isSnapped)
        #expect(abs(try #require(result.distanceAlong) - 54) < 0.01)
        #expect(abs(try #require(result.offset) - 9.5) < 0.01)
    }

    @Test("A position timestamped before the last one is handled as no time passing")
    func timeGoingBackwards() throws {
        var snapper = RouteSnapper(line: straight)
        _ = snapper.snap(Venue.fix(10, 0, t: 10))
        let result = snapper.snap(Venue.fix(11, 1, t: 5))
        #expect(result.isSnapped)
        #expect(abs(try #require(result.distanceAlong) - 11) < 0.01)
        // The window did not grow from the negative time: 30 m ahead is out of reach.
        #expect(isAt(snapper.snap(Venue.fix(41, 0, t: 4)), 11, 0))
    }

    @Test("A new line starts its search at the route start")
    func freshLineStartsAtRouteStart() throws {
        var snapper = RouteSnapper(line: uLine)
        // Nearer the end of the return corridor (1.4 m) than the start (1.6 m).
        let result = snapper.snap(Venue.fix(1, 1.6, t: 0))
        #expect(abs(try #require(result.distanceAlong) - 1) < 0.01)
    }

    @Test("A first position part way along a new line snaps to its closest point, not near the start")
    func freshLineMidway() throws {
        var snapper = RouteSnapper(line: straight)
        let result = snapper.snap(Venue.fix(14, 3, t: 0))
        #expect(abs(try #require(result.distanceAlong) - 14) < 0.01)
        #expect(abs(try #require(result.offset) - 3) < 0.01)
    }

    @Test("The preference for the route start never moves the dot further than the snap distance")
    func preferenceStaysWithinThreshold() throws {
        // A loop: the last segment runs back 20 m from the first.
        let loop = Venue.line([(0, 0), (50, 0), (50, 20), (0, 20)])
        var snapper = RouteSnapper(line: loop)
        let results = run(&snapper, [(5, 20.5), (4, 20.5), (3, 20.5), (2, 20.5), (1, 20.5)])
        for result in results {
            #expect(result.isSnapped)
            #expect(try #require(result.offset) < 0.6)
            #expect(try #require(result.distanceAlong) > 70)
        }
    }

    @Test("Coming back to the other corridor of a wide U-turn snaps to that corridor")
    func reentryOnOtherCorridor() throws {
        let wideU = Venue.line([(0, 0), (40, 0), (40, 8), (0, 8)])
        var snapper = RouteSnapper(line: wideU)
        _ = run(&snapper, [(8, 0), (10, 0)])
        _ = run(&snapper, [(10, -20), (10, -20.5), (10, -21)], from: 2)
        // 0.4 m from the return corridor, 7.6 m from the outbound one the user left.
        let back = snapper.snap(Venue.fix(10, 7.6, t: 5))
        #expect(abs(try #require(back.offset) - 0.4) < 0.01)
        #expect(abs(try #require(back.distanceAlong) - 78) < 0.01)
    }

    @Test("Coming back after a release resumes where the user left the line")
    func reentryNearAnchor() throws {
        var snapper = RouteSnapper(line: uLine)
        _ = run(&snapper, [(8, 0), (10, 0)])
        _ = run(&snapper, [(10, -20), (10, -20.5), (10, -21)], from: 2)
        #expect(!snapper.isSnapped)
        let back = snapper.snap(Venue.fix(10, 1.6, t: 5))
        #expect(abs(try #require(back.distanceAlong) - 10) < 0.01)
    }

    @Test("After a jump ahead the dot is held, then moves to the new place without going raw")
    func jumpAheadRelocates() throws {
        var snapper = RouteSnapper(line: straight)
        // Snapped at 10, then the positions are 60 m ahead: not walkable in a second.
        let results = run(&snapper, [(10, 0), (70, 0), (70.5, 0), (71, 0), (71.5, 0)])
        #expect(isAt(results[1], 10, 0) && isAt(results[2], 10, 0))
        #expect(!results[1].relocated && !results[2].relocated)
        // The third position there is enough evidence.
        #expect(results[3].relocated)
        #expect(isAt(results[3], 71, 0))
        #expect(isAt(results[4], 71.5, 0))
        #expect(!results[4].relocated)
    }

    @Test("A repeat of the position that relocated does not report a relocation again")
    func repeatAfterRelocation() {
        var snapper = RouteSnapper(line: straight)
        _ = run(&snapper, [(10, 0), (70, 0), (70.5, 0)])
        #expect(snapper.snap(Venue.fix(71, 0, t: 3)).relocated)
        let again = snapper.snap(Venue.fix(71, 0, t: 3.2))
        #expect(!again.relocated)
        #expect(isAt(again, 71, 0))
    }

    @Test("With no evidence required, one better-matching position relocates")
    func relocationWithoutEvidence() {
        let wideU = Venue.line([(0, 0), (40, 0), (40, 8), (0, 8)])
        var eager = RouteSnapper(line: wideU, configuration: SnapConfiguration(relocationEvidence: 0))
        _ = eager.snap(Venue.fix(10, 0, t: 0))
        #expect(eager.snap(Venue.fix(10, 7.5, t: 1)).relocated)

        var standard = RouteSnapper(line: wideU)
        _ = standard.snap(Venue.fix(10, 0, t: 0))
        #expect(!standard.snap(Venue.fix(10, 7.5, t: 1)).relocated)
    }

    @Test("A dot on the wrong one of two corridors moves to the right one")
    func relocatesOffWrongCorridor() throws {
        var snapper = RouteSnapper(line: uLine)
        // The first position is nearer the route's end (3.6 m) than its start (6.6 m): it snaps to the end.
        let first = snapper.snap(Venue.fix(-1, 6.5, t: 0))
        #expect(try #require(first.distanceAlong) > 80)
        // The user then walks the first corridor, exactly on the line.
        let walk = (1...14).map { (Double($0) * 1.3, 0.0) }
        let results = run(&snapper, walk, from: 1)
        #expect(results.filter(\.relocated).count == 1)
        for (index, result) in results.enumerated().dropFirst(8) {
            #expect(abs(try #require(result.distanceAlong) - walk[index].0) < 0.01)
            #expect(try #require(result.offset) < 0.01)
        }
    }

    @Test("One position on the other corridor does not move the dot there")
    func outlierDoesNotRelocate() throws {
        var snapper = RouteSnapper(line: uLine)
        let results = run(&snapper, [(8, 0), (10, 0), (11, 3), (12.5, 0), (14, 0)])
        for result in results {
            #expect(!result.relocated)
            #expect(try #require(result.distanceAlong) < 40)
        }
    }

    @Test("A first position on the far corridor of a new line snaps to that corridor")
    func freshLineFarCorridor() throws {
        var snapper = RouteSnapper(line: uLine)
        // On the return corridor, 3 m from the outbound one, both far from the route start.
        let result = snapper.snap(Venue.fix(20, 3, t: 0))
        #expect(abs(try #require(result.distanceAlong) - 63) < 0.01)
    }

    @Test(
        "Tuning values that cannot work are corrected",
        arguments: [
            SnapConfiguration(maxBacktrack: -20),
            SnapConfiguration(maxBacktrack: .nan),
            SnapConfiguration(lookAhead: -50),
            SnapConfiguration(maxWalkingSpeed: -1),
            SnapConfiguration(maxWalkingSpeed: .infinity),
            SnapConfiguration(snapDistance: .nan, releaseDistance: .nan, releaseCount: -3, progressWeight: .nan, maxProgressPenalty: .nan, relocationMargin: .nan, relocationEvidence: .nan),
            SnapConfiguration(snapDistance: .infinity, releaseDistance: .infinity, maxBacktrack: .infinity, lookAhead: .infinity, progressWeight: .infinity, maxProgressPenalty: .infinity, relocationMargin: .infinity, relocationEvidence: 0),
        ])
    func oddConfigurationsDoNotCrash(configuration: SnapConfiguration) {
        var snapper = RouteSnapper(line: uLine, configuration: configuration)
        // Includes two positions with the same time, and time going backwards.
        let fixes = [Venue.fix(10, 0, t: 0), Venue.fix(11, 0, t: 0), Venue.fix(12, 30, t: 1), Venue.fix(13, 2, t: 0.5), Venue.fix(60, 1, t: 3), Venue.fix(20, 3, t: 4)]
        for fix in fixes {
            let result = snapper.snap(fix)
            #expect(result.coordinate.latitude.isFinite && result.coordinate.longitude.isFinite)
            #expect(result.distanceAlong?.isFinite ?? true)
        }
    }

    @Test("Corrected tuning values")
    func sanitizedValues() {
        let odd = SnapConfiguration(snapDistance: 8, releaseDistance: 3, releaseCount: 0, maxBacktrack: -1, lookAhead: .nan, progressWeight: 2).sanitized
        #expect(odd.releaseDistance == 8)
        #expect(odd.releaseCount == 1)
        #expect(odd.maxBacktrack == 0)
        #expect(odd.lookAhead == SnapConfiguration().lookAhead)
        #expect(odd.progressWeight == 1)
        #expect(SnapConfiguration().sanitized == SnapConfiguration())
        #expect(RouteSnapper(line: nil, configuration: SnapConfiguration(releaseCount: -2)).configuration.releaseCount == 1)
    }

    @Test("A position that is not a real coordinate passes through and changes nothing")
    func invalidCoordinate() {
        var snapper = RouteSnapper(line: straight)
        _ = snapper.snap(Venue.fix(10, 0, t: 0))
        let invalid = PositionFix(coordinate: CLLocationCoordinate2D(latitude: .nan, longitude: 9), floorIndex: Venue.floor, time: Date(timeIntervalSince1970: 1_765_000_001))
        let result = snapper.snap(invalid)
        #expect(!result.isSnapped)
        #expect(result.coordinate.latitude.isNaN)
        #expect(snapper.isSnapped)
        #expect(isAt(snapper.snap(Venue.fix(11, 1, t: 2)), 11, 0))
    }

    @Test("The search reaches further ahead after a gap between positions")
    func windowGrowsWithTime() throws {
        var quick = RouteSnapper(line: straight)
        _ = quick.snap(Venue.fix(10, 0, t: 0))
        // 50 m in one second is beyond the window: held.
        let held = quick.snap(Venue.fix(60, 1, t: 1))
        #expect(isAt(held, 10, 0))

        var slow = RouteSnapper(line: straight)
        _ = slow.snap(Venue.fix(10, 0, t: 0))
        // 50 m in thirty seconds is walkable.
        let moved = slow.snap(Venue.fix(60, 1, t: 30))
        #expect(isAt(moved, 60, 0))
    }

    @Test("The end of the line clamps")
    func endClamps() {
        var snapper = RouteSnapper(line: straight)
        let results = run(&snapper, [(95, 0), (99, 0), (103, 1)])
        #expect(results[2].isSnapped)
        #expect(isAt(results[2], 100, 0))
    }

    @Test("Moving back along the line is limited to the backtrack allowance")
    func backtrackLimited() throws {
        var snapper = RouteSnapper(line: straight)
        _ = run(&snapper, [(20, 0)])
        // 6 m back is beyond the 3 m allowance: the window stops at 17.
        let back = snapper.snap(Venue.fix(14, 0, t: 1))
        #expect(abs(try #require(back.distanceAlong) - 17) < 0.01)
    }
}
