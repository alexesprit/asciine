import Foundation
import Testing

@testable import AsciineBenchmark
import AsciineCLI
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

    private func telemetry(end: Int, backend: Int, technique: String? = nil) -> String {
        let fields = [
            "\(end) 1 1 1 960 600 192 60 1 30 1 0 0 0 0",
            "1 30 30 1 1 1 1 1 1 30 1 1 1 1",
            "1 1 7 \(backend) 0.5",
        ]
        let message = (fields + (technique.map { [$0] } ?? [])).joined(separator: " ")
        return #"{"eventMessage":"ASCIINE_ENERGY \#(message)"}"#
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
        #expect(gpu.trials.count == 1 && gpu.trials[0].fps == 0 && gpu.trials[0].cellScale == .denser)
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

    @Test func resolvesCellScaleAndMatchesLegacyTelemetry() throws {
        let plan = try BenchmarkPlan(["--mode": "single", "--cell-scale": "0.25"])
        #expect(plan.trials.first?.cellScale == .quarter)
        #expect(try CellScale.commandLine("0.5", density: "denser") == .denser)
        #expect(throws: (any Error).self) { try CellScale.commandLine("0.75", density: "denser") }
        #expect(throws: (any Error).self) { try CellScale.commandLine("0", density: nil) }
        #expect(throws: (any Error).self) { try BenchmarkPlan(["--cell-scale": "0.25"]) }

        let fields = [
            "20 1 1 1 960 600 192 60 1 30 1 0 0 0 0",
            "1 30 30 1 1 1 1 1 1 30 1 1 1 1",
            "1 1 7 0",
        ].joined(separator: " ")
        let legacy = #"{"eventMessage":"ASCIINE_ENERGY \#(fields)"}"#
        let current = #"{"eventMessage":"ASCIINE_ENERGY \#(fields) 0.25"}"#
        let rows = try parseFrames(legacy + "\n" + current)
        #expect(rows.map { $0["cellScale"] } == [0.5, 0.25])
        var expected: [String: Any] = ["denser": true, "frameLimit": 30, "hud": true]
        #expect(rows[0].matches(expected, benchmark: false))
        expected["cellScale"] = 0.25
        #expect(!rows[0].matches(expected, benchmark: false))
        #expect(rows[1].matches(expected, benchmark: false))
    }

    @Test func writesEffectiveSettings() throws {
        let output = try makeOutputDirectory()
        defer { try? files.removeItem(at: output) }

        let settings = output.appendingPathComponent("settings.plist")
        let legacySettings: [String: Any] = [
            "music": true, "volume": 0.2, "preset": "twilight", "hud": false, "lowest": 0.7, "denser": true,
            "technique": "path-tracing",
        ]
        try PropertyListSerialization.data(fromPropertyList: legacySettings, format: .xml, options: 0).write(
            to: settings)
        let effective = try updateSettings(settings, ["backend": "gpu", "frameLimit": 0])
        #expect(effective["backend"] as? String == "gpu" && effective["frameLimit"] as? Int == 0)
        #expect(effective["hud"] as? Bool == false && effective["music"] == nil && effective["volume"] == nil)
        #expect(effective["lowest"] == nil && effective["scene"] as? String == "aquarium")
        #expect(effective["cellScale"] as? Double == 0.5)
        let spheres = try updateSettings(settings, ["scene": "spheres"])
        #expect(spheres["scene"] as? String == "spheres")
        let stored = try readSettings(settings)
        #expect(stored["music"] as? Bool == true && stored["preset"] as? String == "twilight")
        #expect(stored["lowest"] as? Double == 0.7)
        #expect(stored["technique"] as? String == "path-tracing")
        let binding = BenchmarkReef(
            displayID: 1, displayUUID: "display", displayName: "Test", width: 960, height: 600, seed: 2_770_075_649)
        let quarter = try updateSettings(settings, ["cellScale": 0.25])
        #expect(quarter["cellScale"] as? Double == 0.25 && quarter["denser"] == nil)
        #expect(try readSettings(settings)["denser"] == nil)
        let scenario = try scenarioSettings(settings, cellScale: .normal, fps: 30, reefs: [binding], backend: "gpu")
        let bindings = scenario["benchmarkReefs"] as? [[String: Any]]
        #expect(scenario["music"] as? Bool == false && bindings?.first?["preset"] as? String == "blue")
        #expect(scenario["lowest"] as? Double == 0 && scenario["scene"] as? String == "aquarium")
        #expect(bindings?.first.flatMap(BenchmarkReef.init)?.seed == binding.seed)
        #expect(scenario["cellScale"] as? Double == 1 && scenario["denser"] as? Bool == false)
        #expect(scenario["technique"] as? String == "rasterization")
        #expect(try readSettings(settings)["technique"] as? String == "rasterization")
    }

    @Test func energyRequiresEffectiveRasterizationTelemetry() throws {
        let binding = BenchmarkReef(
            displayID: 1, displayUUID: "display", displayName: "Test", width: 960, height: 600, seed: 7)
        let expected: [String: Any] = [
            "backend": "gpu", "frameLimit": 30, "hud": true, "cellScale": 0.5,
            "lowest": 0, "music": false, "showPerformance": false, "benchmarkReefs": [binding.values],
            "technique": "rasterization",
        ]
        let raster = try parseFrames(telemetry(end: 20, backend: 1, technique: "rasterization"))
        #expect(try verifyFrames(raster, expected: expected, count: 1, benchmark: true).count == 1)
        for technique in ["path-tracing", "mixed", "unavailable", nil] {
            let rows = try parseFrames(telemetry(end: 20, backend: 1, technique: technique))
            #expect(throws: BenchmarkError.self) {
                try verifyFrames(rows, expected: expected, count: 1, benchmark: true)
            }
        }
        #expect(throws: BenchmarkError.self) {
            try parseFrames(telemetry(end: 20, backend: 1, technique: "unknown"))
        }
    }

    @Test func fpsTelemetryDetectsEarlyMismatchEvenWithCleanTail() throws {
        let binding = BenchmarkReef(
            displayID: 1, displayUUID: "display", displayName: "Test", width: 960, height: 600, seed: 7)
        let expected: [String: Any] = [
            "backend": "gpu", "frameLimit": 30, "hud": true, "cellScale": 0.5,
            "lowest": 0, "music": false, "showPerformance": false, "benchmarkReefs": [binding.values],
        ]
        let clean = try parseFrames((101...161).map { telemetry(end: $0, backend: 1) }.joined(separator: "\n"))
        let before = try parseFrames(telemetry(end: 100, backend: 0))
        let wrong = try parseFrames(telemetry(end: 101, backend: 0))
        #expect(try verifyFPSTelemetry(before + clean, start: 100, end: 160.5, expected: expected)["end"] == 101)
        #expect(throws: BenchmarkError.self) {
            try verifyFPSTelemetry(wrong + clean.dropFirst(), start: 100, end: 160.5, expected: expected)
        }
        #expect(throws: BenchmarkError.self) {
            try verifyFPSTelemetry(clean.suffix(30).map { $0 }, start: 100, end: 160.5, expected: expected)
        }
        #expect(throws: BenchmarkError.self) {
            try verifyFPSTelemetry(clean.filter { $0["end"] != 120 }, start: 100, end: 160.5, expected: expected)
        }
        #expect(throws: BenchmarkError.self) {
            try verifyFPSTelemetry(Array(clean.dropLast()), start: 100, end: 160.5, expected: expected)
        }
        #expect(try verifyFPSTelemetry(clean, start: 100.01, end: 101.01, expected: expected)["end"] == 101)
    }

    @Test func comparesLegacyAndCurrentRunsWithRecordedCellScales() throws {
        let output = try makeOutputDirectory()
        defer { try? files.removeItem(at: output) }
        let cpu = output.appendingPathComponent("cpu")
        let gpu = output.appendingPathComponent("gpu")
        let views: [[String: Any]] = (1...3).map { display in
            [
                "display_id": display, "display": "Test \(display)", "target": "960×600", "grid": "192×60",
                "preset": "blue", "seed": 7, "fps": 30.0,
            ]
        }
        for (backend, root) in [("cpu", cpu), ("gpu", gpu)] {
            for scenario in scenarios {
                let directory = root.appendingPathComponent(scenario.name)
                try files.createDirectory(at: directory, withIntermediateDirectories: true)
                try saveJSON(["views": views], to: directory.appendingPathComponent("summary.json"))
                guard let scale = scenario.cellScale else { continue }
                var configuration: [String: Any] = ["backend": backend]
                configuration["cellScale"] = backend == "gpu" ? scale.rawValue : nil
                configuration["denser"] = backend == "cpu" ? scale.legacyDenser : nil
                configuration["technique"] = backend == "gpu" ? "rasterization" : nil
                try saveJSON(configuration, to: directory.appendingPathComponent("configuration.json"))
            }
        }
        try compareRuns(cpu: cpu.path, gpu: gpu.path)
        let normal = cpu.appendingPathComponent("normal-30/configuration.json")
        let invalid: [[String: Any]] = [
            [:], ["denser": 0], ["cellScale": true], ["cellScale": "bad", "denser": false], ["cellScale": 0.5],
        ]
        for var configuration in invalid {
            configuration["backend"] = "cpu"
            try saveJSON(configuration, to: normal)
            #expect(throws: BenchmarkError.self) { try compareRuns(cpu: cpu.path, gpu: gpu.path) }
        }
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
