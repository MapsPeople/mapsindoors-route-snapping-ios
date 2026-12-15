import CoreLocation
import Foundation

/// The tuning values of a ``RouteSnapper``. Distances are in metres, times in seconds.
public struct SnapConfiguration: Sendable, Equatable {
    /// A free position snaps to the line when it is at most this far from it.
    public var snapDistance: Double
    /// A snapped position further than this from the line counts as off the line.
    public var releaseDistance: Double
    /// How many off-the-line positions in a row let the position go free again.
    public var releaseCount: Int
    /// How far back along the line a snapped position may move between two positions.
    public var maxBacktrack: Double
    /// How far ahead along the line the search reaches, before adding the walking allowance.
    public var lookAhead: Double
    /// The fastest walking speed expected, in metres per second. Widens the search ahead by this times the
    /// time since the last snapped position, so a gap between positions does not lose the match.
    public var maxWalkingSpeed: Double
    /// When two parts of the line are about equally close, prefer the one nearer the last snapped point along
    /// the line. Each metre along beyond what the user can have walked since (``maxBacktrack`` plus
    /// ``maxWalkingSpeed`` times the time) counts as this many metres further away, up to
    /// ``maxProgressPenalty``. Keeps the position from jumping to the other side of a U-turn early. `0` turns
    /// it off; values above `1` are used as `1`.
    public var progressWeight: Double
    /// The most the preference of ``progressWeight`` can count for, in metres: a part of the line that is
    /// closer by more than this always wins.
    public var maxProgressPenalty: Double
    /// While snapped, another part of the line counts as a better match for a position when it is more than
    /// this much closer than the part being followed.
    public var relocationMargin: Double
    /// The snapped position moves to another part of the line once that part has been a better match by this
    /// many metres in total, beyond ``relocationMargin`` per position and over at least ``releaseCount``
    /// positions. Gets the position off the wrong one of two nearby corridors. `.infinity` turns it off; with
    /// `0` a single better-matching position moves it.
    public var relocationEvidence: Double

    public init(
        snapDistance: Double = 5, releaseDistance: Double = 10, releaseCount: Int = 3, maxBacktrack: Double = 3, lookAhead: Double = 10, maxWalkingSpeed: Double = 2,
        progressWeight: Double = 0.5, maxProgressPenalty: Double = 5, relocationMargin: Double = 2, relocationEvidence: Double = 6
    ) {
        self.snapDistance = snapDistance
        self.releaseDistance = releaseDistance
        self.releaseCount = releaseCount
        self.maxBacktrack = maxBacktrack
        self.lookAhead = lookAhead
        self.maxWalkingSpeed = maxWalkingSpeed
        self.progressWeight = progressWeight
        self.maxProgressPenalty = maxProgressPenalty
        self.relocationMargin = relocationMargin
        self.relocationEvidence = relocationEvidence
    }

    /// A copy with values that cannot work replaced: a value that is not a number becomes the default, a
    /// negative one `0`, ``releaseDistance`` is at least ``snapDistance``, ``releaseCount`` at least `1` and
    /// ``progressWeight`` at most `1`. A ``RouteSnapper`` uses this copy.
    public var sanitized: SnapConfiguration {
        func usable(_ value: Double, default fallback: Double) -> Double {
            value.isNaN ? fallback : max(0, value)
        }
        let defaults = SnapConfiguration()
        var result = self
        result.snapDistance = usable(snapDistance, default: defaults.snapDistance)
        result.releaseDistance = max(result.snapDistance, usable(releaseDistance, default: defaults.releaseDistance))
        result.releaseCount = max(1, releaseCount)
        result.maxBacktrack = usable(maxBacktrack, default: defaults.maxBacktrack)
        result.lookAhead = usable(lookAhead, default: defaults.lookAhead)
        result.maxWalkingSpeed = usable(maxWalkingSpeed, default: defaults.maxWalkingSpeed)
        result.progressWeight = min(usable(progressWeight, default: defaults.progressWeight), 1)
        result.maxProgressPenalty = usable(maxProgressPenalty, default: defaults.maxProgressPenalty)
        result.relocationMargin = usable(relocationMargin, default: defaults.relocationMargin)
        result.relocationEvidence = usable(relocationEvidence, default: defaults.relocationEvidence)
        return result
    }
}

