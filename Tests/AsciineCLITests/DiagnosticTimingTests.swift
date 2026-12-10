import AsciineDiagnostics
import Foundation
import Testing

struct DiagnosticTimingTests {
    @Test func stageCoverageUsesIndependentDenominators() {
        var summary = RaytraceStageSummary()
        for frame in [
            ["always": 0.001, "partial": 0.002, "zero": 0],
            ["always": 0.003],
            ["always": 0.005, "partial": 0.004],
            ["always": 0.007],
        ] {
            summary.record(frame)
        }
        #expect(summary.count("always") == 4)
        #expect(summary.mean("always") == 0.004)
        #expect(summary.count("partial") == 2)
        #expect(summary.mean("partial") == 0.003)
        #expect(summary.mean("partial") != 0.0015)  // Previous total-frame denominator.
        #expect(summary.count("zero") == 1)
        #expect(summary.mean("zero") == 0)
        #expect(summary.count("temporal") == 0)
        #expect(summary.mean("temporal") == nil)
    }

    @Test func structuredTemporalTrialsPreserveCoverage() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        for profile in [false, true] {
            for trial in 1...3 {
                let folder = root.appendingPathComponent("\(profile)-\(trial)")
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                var result: [String: Any] = [
                    "schemaVersion": 2, "measurementVersion": 1, "status": "completed", "completedFrames": 4,
                    "plan": [
                        "profile": profile, "measuredFrames": 4, "warmupFrames": 30,
                        "firstWarmupFrame": 0, "firstMeasuredFrame": 30,
                    ],
                    "durationsMS": ["measurement": 200.0],
                    "samples": Array(
                        repeating: [
                            "gpuMS": Double(trial), "latencyMS": 5.0, "preparationMS": 1.0,
                        ], count: 4),
                    "timings": ["gpuMSPerFrame": Double(trial), "completionsPerSecond": 20.0],
                    "allocations": ["endBytes": 80],
                ]
                if profile {
                    result["stageSamplesMS"] = [["temporal": 2.0], [:], ["temporal": 4.0], [:]]
                }
                try JSONSerialization.data(withJSONObject: result).write(to: folder.appendingPathComponent("run.log"))
            }
        }
        let summary = try TemporalCompare.timingSummary(
            log: root.appendingPathComponent("run.log"), measuredFrames: 4, mode: "bounded")
        #expect(summary.gpuMS == 2)
        #expect(summary.temporalMS == 3)
        #expect(summary.temporalMS != 1.5)
        #expect(summary.temporalSamples == 6 && summary.profiledFrames == 12)
        #expect(summary.timingContract == "structured-v1")
        #expect(throws: (any Error).self) {
            try TemporalCompare.structuredTimingSummary(folder: root, measuredFrames: 5)
        }
        let corrupted = root.appendingPathComponent("false-1/run.log")
        let original = try Data(contentsOf: corrupted)
        var bad = try #require(JSONSerialization.jsonObject(with: original) as? [String: Any])
        bad["timings"] = ["gpuMSPerFrame": 999.0, "completionsPerSecond": 20.0]
        try JSONSerialization.data(withJSONObject: bad).write(to: corrupted)
        #expect(throws: (any Error).self) {
            try TemporalCompare.structuredTimingSummary(folder: root, measuredFrames: 4)
        }
        try original.write(to: corrupted)
        for trial in 1...3 {
            let file = root.appendingPathComponent("true-\(trial)/run.log")
            var result = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
            result["stageSamplesMS"] = [[:], [:], [:], [:]] as [[String: Double]]
            try JSONSerialization.data(withJSONObject: result).write(to: file)
        }
        let missing = try TemporalCompare.structuredTimingSummary(folder: root, measuredFrames: 4)
        #expect(missing.temporalMS.isNaN && missing.temporalSamples == 0)
    }

    @Test func percentileUsesNearestRank() {
        #expect(nearestRankP95([]) == nil)
        #expect(nearestRankP95([7]) == 7)
        let twenty = (1...20).map(Double.init)
        #expect(nearestRankP95(twenty) == 19)
        #expect(nearestRankP95(Array(twenty.reversed())) == 19)
        #expect(nearestRankP95(Array(twenty.prefix(19)) + [1_000_000]) == 19)
        #expect(nearestRankP95([4, 1, 5, 2, 3]) == 5)
        #expect(nearestRankP95((1...21).map(Double.init)) == 20)
        let old = twenty[min(Int(Double(twenty.count) * 0.95), twenty.count - 1)]
        #expect(old == 20)
        #expect(old != nearestRankP95(twenty))
    }
}
