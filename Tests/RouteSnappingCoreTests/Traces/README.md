# Traces

Every `*.json` file here is replayed by `RecordedTraceTests`. The format is `SnapTrace`.

- Record real walks with `SnapTraceRecorder` in an app that uses `RouteSnappingPositionProvider`, and add the file here.
- Set `expect` in a trace to give it pass marks: `minSnappedShare` and `maxTransitionsPer100`.
- `generated-detour.json` was made by `SyntheticTraceTests.exportTraces`.

Recorded traces hold real venue coordinates. Add a customer's trace only to a repository the customer has agreed to.
