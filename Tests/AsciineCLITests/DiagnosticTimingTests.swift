import AsciineDiagnostics
import Foundation
import Testing

struct DiagnosticTimingTests {
    @Test func readsOnlyCanonicalTimingSummaries() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        // Raw outputs without proof of canonical validation are not accepted.
        try Data("{}".utf8).write(to: root.appendingPathComponent("false-1.json"))
        #expect(throws: (any Error).self) {
            try TemporalCompare.structuredTimingSummary(folder: root, measuredFrames: 4)
        }
        var summary: [String: Any] = [
            "validation": "canonical-structured-v1", "measuredFrames": 4,
            "gpuMS": 2.0, "gpuSD": 1.0, "fps": 20.0, "allocatedBytes": 80,
            "temporalMS": 3.0, "temporalSamples": 6, "profiledFrames": 12,
        ]
        let file = root.appendingPathComponent("summary.json")
        try JSONSerialization.data(withJSONObject: summary).write(to: file)
        let result = try TemporalCompare.structuredTimingSummary(folder: root, measuredFrames: 4)
        #expect(result.gpuMS == 2 && result.temporalMS == 3)
        #expect(result.temporalSamples == 6 && result.profiledFrames == 12)
        #expect(throws: (any Error).self) {
            try TemporalCompare.structuredTimingSummary(folder: root, measuredFrames: 5)
        }
        summary["temporalMS"] = NSNull()
        summary["temporalSamples"] = 0
        try JSONSerialization.data(withJSONObject: summary).write(to: file)
        let missing = try TemporalCompare.structuredTimingSummary(folder: root, measuredFrames: 4)
        #expect(missing.temporalMS.isNaN && missing.temporalSamples == 0)
    }

    @Test func percentileUsesNearestRankWithoutSortingAgain() {
        #expect(nearestRankP95(sortedSamples: []) == nil)
        #expect(nearestRankP95(sortedSamples: [7]) == 7)
        let twenty = (1...20).map(Double.init)
        #expect(nearestRankP95(sortedSamples: twenty) == 19)
        let unsorted = Array(twenty.reversed())
        #expect(nearestRankP95(sortedSamples: unsorted.sorted()) == 19)
        #expect(nearestRankP95(sortedSamples: Array(twenty.prefix(19)) + [1_000_000]) == 19)
        #expect(nearestRankP95(sortedSamples: [1, 2, 3, 4, 5]) == 5)
        #expect(nearestRankP95(sortedSamples: (1...21).map(Double.init)) == 20)
        #expect(nearestRankP95(sortedSamples: twenty) != twenty[19])
    }
}
