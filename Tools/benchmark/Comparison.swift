import AsciineCLI
import AsciineEngine
import CoreFoundation
import Foundation

private func recordedCellScale(_ configuration: [String: Any]) -> CellScale? {
    if let value = configuration["cellScale"] {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        return CellScale(rawValue: number.doubleValue)
    }
    guard let denser = configuration["denser"] as? NSNumber, CFGetTypeID(denser) == CFBooleanGetTypeID()
    else { return nil }
    return denser.boolValue ? .denser : .normal
}

func compareRuns(cpu: String, gpu: String) throws {
    func load(_ base: String, _ scenario: String, _ name: String) throws -> [String: Any] {
        let file = URL(fileURLWithPath: base).appendingPathComponent(scenario).appendingPathComponent(name + ".json")
        let value = try JSONSerialization.jsonObject(with: Data(contentsOf: file))
        guard let object = value as? [String: Any] else { throw BenchmarkError("Invalid data in \(file.path).") }
        return object
    }

    func pair(_ a: Double?, _ b: Double?, digits: Int = 3) -> String {
        let delta = b.flatMap { b in a.map { b - $0 } }
        return "\(format(a, digits: digits)) → \(format(b, digits: digits)) (Δ \(format(delta, digits: digits)))"
    }

    func power(_ summary: [String: Any], rail: String) -> Double? {
        guard let power = summary["power"] as? [String: Any],
            let seconds = power["seconds"] as? Double, seconds > 0,
            let coverage = power["coverage"] as? [String: Double], coverage[rail] == seconds,
            let averages = power["averages"] as? [String: Double]
        else { return nil }
        return averages[rail]
    }

    var scenariosTable = [
        "| Scenario | Aggregate updates/s | CPU W | GPU W | Combined W | Combined mJ/update |",
        "| --- | ---: | ---: | ---: | ---: | ---: |",
    ]
    var viewTable = [
        "| Scenario | Display | Updates/s | CPU ms/callback | GPU ms/submission |",
        "| --- | --- | ---: | ---: | ---: |",
    ]
    var includesLegacyHybrid = false
    var hasUnverifiedTechnique = false
    var workloadMismatches: [String] = []
    for (name, cellScale, _) in scenarios {
        let a = try load(cpu, name, "summary"), b = try load(gpu, name, "summary")
        let cpuW = "CPU Power (W)", gpuW = "GPU Power (W)", combinedW = "Combined Power (W)"
        let rails = [cpuW, gpuW, combinedW].map { pair(power(a, rail: $0), power(b, rail: $0)) }
        guard let cellScale else {
            scenariosTable.append("| \(name) | — | \(rails.joined(separator: " | ")) | — |")
            continue
        }

        var configA = try load(cpu, name, "configuration")
        var configB = try load(gpu, name, "configuration")
        guard recordedCellScale(configA) == cellScale, recordedCellScale(configB) == cellScale else {
            throw BenchmarkError("Missing, invalid, or mismatched character size for \(name).")
        }
        configA.removeValue(forKey: "cellScale")
        configA.removeValue(forKey: "denser")
        configB.removeValue(forKey: "cellScale")
        configB.removeValue(forKey: "denser")
        let backendA = configA.removeValue(forKey: "backend") as? String ?? "cpu"
        let backendB = configB.removeValue(forKey: "backend") as? String ?? ""
        for technique in [configA.removeValue(forKey: "technique"), configB.removeValue(forKey: "technique")] {
            if let technique {
                guard technique as? String == RenderTechnique.rasterization.rawValue else {
                    throw BenchmarkError("Expected a rasterization energy result for \(name).")
                }
            } else {
                hasUnverifiedTechnique = true
            }
        }
        includesLegacyHybrid = includesLegacyHybrid || backendB == "hybrid"
        // Music is muted during all measured rendering scenarios.
        configA.removeValue(forKey: "volume")
        configB.removeValue(forKey: "volume")
        guard backendA == "cpu", RenderBackend(rawValue: backendB) == .gpu,
            NSDictionary(dictionary: configA).isEqual(to: configB),
            let viewsA = a["views"] as? [[String: Any]], let viewsB = b["views"] as? [[String: Any]],
            viewsA.count == 3, viewsB.count == 3
        else {
            throw BenchmarkError("Backend, configuration or view count mismatch for \(name).")
        }

        var fpsA = 0.0, fpsB = 0.0
        for viewA in viewsA {
            guard let viewB = viewsB.first(where: { ($0["display_id"] as? Int) == (viewA["display_id"] as? Int) }),
                ["target", "grid", "preset", "seed"].allSatisfy({ key in
                    (viewA[key] as? NSObject)?.isEqual(viewB[key]) == true
                }),
                let display = viewA["display"] as? String,
                let rateA = viewA["fps"] as? Double, let rateB = viewB["fps"] as? Double,
                rateA > 0, rateB > 0
            else {
                throw BenchmarkError("Display, grid or scene mismatch for \(name).")
            }
            for view in [viewA, viewB] {
                if let technique = view["technique"] {
                    guard technique as? String == RenderTechnique.rasterization.rawValue else {
                        throw BenchmarkError("Expected effective rasterization telemetry for \(name) on \(display).")
                    }
                } else {
                    hasUnverifiedTechnique = true
                }
            }
            if throughputMismatch(rateA, rateB) { workloadMismatches.append("\(name) on \(display)") }
            fpsA += rateA
            fpsB += rateB
            let times = ["cpu_ms", "gpu_ms"].map { pair(viewA[$0] as? Double, viewB[$0] as? Double) }
            viewTable.append("| \(name) | \(display) | \(pair(rateA, rateB)) | \(times.joined(separator: " | ")) |")
        }
        let energy = pair(
            power(a, rail: combinedW).map { 1000 * $0 / fpsA },
            power(b, rail: combinedW).map { 1000 * $0 / fpsB })
        scenariosTable.append("| \(name) | \(pair(fpsA, fpsB)) | \(rails.joined(separator: " | ")) | \(energy) |")
    }
    var heading = ["# CPU → GPU", "", "Each cell includes the GPU minus CPU delta.", ""]
    if includesLegacyHybrid {
        heading += ["This comparison includes results from the earlier Hybrid implementation.", ""]
    }
    if hasUnverifiedTechnique {
        heading += [
            "Some historical runs lack effective technique evidence. Their rendering technique is unverified.", "",
        ]
    }
    if !workloadMismatches.isEmpty {
        heading += [
            "**Workload mismatch (>5% update-rate difference)** · " + workloadMismatches.joined(separator: ", "), "",
        ]
    }
    print((heading + scenariosTable + ["", ""] + viewTable).joined(separator: "\n"))
}

