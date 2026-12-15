import Foundation
import RouteSnappingCore

/// Records the raw positions and shown route lines a ``RouteSnappingPositionProvider`` sees, as a `SnapTrace`.
///
/// A debugging aid: record walks along real routes, save the data, and replay it with
/// `SnapTrace.replay(configuration:)` to tune the snapping, or add it to the tests.
///
/// ```swift
/// let recorder = SnapTraceRecorder(name: "Entrance to meeting room 2.14")
/// recorder.attach(to: snapping)
/// // ... walk the route ...
/// try recorder.traceData().write(to: fileURL)
/// ```
@MainActor public final class SnapTraceRecorder {
    public private(set) var trace: SnapTrace

    public init(name: String, notes: String? = nil) {
        trace = SnapTrace(name: name, notes: notes)
    }

    /// Records every position the provider handles from now on. Replaces the provider's ``RouteSnappingPositionProvider/onSample``.
    public func attach(to provider: RouteSnappingPositionProvider) {
        provider.onSample = { [weak self] sample in
            self?.record(sample)
        }
    }

    public func record(_ sample: SnapSample) {
        trace.append(sample.fix, accuracy: sample.accuracy, line: sample.line, startsNewLine: sample.startsNewLine)
    }

    /// The trace as JSON.
    public func traceData() throws -> Data {
        try trace.encoded()
    }
}
