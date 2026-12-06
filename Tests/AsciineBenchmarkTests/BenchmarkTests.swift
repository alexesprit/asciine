import Foundation
import Testing

@testable import AsciineBenchmark
@testable import AsciineEngine

struct BenchmarkTests {
    private func makeOutputDirectory() throws -> URL {
        let output = files.temporaryDirectory.appendingPathComponent("asciine-report-\(UUID().uuidString)")
        try files.createDirectory(at: output, withIntermediateDirectories: false)
        return output
    }

    private func sample(_ duration: Int, _ watts: Double) -> String {
        """
        **** Sampled system activity (\(duration)ms elapsed) ****
        CPU Power: 500 mW
        GPU Power: 1000 mW
        Combined Power (CPU + GPU + ANE): \(watts) W
        Current pressure level: Nominal
        CPU die temperature: 45 C
        Fan: 3000 rpm

        """
    }

    @Test func plansTrialsAndValidatesOptions() throws {
        func labels(_ order: String, repetitions: String = "2") throws -> [String] {
            try BenchmarkPlan([
                "--mode": "compare", "--backends": "cpu,gpu", "--order": order,
                "--repetitions": repetitions,
            ]).trials.map(\.target.label)
        }
        let legacy = try BenchmarkPlan([:])
        #expect(legacy.trials.map(\.directory) == scenarios.map(\.name))
        #expect(legacy.minimumPower == 120 && legacy.minimumFrames == 120)
        let alternating = try labels("alternating")
        let abba = try labels("abba")
        let counterbalanced = try labels("counterbalanced")
        let forward = try labels("forward")
        #expect(alternating == ["cpu", "gpu", "cpu", "gpu"])
        #expect(abba == ["cpu", "gpu", "gpu", "cpu"] && counterbalanced == abba)
        #expect(forward == ["cpu", "cpu", "gpu", "gpu"])
        #expect((try? labels("abba", repetitions: "3")) == nil)
        #expect((try? BenchmarkTarget("hybrid")) == nil)
        let artifact = try BenchmarkTarget("v1=gpu@/tmp/old build/Asciine.saver")
        #expect(artifact.setting == "gpu" && artifact.bundle.path == "/tmp/old build/Asciine.saver")
        let gpu = try BenchmarkPlan([
            "--mode": "single", "--backend": "gpu", "--fps": "Unlimited", "--density": "denser",
        ])
        #expect(gpu.trials.count == 1 && gpu.trials[0].fps == 0 && gpu.trials[0].denser == true)
        for fps in [1, 24, 30, 40, 45, 50, 60, 120] {
            let plan = try BenchmarkPlan(["--mode": "single", "--density": "denser", "--fps": String(fps)])
            #expect(plan.trials[0].fps == fps && plan.trials[0].scenario == "denser-\(fps)")
            #expect(FrameLimit(rawValue: fps)?.timerInterval == 1 / Double(fps))
            #expect(effectiveSettings(["frameLimit": fps])["frameLimit"] as? Int == fps)
        }
        for invalid in ["-1", "0", "24.5", "foo"] {
            #expect((try? BenchmarkPlan(["--mode": "single", "--fps": invalid])) == nil)
        }
        #expect(FrameLimit.unlimited.timerInterval == FrameLimit.fps30.timerInterval)
    }

    @Test func summarizesPowerAndFrames() throws {
        let power = try summarizePower(sample(1000, 3) + sample(3000, 1), minimum: 4)
        #expect(power.fullCombinedPower == 1.5 && power.medians[combinedRail] == 1)
        #expect(power.thermal["Nominal"] == 4 && power.averages["Fan (rpm)"] == 3000)
        #expect(power.combinedJoules == 6)
        let idle = try summarizePower(sample(4000, 1), minimum: 4)
        let fixture = ScenarioResult(power: power, views: [["fps": 30.0]], idle: idle)
        #expect(fixture.values["idle_adjusted_combined_joules"] as? Double == 2)
        #expect(fixture.values["combined_mj_per_update"] as? Double == 50)
        #expect(throughputMismatch(30, 60) && !throughputMismatch(58, 60))
        let idleFrame = Frame(values: ["end": 2, "seconds": 1], hasBackend: true)
        let idleViews = try summarizeFrames([idleFrame], expected: nil, displays: [], start: 2.1, end: 4, minimum: 1)
        #expect(idleViews.isEmpty)
        #expect(
            (try? summarizeFrames([idleFrame], expected: nil, displays: [], start: 1.5, end: 4, minimum: 1)) == nil)
    }

    @Test func writesEffectiveSettings() throws {
        let output = try makeOutputDirectory()
        defer { try? files.removeItem(at: output) }

        let settings = output.appendingPathComponent("settings.plist")
        let legacySettings: [String: Any] = [
            "music": true, "volume": 0.2, "preset": "twilight", "hud": false, "lowest": 0.7,
        ]
        try PropertyListSerialization.data(fromPropertyList: legacySettings, format: .xml, options: 0).write(
            to: settings)
        let effective = try updateSettings(settings, ["backend": "gpu", "frameLimit": 0])
        #expect(effective["backend"] as? String == "gpu" && effective["frameLimit"] as? Int == 0)
        #expect(effective["hud"] as? Bool == false && effective["music"] == nil && effective["volume"] == nil)
        #expect(effective["lowest"] == nil && effective["scene"] as? String == "aquarium")
        let spheres = try updateSettings(settings, ["scene": "spheres"])
        #expect(spheres["scene"] as? String == "spheres")
        let stored = try readSettings(settings)
        #expect(stored["music"] as? Bool == true && stored["preset"] as? String == "twilight")
        #expect(stored["lowest"] as? Double == 0.7)
        let binding = BenchmarkReef(
            displayID: 1, displayUUID: "display", displayName: "Test", width: 960, height: 600, seed: 2_770_075_649)
        let scenario = try scenarioSettings(settings, denser: false, fps: 30, reefs: [binding], backend: "gpu")
        let bindings = scenario["benchmarkReefs"] as? [[String: Any]]
        #expect(scenario["music"] as? Bool == false && bindings?.first?["preset"] as? String == "blue")
        #expect(scenario["lowest"] as? Double == 0 && scenario["scene"] as? String == "aquarium")
        #expect(bindings?.first.flatMap(BenchmarkReef.init)?.seed == binding.seed)
    }

    @Test func reportsThroughputMismatch() throws {
        let output = try makeOutputDirectory()
        defer { try? files.removeItem(at: output) }

        let power = try summarizePower(sample(1000, 3) + sample(3000, 1), minimum: 4)
        let idle = try summarizePower(sample(4000, 1), minimum: 4)
        let comparison = try BenchmarkPlan(["--mode": "compare", "--backends": "cpu,gpu", "--order": "abba"])
        let measured = Dictionary(
            uniqueKeysWithValues: comparison.trials.map { trial in
                let fps = trial.target.label == "cpu" ? 30.0 : 60.0
                let run = ScenarioResult(power: power, views: [["display_id": UInt32(1), "fps": fps]], idle: idle)
                return (trial.directory, run)
            })
        try comparisonReport(output, plan: comparison, results: measured)
        let markdown = try String(contentsOf: output.appendingPathComponent("report.md"), encoding: .utf8)
        #expect(markdown.contains("Workload mismatch on display 1"))
        #expect(markdown.contains("1.500 / 1.500 / 0.000 (2)"))
        #expect(markdown.contains("Idle-adjusted combined J"))
    }
}
