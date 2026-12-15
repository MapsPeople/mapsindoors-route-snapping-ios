import Foundation
import Testing

@testable import RouteSnappingCore

/// Replays every trace in `Traces/` and checks rules that hold for any walk, rather than exact outputs,
/// so tuning the configuration does not break them.
@Suite("Recorded traces")
struct RecordedTraceTests {
    static let configuration = SnapConfiguration()

    static var traceFiles: [URL] {
        let urls = Bundle.module.urls(forResourcesWithExtension: "json", subdirectory: "Traces") ?? []
        return urls.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    @Test("There is at least one trace")
    func tracesExist() {
        #expect(!Self.traceFiles.isEmpty)
    }

    @Test("Replaying a trace keeps its rules", arguments: traceFiles)
    func replay(file: URL) throws {
        let trace = try SnapTrace.decode(from: Data(contentsOf: file))
        let results = trace.replay(configuration: Self.configuration)
        #expect(results.count == trace.fixes.count)

        var transitions = 0
        for (index, result) in results.enumerated() {
            let fix = trace.fixes[index]
            if result.isSnapped {
                // Every snapped position is on the line shown with it.
                let line = try #require(fix.line.flatMap(trace.routeLine(at:)), "\(file.lastPathComponent) position \(index): snapped without a line")
                #expect(line.project(result.coordinate).offset < 0.01, "\(file.lastPathComponent) position \(index) is off the line")
            }
            guard index > 0 else { continue }
            let previous = results[index - 1]
            if previous.isSnapped != result.isSnapped {
                transitions += 1
            }
            // Within one run on the same line, the dot moves back no more than the allowance, unless it relocates.
            if previous.isSnapped, result.isSnapped, !result.relocated, trace.fixes[index - 1].line == fix.line, let before = previous.distanceAlong, let after = result.distanceAlong {
                #expect(before - after <= Self.configuration.maxBacktrack + 1e-6, "\(file.lastPathComponent) position \(index) moved back \(before - after) m")
            }
        }

        if let minShare = trace.expect?.minSnappedShare {
            let share = Double(results.filter(\.isSnapped).count) / Double(max(results.count, 1))
            #expect(share >= minShare, "\(file.lastPathComponent): snapped share \(share)")
        }
        if let maxTransitions = trace.expect?.maxTransitionsPer100 {
            let per100 = Double(transitions) * 100 / Double(max(results.count, 1))
            #expect(per100 <= maxTransitions, "\(file.lastPathComponent): \(per100) transitions per 100 positions")
        }
    }
}