/// One position from a positioning system.
public struct PositionFix: Sendable {
    public var coordinate: CLLocationCoordinate2D
    public var floorIndex: Int
    /// When the position was measured, or received when the provider gives no time.
    public var time: Date

    public init(coordinate: CLLocationCoordinate2D, floorIndex: Int, time: Date) {
        self.coordinate = coordinate
        self.floorIndex = floorIndex
        self.time = time
    }
}

/// What a ``RouteSnapper`` makes of one position.
public struct SnapResult: Sendable {
    /// Where to show the position: on the line when snapped, the raw position otherwise.
    public let coordinate: CLLocationCoordinate2D
    /// Whether ``coordinate`` is on the line.
    public let isSnapped: Bool
    /// When snapped, how far along the line ``coordinate`` is, in metres.
    public let distanceAlong: Double?
    /// The distance from the raw position to the line in metres, when it was measured.
    public let offset: Double?
    /// Whether the snapped position moved to another part of the line with this position, because that part
    /// matched the last positions better. See ``SnapConfiguration/relocationEvidence``.
    public let relocated: Bool

    init(coordinate: CLLocationCoordinate2D, isSnapped: Bool, distanceAlong: Double?, offset: Double?, relocated: Bool = false) {
        self.coordinate = coordinate
        self.isSnapped = isSnapped
        self.distanceAlong = distanceAlong
        self.offset = offset
        self.relocated = relocated
    }

    /// The same result as the answer to a repeated position: nothing moved this time.
    var asRepeat: SnapResult {
        SnapResult(coordinate: coordinate, isSnapped: isSnapped, distanceAlong: distanceAlong, offset: offset)
    }

    /// The raw position, not on the line.
    public static func raw(_ fix: PositionFix, offset: Double? = nil) -> SnapResult {
        SnapResult(coordinate: fix.coordinate, isSnapped: false, distanceAlong: nil, offset: offset)
    }
}

/// Keeps positions on a route line while they are close to it.
///
/// A position snaps when it comes within ``SnapConfiguration/snapDistance`` of the line, and goes free again
/// only after ``SnapConfiguration/releaseCount`` positions in a row further than
/// ``SnapConfiguration/releaseDistance``. The gap between the two distances stops the position from
/// flickering on and off the line. While snapped, a single far position holds the last snapped point.
///
/// While snapped, only the part of the line the user can have reached since the last snapped point is
/// searched, so a route that runs back along a nearby corridor does not pull the position onto the wrong
/// part of the line. When free, the whole line is searched. In both cases, of two about equally close parts
/// the one nearer the last snapped point (the route start for a new line) wins; see
/// ``SnapConfiguration/progressWeight``.
///
/// A snapped position that follows the wrong part of the line, for example the wrong one of two corridors
/// side by side, moves to the part that keeps matching better; see ``SnapConfiguration/relocationEvidence``.
///
/// A position with the same coordinate and floor as the one before is a repeat, for example a compass
/// update, and returns the previous result without counting again.
public struct RouteSnapper: Sendable {
    public let line: RouteLine?
    /// The tuning values in use: ``SnapConfiguration/sanitized`` of the ones given.
    public let configuration: SnapConfiguration

    /// The last snapped point on the line, and when it was snapped.
    private struct Anchor: Sendable {
        var distanceAlong: Double
        var time: Date?
    }

    private var anchor = Anchor(distanceAlong: 0, time: nil)
    private var snapped = false
    private var farCount = 0
    /// How much better, in metres summed over positions, another part of the line has matched lately.
    private var relocationScore = 0.0
    private var previous: (fix: PositionFix, result: SnapResult)?

    /// Whether the last position was on the line.
    public var isSnapped: Bool { snapped }

    public init(line: RouteLine?, configuration: SnapConfiguration = SnapConfiguration()) {
        self.line = line
        self.configuration = configuration.sanitized
    }

    /// Where to show a position. A position whose coordinate is not valid is returned as it is, raw, and
    /// changes nothing.
    public mutating func snap(_ fix: PositionFix) -> SnapResult {
        guard CLLocationCoordinate2DIsValid(fix.coordinate) else { return .raw(fix) }
        if let previous, previous.fix.floorIndex == fix.floorIndex, previous.fix.coordinate.isSameLocation(as: fix.coordinate) {
            return previous.result
        }
        let result = evaluate(fix)
        previous = (fix, result.asRepeat)
        return result
    }

