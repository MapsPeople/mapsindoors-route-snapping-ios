import CoreLocation
import Foundation
import MapsIndoors
import RouteSnappingCore

/// What the position provider did with one position, for logging and trace recording.
public struct SnapSample: Sendable {
    /// The raw position.
    public let fix: PositionFix
    /// The raw position's accuracy, in metres.
    public let accuracy: Double
    /// The line the position was snapped against: the shown leg's line, or `nil` when no route was shown or
    /// snapping was off.
    public let line: RouteLine?
    /// Whether the snapping started afresh with this position: a new route or leg, new tuning values, or
    /// snapping turned on or off.
    public let startsNewLine: Bool
    /// What the snapper made of the position.
    public let result: SnapResult
}

/// A position provider that keeps the blue dot on the route line shown by a directions renderer.
///
/// Wrap your real position provider and give MapsIndoors this one instead:
///
/// ```swift
/// let snapping = RouteSnappingPositionProvider(upstream: crowdConnectedProvider)
/// MPMapsIndoors.shared.positionProvider = snapping
/// snapping.directionsRenderer = directionsRenderer
/// ```
///
/// On every position it reads which route and leg the renderer shows, so a new route, a leg change and
/// `clear()` need no extra calls. Without a shown and visible route, positions pass through unchanged.
/// Floor, accuracy, bearing and timestamp always come from the upstream provider; only the coordinate is
/// snapped.
///
/// Everything a position passes through also sees the snapped position: the blue dot, the floor selector,
/// `MPMapControlDelegate.onPositionUpdate`, and live route updates, which judge from it whether the user is
/// off the route.
public final class RouteSnappingPositionProvider: NSObject, MPPositionProvider, MPPositionProviderDelegate, @unchecked Sendable {
    // `@unchecked Sendable`: the protocol makes `delegate` and `latestPosition` settable from any thread, so
    // they are guarded by `lock`. All other state is main-actor isolated; positions arrive on any thread and
    // are copied there before the hop to main.

    // MARK: MPPositionProvider

    public var delegate: MPPositionProviderDelegate? {
        get { lock.withLock { lockedDelegate } }
        set { lock.withLock { lockedDelegate = newValue } }
    }

    public var latestPosition: MPPositionResult? {
        get { lock.withLock { lockedLatestPosition } }
        set { lock.withLock { lockedLatestPosition = newValue } }
    }

    private let lock = NSLock()
    private weak var lockedDelegate: MPPositionProviderDelegate?
    private var lockedLatestPosition: MPPositionResult?

    // MARK: Configuration

    /// The provider whose positions are snapped.
    public let upstream: MPPositionProvider

    /// The renderer whose shown route positions snap to. Weak: keep your own reference to the renderer.
    @MainActor public weak var directionsRenderer: MPDirectionsRenderer?

    /// The tuning values. Changing them starts the snapping afresh.
    @MainActor public var configuration: SnapConfiguration {
        didSet { needsRestart = true }
    }

    /// Set to `false` to pass positions through unchanged. Turning it on starts the snapping afresh.
    @MainActor public var isEnabled = true {
        didSet { needsRestart = needsRestart || isEnabled != oldValue }
    }

    /// Called on main after every position, with what was done with it. Use it to log, or to record a trace.
    @MainActor public var onSample: (@MainActor (SnapSample) -> Void)?

    // MARK: State

    @MainActor private var needsRestart = false
    @MainActor private var shownKey: ShownLeg.Key?
    @MainActor private var line: RouteLine?
    @MainActor private var snapper = RouteSnapper(line: nil)

    /// Creates the provider and makes it the `delegate` of `upstream`. Use one snapping provider per upstream
    /// provider: a second one would take the first one's positions.
    @MainActor public init(upstream: MPPositionProvider, configuration: SnapConfiguration = SnapConfiguration()) {
        self.upstream = upstream
        self.configuration = configuration
        super.init()
        upstream.delegate = self
    }

    // MARK: MPPositionProviderDelegate

    public func onPositionUpdate(position: MPPositionResult) {
        // Copy now: a provider may reuse and change its result object after this call.
        let raw = RawPosition(position)
        let receivedAt = Date()
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                self.handle(raw, receivedAt: receivedAt)
            }
        }
    }

    // MARK: Snapping

    @MainActor private func handle(_ raw: RawPosition, receivedAt: Date) {
        let restarted = restartSnapperIfNeeded()
        let fix = PositionFix(coordinate: raw.coordinate, floorIndex: raw.floorIndex, time: raw.timestamp ?? receivedAt)
        let result = snapper.snap(fix)

        let output = MPPositionResult(coordinate: result.coordinate, floorIndex: raw.floorIndex, accuracy: raw.accuracy, bearing: raw.bearing, timestamp: raw.timestamp)
        latestPosition = output
        delegate?.onPositionUpdate(position: output)
        onSample?(SnapSample(fix: fix, accuracy: raw.accuracy, line: line, startsNewLine: restarted, result: result))
    }

    /// Starts a new snapper when the shown route or leg, the tuning values or `isEnabled` changed since the
    /// last position, and says whether it did. Turned off, the snapper has no line, so positions pass through.
    @MainActor private func restartSnapperIfNeeded() -> Bool {
        let shown = isEnabled ? directionsRenderer.flatMap(ShownLeg.init(renderer:)) : nil
        guard needsRestart || shown?.key != shownKey else { return false }
        needsRestart = false
        shownKey = shown?.key
        line = shown.flatMap { RouteLine(leg: $0.leg) }
        snapper = RouteSnapper(line: line, configuration: configuration)
        return true
    }
}

/// The route leg a renderer shows.
struct ShownLeg {
    /// Which route and leg. Holds the route itself, not its address: a freed route's address can be reused by
    /// the next route.
    struct Key: Equatable {
        let route: MPRoute
        let legIndex: Int

        static func == (lhs: Key, rhs: Key) -> Bool {
            lhs.route === rhs.route && lhs.legIndex == rhs.legIndex
        }
    }

    let key: Key
    let leg: MPRouteLeg

    /// The shown leg, or `nil` when no route is shown, it is hidden, or the leg index is out of range.
    init?(route: MPRoute?, legIndex: Int, isShown: Bool, isVisible: Bool) {
        guard isShown, isVisible, let route, route.legs.indices.contains(legIndex) else { return nil }
        key = Key(route: route, legIndex: legIndex)
        leg = route.legs[legIndex]
    }

    @MainActor init?(renderer: MPDirectionsRenderer) {
        self.init(route: renderer.route, legIndex: renderer.routeLegIndex, isShown: renderer.isRouteShown, isVisible: renderer.isRouteVisible)
    }
}

/// The values of an `MPPositionResult`, copied.
struct RawPosition: Sendable {
    let coordinate: CLLocationCoordinate2D
    let floorIndex: Int
    let accuracy: Double
    let bearing: Double
    let timestamp: Date?

    init(_ position: MPPositionResult) {
        coordinate = position.coordinate
        floorIndex = position.floorIndex
        accuracy = position.accuracy
        bearing = position.bearing
        timestamp = position.timestamp
    }
}
