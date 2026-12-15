# MapsIndoors Route Snapping

Keeps the MapsIndoors blue dot on the route line while the user follows a route.

It wraps your position provider. While a route is shown, positions close to the drawn line are moved onto it. A user who leaves the route is let go after a few positions, and the dot shows the raw position again.

Requires iOS 16 and MapsIndoors 4.26.1 or later.

## Use it

Add the package, then put the snapping provider between your position provider and MapsIndoors:

```swift
import MapsIndoors
import MapsIndoorsRouteSnapping
import MapsIndoors_CrowdConnected
import RouteSnappingCore  // SnapConfiguration, SnapTrace

let crowdConnected = CrowdConnectedPositionProvider(appKey: "…", clientId: "…", clientSecret: "…")
let snapping = RouteSnappingPositionProvider(upstream: crowdConnected)
MPMapsIndoors.shared.positionProvider = snapping

let directionsRenderer = mapControl.newDirectionsRenderer()
snapping.directionsRenderer = directionsRenderer
```

That is all. On every position the provider reads which route and leg the renderer shows, so setting a new route, changing leg and calling `clear()` need no extra calls. Without a shown and visible route, positions pass through unchanged. It works with any `MPPositionProvider`, not only CrowdConnected.

The provider sets itself as the upstream provider's `delegate`. Set `MPMapsIndoors.shared.positionProvider` to the snapping provider, not to the upstream one. Use one snapping provider per upstream provider.

Keep your own references:

- **The renderer.** `directionsRenderer` is a weak reference. If nothing else keeps the renderer, the reference becomes `nil` and snapping silently stops.
- **The upstream provider.** Call its own methods, such as CrowdConnected's `stopPositioning()`, on it directly. `MPMapsIndoors.shared.positionProvider` is now the snapping provider, so it cannot be cast to the upstream type. The snapping provider keeps the upstream provider alive through `upstream`.

## What it does

- **Which line:** the leg the renderer shows (`routeLegIndex`), built the same way the renderer draws it. Only positions on that leg's floor are snapped.
- **Snapping on:** a position within `snapDistance` (5 m) of the line moves onto it.
- **Snapping off:** after `releaseCount` (3) positions in a row further than `releaseDistance` (10 m). Between the two distances a snapped position stays snapped, so the dot does not flicker on and off the line. A single far position holds the dot where it was.
- **Where on the line:** while snapped, only the part of the line the user can have reached is searched: `maxBacktrack` (3 m) behind the last snapped point, and `lookAhead` (10 m) plus `maxWalkingSpeed` (2 m/s) times the time since then ahead. A route that comes back along a nearby corridor does not pull the dot across. When free, the whole line is searched. In both cases, when two parts of the line are about equally close, the one nearer the last snapped point (the route start for a new route) wins (`progressWeight`). A part that is closer by more than `maxProgressPenalty` (5 m) always wins.
- **Wrong part of the line:** a snapped dot can follow the wrong one of two corridors side by side. When another part of the line keeps matching the positions better, by more than `relocationMargin` (2 m) each and `relocationEvidence` (6 m) in total over at least `releaseCount` positions, the dot moves there. `SnapResult.relocated` marks that position. The same rule moves the dot after the user skips ahead along the route. A `relocationEvidence` of `.infinity` turns the rule off; with `0` a single position is enough.
- **What is kept:** floor, accuracy, bearing and timestamp come from your provider unchanged. Only the coordinate moves.
- **Repeats:** a position with the same coordinate and floor as the previous one, such as a compass update, does not count again.

Change the values with `snapping.configuration = SnapConfiguration(snapDistance: 4, releaseDistance: 8)`. Turn snapping off with `snapping.isEnabled = false`. Both start the snapping afresh.

Values that cannot work are corrected, not rejected: a value that is not a number becomes the default, a negative one `0`, `releaseDistance` is at least `snapDistance`, `releaseCount` at least `1`, and `progressWeight` at most `1`. `SnapConfiguration.sanitized` shows what is used.

## Things to know

- **Everything sees the snapped position.** That includes the floor selector, `MPMapControlDelegate.onPositionUpdate`, and live route updates. Live route updates decide from the position whether the user is off the route, at 20 m. If you use them, keep `releaseDistance` well below that.
- **The dot can still hop along the line.** Snapping fixes the distance across the line, not along it. MapsIndoors does not animate the blue dot, so it jumps from position to position.
- **Corridors closer together than the positioning error cannot be told apart.** On a route that runs out and back along corridors a few metres apart, the dot is on the line but can be on the wrong pass for a while. In generated walks over a mix of route shapes (straight, L, zig-zag, U-turns, hairpins, serpentines, loops) with the default values and 2 m of noise, the share of positions on the wrong part was under 1% when following the route from its start, about 4% when starting part way along, and about 6% when standing still. With 4 m of noise it was about 6%, 8% and 14%. Where the corridors are only 2–3 m apart and the noise is that large or larger, expect much more, and the dot can jump between them.
- **The ends of the line clamp.** At the start and at the destination, the dot stays on the line's end until `releaseCount` positions in a row are further away than `releaseDistance`.

## Record and tune

Record walks along real routes, then replay them to tune the values without walking again:

```swift
let recorder = SnapTraceRecorder(name: "Entrance to meeting room 2.14")
recorder.attach(to: snapping)
// … walk the route …
try recorder.traceData().write(to: fileURL)
```

```swift
let trace = try SnapTrace.decode(from: Data(contentsOf: fileURL))
let results = trace.replay(configuration: SnapConfiguration(snapDistance: 4))
let share = Double(results.filter(\.isSnapped).count) / Double(results.count)
```

`attach(to:)` replaces the provider's `onSample` closure. To log and record at the same time, set `onSample` yourself and call `recorder.record(sample)` in it.

The trace keeps every point where the live snapping started afresh (a new route or leg, new values, snapping turned on or off), so a replay with the same values gives what the user saw. The values themselves are not recorded: a change of values during a recording is replayed as a fresh start with the values you pass.

A recorded trace holds real venue coordinates. Treat it as customer data.

## Development

```
xcodebuild test -scheme MapsIndoorsRouteSnapping-Package -destination 'platform=iOS Simulator,name=iPhone 16,OS=26.5'
swift format lint --strict --recursive Sources Tests Package.swift
```

Use any installed iPhone simulator; `OS` is needed when that simulator is not on the newest installed iOS.

- `RouteSnappingCore` is the snapping logic, with no MapsIndoors import. `RouteSnapper` is a value type, tested on hand-built positions, generated walks with seeded noise, and the traces in `Tests/RouteSnappingCoreTests/Traces`.
- `MapsIndoorsRouteSnapping` is the position provider, the recorder, and building a line from an `MPRouteLeg`.
- Every trace in `Traces/` is replayed by `RecordedTraceTests`. See the README there.