    private mutating func evaluate(_ fix: PositionFix) -> SnapResult {
        guard let line else { return .raw(fix) }
        guard fix.floorIndex == line.floorIndex else {
            release()
            return .raw(fix)
        }

        // How far the user can have walked since the last snapped point. Time going backwards counts as none,
        // and so does no time at an unlimited speed.
        let elapsed = anchor.time.map { max(0, fix.time.timeIntervalSince($0)) } ?? 0
        let walkable = elapsed > 0 ? configuration.maxWalkingSpeed * elapsed : 0
        let preference = RouteLine.Preference(reference: anchor.distanceAlong, weight: configuration.progressWeight, tolerance: configuration.maxBacktrack + walkable, limit: configuration.maxProgressPenalty)
        let anywhere = line.project(fix.coordinate)

        guard snapped else {
            guard anywhere.offset <= configuration.snapDistance else { return .raw(fix, offset: anywhere.offset) }
            let preferred = line.project(fix.coordinate, within: 0...line.length, preferring: preference)
            return accept(preferred, orIfBeyond: configuration.snapDistance, anywhere, at: fix.time)
        }

        // Snapped: only the part of the line the user can have reached.
        let window = (anchor.distanceAlong - configuration.maxBacktrack)...(anchor.distanceAlong + configuration.lookAhead + walkable)
        let closest = line.project(fix.coordinate, within: window) ?? anywhere
        if hasEvidenceToRelocate(to: anywhere, insteadOf: closest) {
            relocationScore = 0
            return accept(anywhere, at: fix.time, relocated: true)
        }
        if closest.offset <= configuration.releaseDistance {
            let preferred = line.project(fix.coordinate, within: window, preferring: preference)
            return accept(preferred, orIfBeyond: configuration.releaseDistance, closest, at: fix.time)
        }
        farCount += 1
        if farCount >= configuration.releaseCount {
            release()
            return .raw(fix, offset: anywhere.offset)
        }
        // A single far position is more likely an outlier than a turn: hold the last snapped point.
        return SnapResult(coordinate: line.coordinate(atDistance: anchor.distanceAlong), isSnapped: true, distanceAlong: anchor.distanceAlong, offset: closest.offset)
    }

    /// Adds this position to the evidence that the closest point anywhere on the line matches better than the
    /// closest point in the search window, and says whether there is now enough to move there.
    ///
    /// One position adds at most a `releaseCount`-th of the evidence needed, so a single outlier that lands
    /// near another part of the line moves nothing.
    private mutating func hasEvidenceToRelocate(to anywhere: RouteLine.Projection, insteadOf closest: RouteLine.Projection) -> Bool {
        let advantage = closest.offset - anywhere.offset - configuration.relocationMargin
        let needed = configuration.relocationEvidence
        relocationScore = max(0, relocationScore + min(advantage, needed / Double(configuration.releaseCount)))
        return advantage > 0 && anywhere.offset <= configuration.snapDistance && relocationScore >= needed - 1e-9
    }

    /// Snaps to the preferred point, or to the closest one when the preferred point is further away than
    /// snapping allows; the preference must not move the position further than that.
    private mutating func accept(_ preferred: RouteLine.Projection?, orIfBeyond threshold: Double, _ closest: RouteLine.Projection, at time: Date) -> SnapResult {
        if let preferred, preferred.offset <= threshold {
            return accept(preferred, at: time)
        }
        return accept(closest, at: time)
    }

    private mutating func accept(_ projection: RouteLine.Projection, at time: Date, relocated: Bool = false) -> SnapResult {
        snapped = true
        farCount = 0
        anchor = Anchor(distanceAlong: projection.distanceAlong, time: time)
        return SnapResult(coordinate: projection.coordinate, isSnapped: true, distanceAlong: projection.distanceAlong, offset: projection.offset, relocated: relocated)
    }

    /// Lets the position go free. The anchor is kept, so the search on return starts where the user left the line.
    private mutating func release() {
        snapped = false
        farCount = 0
        relocationScore = 0
    }
}
