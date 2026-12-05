import Foundation

func checkBenchmark() throws {
    func labels(_ order: String, repetitions: String = "2") throws -> [String] {
        try BenchmarkPlan([
            "--mode": "compare", "--backends": "cpu,gpu", "--order": order,
            "--repetitions": repetitions,
        ]).trials.map(\.target.label)
    }
    let legacy = try BenchmarkPlan([:])
    precondition(legacy.trials.map(\.directory) == scenarios.map(\.name))
    precondition(legacy.minimumPower == 120 && legacy.minimumFrames == 120)
    let alternating = try labels("alternating")
    let abba = try labels("abba")
    let counterbalanced = try labels("counterbalanced")
    let forward = try labels("forward")
    precondition(alternating == ["cpu", "gpu", "cpu", "gpu"])
    precondition(abba == ["cpu", "gpu", "gpu", "cpu"] && counterbalanced == abba)
    precondition(forward == ["cpu", "cpu", "gpu", "gpu"])
    precondition((try? labels("abba", repetitions: "3")) == nil)
    precondition((try? BenchmarkTarget("hybrid")) == nil)
    let artifact = try BenchmarkTarget("v1=gpu@/tmp/old build/Asciine.saver")
    precondition(artifact.setting == "gpu" && artifact.bundle.path == "/tmp/old build/Asciine.saver")
    let gpu = try BenchmarkPlan(["--mode": "single", "--backend": "gpu", "--fps": "Unlimited", "--density": "denser"])
    precondition(gpu.trials.count == 1 && gpu.trials[0].fps == 0 && gpu.trials[0].denser == true)
    for fps in [1, 24, 30, 40, 45, 50, 60, 120] {
        let plan = try BenchmarkPlan(["--mode": "single", "--density": "denser", "--fps": String(fps)])
        precondition(plan.trials[0].fps == fps && plan.trials[0].scenario == "denser-\(fps)")
        precondition(FrameLimit(rawValue: fps)?.timerInterval == 1 / Double(fps))
        precondition(effectiveSettings(["frameLimit": fps])["frameLimit"] as? Int == fps)
    }
    for invalid in ["-1", "0", "24.5", "foo"] {
        precondition((try? BenchmarkPlan(["--mode": "single", "--fps": invalid])) == nil)
    }
    precondition(FrameLimit.unlimited.timerInterval == FrameLimit.fps30.timerInterval)

    func sample(_ duration: Int, _ watts: Double) -> String {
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
    let power = try summarizePower(sample(1000, 3) + sample(3000, 1), minimum: 4)
    precondition(power.fullCombinedPower == 1.5 && power.medians[combinedRail] == 1)
    precondition(power.thermal["Nominal"] == 4 && power.averages["Fan (rpm)"] == 3000)
    precondition(power.combinedJoules == 6)
    let idle = try summarizePower(sample(4000, 1), minimum: 4)
    let fixture = ScenarioResult(power: power, views: [["fps": 30.0]], idle: idle)
    precondition(fixture.values["idle_adjusted_combined_joules"] as? Double == 2)
    precondition(fixture.values["combined_mj_per_update"] as? Double == 50)
    precondition(throughputMismatch(30, 60) && !throughputMismatch(58, 60))
    let idleFrame = Frame(values: ["end": 2, "seconds": 1], hasBackend: true)
    let idleViews = try summarizeFrames([idleFrame], expected: nil, displays: [], start: 2.1, end: 4, minimum: 1)
    precondition(idleViews.isEmpty)
    precondition(
        (try? summarizeFrames([idleFrame], expected: nil, displays: [], start: 1.5, end: 4, minimum: 1)) == nil)

    let output = files.temporaryDirectory.appendingPathComponent("asciine-report-\(UUID().uuidString)")
    try files.createDirectory(at: output, withIntermediateDirectories: false)
    defer { try? files.removeItem(at: output) }

    let settings = output.appendingPathComponent("settings.plist")
    let legacySettings: [String: Any] = [
        "music": true, "volume": 0.2, "preset": "twilight", "hud": false, "lowest": 0.7,
    ]
    try PropertyListSerialization.data(fromPropertyList: legacySettings, format: .xml, options: 0).write(to: settings)
    let effective = try updateSettings(settings, ["backend": "gpu", "frameLimit": 0])
    precondition(effective["backend"] as? String == "gpu" && effective["frameLimit"] as? Int == 0)
    precondition(effective["hud"] as? Bool == false && effective["music"] == nil && effective["volume"] == nil)
    precondition(effective["lowest"] == nil && effective["scene"] as? String == "aquarium")
    let spheres = try updateSettings(settings, ["scene": "spheres"])
    precondition(spheres["scene"] as? String == "spheres")
    let stored = try readSettings(settings)
    precondition(stored["music"] as? Bool == true && stored["preset"] as? String == "twilight")
    precondition(stored["lowest"] as? Double == 0.7)
    let binding = BenchmarkReef(
        displayID: 1, displayUUID: "display", displayName: "Test", width: 960, height: 600, seed: 2_770_075_649)
    let scenario = try scenarioSettings(settings, denser: false, fps: 30, reefs: [binding], backend: "gpu")
    let bindings = scenario["benchmarkReefs"] as? [[String: Any]]
    precondition(scenario["music"] as? Bool == false && bindings?.first?["preset"] as? String == "blue")
    precondition(scenario["lowest"] as? Double == 0 && scenario["scene"] as? String == "aquarium")
    precondition(bindings?.first.flatMap(BenchmarkReef.init)?.seed == binding.seed)
    let comparison = try BenchmarkPlan(["--mode": "compare", "--backends": "cpu,gpu", "--order": "abba"])
    let measured = Dictionary(
        uniqueKeysWithValues: comparison.trials.map { trial in
            let fps = trial.target.label == "cpu" ? 30.0 : 60.0
            let run = ScenarioResult(power: power, views: [["display_id": UInt32(1), "fps": fps]], idle: idle)
            return (trial.directory, run)
        })
    try comparisonReport(output, plan: comparison, results: measured)
    let markdown = try String(contentsOf: output.appendingPathComponent("report.md"), encoding: .utf8)
    precondition(markdown.contains("Workload mismatch on display 1"))
    precondition(markdown.contains("1.500 / 1.500 / 0.000 (2)"))
    precondition(markdown.contains("Idle-adjusted combined J"))
    print("Benchmark checks passed.")
}