func throughputMismatch(_ a: Double, _ b: Double) -> Bool {
    abs(a - b) > 0.05 * max(a, b)
}

struct RunStatistics {
    let count: Int
    let mean, median, deviation: Double?

    init(_ values: [Double]) {
        let sorted = values.sorted()
        count = sorted.count
        guard !sorted.isEmpty else {
            mean = nil
            median = nil
            deviation = nil
            return
        }
        let average = sorted.reduce(0, +) / Double(count)
        mean = average
        median = (sorted[(count - 1) / 2] + sorted[count / 2]) / 2
        deviation = count > 1 ? sqrt(sorted.reduce(0) { $0 + pow($1 - average, 2) } / Double(count - 1)) : nil
    }
}

private func timing(_ run: ScenarioResult, _ metric: String, weight: String) -> Double? {
    var total = 0.0
    var samples = 0.0
    for view in run.views {
        guard let count = view[weight] as? Double, count > 0, let value = view[metric] as? Double else { return nil }
        total += count * value
        samples += count
    }
    return samples > 0 ? total / samples : nil
}

func comparisonReport(
    _ output: URL, plan: BenchmarkPlan, results: [String: ScenarioResult],
    problem: String? = nil, filename: String = "report.md"
) throws {
    let rails = ["CPU Power (W)", "GPU Power (W)", combinedRail]
    let absolute: [(String, (ScenarioResult) -> Double?)] =
        rails.flatMap { rail in
            [
                ("\(rail) mean", { $0.power.fullPower(rail) }),
                ("\(rail) median", { $0.power.fullPower(rail) == nil ? nil : $0.power.medians[rail] }),
            ]
        } + [
            ("Combined joules", { $0.power.fullCombinedPower == nil ? nil : $0.power.combinedJoules }),
            ("Combined mJ/update", { $0.values["combined_mj_per_update"] as? Double }),
            ("Updates/s across views", { $0.views.isEmpty ? nil : $0.values["updates_per_second"] as? Double }),
            ("CPU ms/callback", { timing($0, "cpu_ms", weight: "callbacks") }),
            ("GPU ms/timed submission", { timing($0, "gpu_ms", weight: "gpu_samples") }),
        ]
    let adjusted: [(String, (ScenarioResult) -> Double?)] = [
        ("Idle combined W", { $0.idle?.fullCombinedPower }),
        ("Idle-adjusted combined W", { $0.values["idle_adjusted_combined_watts"] as? Double }),
        ("Idle-adjusted combined J", { $0.values["idle_adjusted_combined_joules"] as? Double }),
        ("Idle-adjusted combined mJ/update", { $0.values["idle_adjusted_combined_mj_per_update"] as? Double }),
    ]

    var lines = ["# Asciine energy benchmark", ""]
    if let problem { lines += ["**Run incomplete.** \(problem)", ""] }
    lines += [
        "Mode **\(plan.mode.rawValue)** · Order **\(plan.order.rawValue)** · \(results.count)/\(plan.trials.count) runs collected",
        "",
        "Each column summarizes independent runs. SD is the sample standard deviation across runs.",
        "Power means and medians within a run are weighted by sample duration. Relative changes use the first selected target’s mean as the baseline.",
        "No significance tests were performed. Rail estimates cover the system hardware reported by powermetrics.", "",
        "## Run order", "", "| Run | Scenario | Target | Repetition | Status |",
        "| --- | --- | --- | ---: | --- |",
    ]
    for trial in plan.trials {
        let complete = results[trial.directory] != nil
        let directory = output.appendingPathComponent(trial.directory)
        let link =
            files.fileExists(atPath: directory.path) ? "[\(trial.directory)](\(trial.directory)/)" : trial.directory
        lines.append(
            "| \(link) | \(trial.scenario) | \(trial.target.label) | \(trial.repetition) | \(complete ? "Measured" : "No measurement") |"
        )
    }

    var seen: Set<String> = []
    for name in plan.trials.map(\.scenario) where seen.insert(name).inserted {
        let groups = plan.targets.map { target in
            plan.trials.filter { $0.scenario == name && $0.target.label == target.label }
                .compactMap { results[$0.directory] }
        }
        guard groups.contains(where: { !$0.isEmpty }) else { continue }
        lines += ["", "## \(name)", ""]
        let displayIDs = Set(groups.flatMap { $0.flatMap { $0.views.compactMap { $0["display_id"] as? UInt32 } } })
            .sorted()
        let firstColumn = ["Metric"] + plan.targets.map(\.label)
        let header = [
            "| \(firstColumn.joined(separator: " | ")) |",
            "| " + (["---"] + plan.targets.map { _ in "---:" }).joined(separator: " | ") + " |",
        ]
        for id in displayIDs {
            let means = groups.map { runs in
                RunStatistics(
                    runs.compactMap { run in
                        run.views.first { $0["display_id"] as? UInt32 == id }?["fps"] as? Double
                    }
                ).mean
            }
            let rates = means.compactMap { $0 }
            if let low = rates.min(), let high = rates.max(), throughputMismatch(low, high) {
                let ordered = zip(plan.targets, means).map { "\($0.label) \(format($1))" }.joined(separator: ", ")
                lines += [
                    "**Workload mismatch on display \(id).** Mean update rates differ by more than 5% (\(ordered) updates/s). Power reflects different delivered workloads.",
                    "",
                ]
            }
        }
        let perView: [(String, (ScenarioResult) -> Double?)] = displayIDs.map { id in
            (
                "Display \(id) updates/s",
                { run in
                    run.views.first { $0["display_id"] as? UInt32 == id }?["fps"] as? Double
                }
            )
        }

        for (heading, metrics) in [
            ("Absolute measurements", absolute + perView), ("Idle-adjusted measurements", adjusted),
        ] {
            guard heading != "Idle-adjusted measurements" || groups.contains(where: { $0.contains { $0.idle != nil } })
            else { continue }
            lines += ["### \(heading)", "", "Cells show mean / median / SD (available runs).", ""] + header
            for (metric, read) in metrics {
                let stats = groups.map { RunStatistics($0.compactMap(read)) }
                let cells = stats.enumerated().map { index, stat in
                    guard let mean = stat.mean else { return "Unavailable (0)" }
                    var cell =
                        "\(format(mean, digits: 3)) / \(format(stat.median, digits: 3)) / \(format(stat.deviation, digits: 3)) (\(stat.count))"
                    if index > 0, let baseline = stats[0].mean {
                        let delta = mean - baseline
                        cell += " · Δ \(format(delta, digits: 3))"
                        if baseline > 0 { cell += " (\(format(100 * delta / baseline))%)" }
                    }
                    return cell
                }
                lines.append("| " + ([metric] + cells).joined(separator: " | ") + " |")
            }
            lines.append("")
        }
    }
    try write(lines.joined(separator: "\n") + "\n", to: output.appendingPathComponent(filename))
}
