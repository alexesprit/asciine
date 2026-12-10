import AsciineCLI
import AsciineEngine
import Foundation

private let frameFields = """
    end pid view display width height cols rows denser fps hud music performance lowest thumbnail seconds callbacks updates
    callback_ms max_callback_ms max_interval_ms cpu_ms wait_ms gpu_ms gpu_count geometry_ms resolve_ms glow_ms packing_ms
    """.split(whereSeparator: \.isWhitespace).map(String.init)
private let reefFrameFields = ["asciine_display", "asciine_preset", "asciine_seed"]
private let allFrameFields = frameFields + reefFrameFields + ["backend"]

struct Frame {
    let values: [String: Double]
    let hasBackend: Bool
    var technique: String?

    subscript(_ key: String) -> Double { values[key]! }
    var identity: String { "\(self["pid"]):\(self["view"])" }
    var displayShape: [Double] { ["display", "width", "height", "cols", "rows"].map { self[$0] } }

    func matches(_ expected: [String: Any], benchmark: Bool) -> Bool {
        let scale = CellScale(saved: expected["cellScale"], legacyDenser: expected["denser"])
        guard self["cellScale"] == scale.rawValue else { return false }
        if let intendedTechnique = expected["technique"] as? String, technique != intendedTechnique {
            return false
        }
        var fields = ["fps": "frameLimit", "hud": "hud"]
        if benchmark {
            guard hasBackend else { return false }
            fields["performance"] = "showPerformance"
            fields["lowest"] = "lowest"
            fields["music"] = "music"
            guard let bindings = expected["benchmarkReefs"] as? [[String: Any]],
                bindings.compactMap(BenchmarkReef.init).contains(where: { reef in
                    Double(reef.displayID) == self["asciine_display"] && Double(reef.width) == self["width"]
                        && Double(reef.height) == self["height"]
                        && self["asciine_preset"] == 1
                        && Double(reef.seed) == self["asciine_seed"]
                })
            else { return false }
        }
        let backend = RenderBackend(rawValue: expected["backend"] as? String ?? "") ?? .cpu
        return self["backend"] == Double(backend.telemetryID) && self["thumbnail"] == 0 && self["cols"] > 0
            && self["rows"] > 0 && self["updates"] > 0
            && fields.allSatisfy { key, preference in
                (expected[preference] as? NSNumber)?.doubleValue == self[key]
            }
    }
}

func parseFrames(_ raw: String) throws -> [Frame] {
    try raw.split(whereSeparator: \.isNewline).compactMap { line in
        guard let event = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any],
            let message = event["eventMessage"] as? String, message.hasPrefix("ASCIINE_ENERGY ")
        else { return nil }
        var tokens = message.split(whereSeparator: \.isWhitespace).dropFirst()
        var technique: String?
        if tokens.count == allFrameFields.count + 2, let label = tokens.popLast() {
            let value = String(label)
            guard RenderTechnique(rawValue: value) != nil || value == "mixed" || value == "unavailable" else {
                throw BenchmarkError("Invalid effective technique in ASCIINE_ENERGY telemetry.")
            }
            technique = value
        }
        var values = tokens.compactMap { Double($0) }
        let hasCellScale = tokens.count == allFrameFields.count + 1
        guard values.count == tokens.count, values.allSatisfy(\.isFinite),
            hasCellScale || [frameFields.count, allFrameFields.count - 1, allFrameFields.count].contains(values.count)
        else {
            throw BenchmarkError("Incomplete ASCIINE_ENERGY telemetry.")
        }
        if values.count < allFrameFields.count {
            values += Array(repeating: 0, count: allFrameFields.count - values.count)
        }
        var fields = Dictionary(uniqueKeysWithValues: zip(allFrameFields, values))
        if hasCellScale {
            guard let scale = CellScale(rawValue: values[allFrameFields.count]) else {
                throw BenchmarkError("Invalid cell scale in ASCIINE_ENERGY telemetry.")
            }
            fields["cellScale"] = scale.rawValue
        } else {
            guard let denser = fields["denser"], denser == 0 || denser == 1 else {
                throw BenchmarkError("Invalid density in ASCIINE_ENERGY telemetry.")
            }
            fields["cellScale"] = denser == 1 ? CellScale.denser.rawValue : CellScale.normal.rawValue
        }
        return Frame(values: fields, hasBackend: tokens.count >= allFrameFields.count, technique: technique)
    }
}

func runtimeRows(since: Double, parse: Bool = true) throws -> (String, [Frame]) {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
    let start = formatter.string(from: Date(timeIntervalSince1970: since))
    let raw = try capture([
        "/usr/bin/log", "show", "--start", start, "--style", "ndjson", "--predicate",
        #"subsystem == "io.github.alexesprit.asciine" AND category == "EnergyBenchmark""#,
    ])
    return (raw, parse ? try parseFrames(raw).filter { $0["end"] >= since } : [])
}

func verifyFrames(_ rows: [Frame], expected: [String: Any], count: Int, benchmark: Bool = false) throws -> [String:
    Frame]
{
    var views: [String: Frame] = [:]
    for row in rows where row["updates"] > 0 {
        if (views[row.identity]?["end"] ?? 0) <= row["end"] { views[row.identity] = row }
    }
    guard views.count == count, views.values.allSatisfy({ $0.matches(expected, benchmark: benchmark) }) else {
        throw BenchmarkError(
            "Expected \(count) full-size rendering views with the requested settings. Found \(views.count) rendering views."
        )
    }
    return views
}

func assignDisplays(_ views: [String: Frame], to displays: [Display]) throws -> [String: Display] {
    var remaining = displays
    var assigned: [String: Display] = [:]
    func fits(_ display: Display, _ frame: Frame) -> Bool {
        Double(display.width) == frame["width"] && Double(display.height) == frame["height"]
    }
    for (key, row) in views {
        if let index = remaining.firstIndex(where: { Double($0.id) == row["display"] && fits($0, row) }) {
            assigned[key] = remaining.remove(at: index)
        }
    }
    for (key, row) in views where assigned[key] == nil {
        let candidates = remaining.indices.filter { fits(remaining[$0], row) }
        guard candidates.count == 1, let index = candidates.first else {
            throw BenchmarkError("Could not uniquely match a saver view to a physical display.")
        }
        assigned[key] = remaining.remove(at: index)
    }
    guard
        views.allSatisfy({ key, row in
            row["asciine_display"] == 0 || assigned[key].map { Double($0.id) } == row["asciine_display"]
        })
    else {
        throw BenchmarkError("A benchmark scene rendered on a different display than requested.")
    }
    return assigned
}

func summarizeFrames(
    _ rows: [Frame], expected: [String: Any]?, displays: [Display],
    start: Double, end: Double, minimum: Double
) throws -> [[String: Any]] {
    let overlapping = rows.filter { $0["end"] > start && $0["end"] - $0["seconds"] < end }
    let frames = overlapping.filter { start <= $0["end"] - $0["seconds"] && $0["end"] <= end && $0["seconds"] > 0 }
    guard let expected else {
        if !overlapping.isEmpty { throw BenchmarkError("Detected saver rendering during the idle measurement.") }
        return []
    }
    let views = try verifyFrames(frames, expected: expected, count: displays.count, benchmark: true)
    guard overlapping.allSatisfy({ views[$0.identity] != nil && $0.matches(expected, benchmark: true) }) else {
        throw BenchmarkError("Unexpected preview, settings or extra view during measurement.")
    }
    let assigned = try assignDisplays(views, to: displays)
    return try assigned.sorted { $0.value.id < $1.value.id }.map { key, display in
        let view = frames.filter { $0.identity == key }.sorted { $0["end"] < $1["end"] }
        let elapsed = view.reduce(0) { $0 + $1["seconds"] }
        let gaps = zip(view, view.dropFirst()).map { first, second in
            abs(second["end"] - second["seconds"] - first["end"])
        }
        guard elapsed >= minimum, gaps.allSatisfy({ $0 <= 0.05 }), let first = view.first else {
            throw BenchmarkError("Missing or non-contiguous frame telemetry for \(display.name).")
        }
        guard
            view.allSatisfy({
                $0.displayShape == first.displayShape && $0["asciine_display"] == first["asciine_display"]
                    && $0["asciine_preset"] == first["asciine_preset"] && $0["asciine_seed"] == first["asciine_seed"]
            })
        else {
            throw BenchmarkError("Display mapping, preset, seed, or render dimensions changed for \(display.name).")
        }
        func total(_ metric: String) -> Double { view.reduce(0) { $0 + $1[metric] } }
        let callbacks = total("callbacks")
        let gpuSamples = total("gpu_count")
        guard callbacks > 0 else { throw BenchmarkError("No frame callbacks for \(display.name).") }
        var summary: [String: Any] = [
            "display": display.name, "display_id": display.id,
            "preset": "blue", "seed": UInt32(first["asciine_seed"]),
            "target": "\(display.width)×\(display.height)", "grid": "\(Int(first["cols"]))×\(Int(first["rows"]))",
            "cellScale": first["cellScale"],
            "seconds": elapsed, "fps": total("updates") / elapsed, "callback_fps": callbacks / elapsed,
            "pid": Int(first["pid"]), "view_id": Int(first["view"]),
            "backend_id": Int(first["backend"]), "updates": total("updates"), "callbacks": callbacks,
            "gpu_samples": gpuSamples,
            "interval_ms": 1000 * elapsed / callbacks,
            "peak_interval_ms": view.map { $0["max_interval_ms"] }.max()!,
            "peak_callback_ms": view.map { $0["max_callback_ms"] }.max()!,
        ]
        summary["technique"] = first.technique
        summary["gpu_ms"] = gpuSamples > 0 ? total("gpu_ms") / gpuSamples as Any : NSNull()
        for metric in ["callback_ms", "cpu_ms", "wait_ms", "geometry_ms", "resolve_ms", "glow_ms", "packing_ms"] {
            summary[metric] = total(metric) / callbacks
        }
        return summary
    }
}

struct PowerSummary {
    let seconds: Double
    let samples: Int
    let averages, medians, coverage, thermal: [String: Double]
    let combinedJoules: Double?

    func fullPower(_ rail: String) -> Double? {
        guard coverage[rail] == seconds else { return nil }
        return averages[rail]
    }

    var fullCombinedPower: Double? { fullPower(combinedRail) }

    var values: [String: Any] {
        [
            "seconds": seconds, "samples": samples, "averages": averages, "medians": medians, "coverage": coverage,
            "thermal": thermal, "combined_joules": combinedJoules as Any? ?? NSNull(),
        ]
    }
}

let combinedRail = "Combined Power (W)"

func summarizePower(_ raw: String, minimum: Double) throws -> PowerSummary {
    let header = try NSRegularExpression(
        pattern: #"^\*+ Sampled system activity .*?\(([\d.]+)ms elapsed\).*?$"#,
        options: .anchorsMatchLines)
    let source = raw as NSString
    let headers = header.matches(in: raw, range: NSRange(location: 0, length: source.length))
    var totals: [String: (weighted: Double, seconds: Double)] = [:]
    var thermal: [String: Double] = [:]
    var readings: [String: [(value: Double, seconds: Double)]] = [:]
    var duration = 0.0
    for (index, match) in headers.enumerated() {
        guard let elapsed = Double(source.substring(with: match.range(at: 1))), elapsed > 0 else {
            throw BenchmarkError("Invalid powermetrics sample duration.")
        }
        let weight = elapsed / 1000
        duration += weight
        let start = NSMaxRange(match.range)
        let end = index + 1 < headers.count ? headers[index + 1].range.location : source.length
        let body = source.substring(with: NSRange(location: start, length: end - start))
        var metrics: [String: Double] = [:]
        for line in body.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: ":", maxSplits: 1)
            guard parts.count == 2 else { continue }
            let label = parts[0].trimmingCharacters(in: .whitespaces)
            let name = label.hasPrefix("Combined Power") ? "Combined Power" : label
            let reading = parts[1].trimmingCharacters(in: .whitespaces)
            let lower = name.lowercased()
            if lower == "current pressure level" || lower == "thermal pressure" {
                thermal[reading, default: 0] += weight
            }
            let measured = ["power", "frequency", "residency", "fan", "temperature"].contains { lower.contains($0) }
            if measured,
                let metric = matches(
                    #"^(-?(?:\d+(?:\.\d*)?|\.\d+))\s*(mW|W|MHz|GHz|%|rpm|°C|C)(?=\s|$)"#,
                    in: reading, options: .caseInsensitive
                ).first,
                let number = Double(metric[1])
            {
                let unit = metric[2].lowercased()
                switch unit {
                case "mw": metrics["\(name) (W)"] = number / 1000
                case "ghz": metrics["\(name) (MHz)"] = number * 1000
                default: metrics["\(name) (\(metric[2]))"] = number
                }
            }
            if lower.contains("residency") {
                for metric in matches(#"(\d+) MHz:\s*([\d.]+)%"#, in: reading) {
                    metrics["\(name) at \(metric[1]) MHz (%)"] = Double(metric[2])
                }
            }
        }
        for (name, value) in metrics {
            readings[name, default: []].append((value, weight))
            totals[name, default: (0, 0)].weighted += value * weight
            totals[name, default: (0, 0)].seconds += weight
        }
    }
    guard duration >= minimum else { throw BenchmarkError("Only \(format(duration)) seconds of powermetrics data.") }
    for rail in ["CPU Power (W)", "GPU Power (W)"] {
        let covered = totals[rail]?.seconds ?? 0
        guard covered >= minimum else {
            throw BenchmarkError(
                "Only \(format(covered)) seconds of \(rail) readings. Expected at least \(Int(minimum)).")
        }
    }
    let medians = readings.mapValues { samples in
        let midpoint = samples.reduce(0) { $0 + $1.seconds } / 2
        var elapsed = 0.0
        let sorted = samples.sorted { $0.value < $1.value }
        for (index, sample) in sorted.enumerated() {
            elapsed += sample.seconds
            if abs(elapsed - midpoint) < 1e-9, index + 1 < sorted.count {
                return (sample.value + sorted[index + 1].value) / 2
            }
            if elapsed >= midpoint { return sample.value }
        }
        return sorted.last!.value
    }
    return PowerSummary(
        seconds: duration, samples: headers.count,
        averages: totals.mapValues { $0.weighted / $0.seconds },
        medians: medians, coverage: totals.mapValues(\.seconds), thermal: thermal,
        combinedJoules: totals[combinedRail]?.weighted)
}

func format(_ value: Double?, digits: Int = 2) -> String {
    value.map { String(format: "%.*f", digits, $0) } ?? "Unavailable"
}

struct ScenarioResult {
    let power: PowerSummary
    let views: [[String: Any]]
    let idle: PowerSummary?

    var values: [String: Any] {
        let fps = views.compactMap { $0["fps"] as? Double }.reduce(0, +)
        let watts = power.fullCombinedPower
        let delta = watts.flatMap { total in idle?.fullCombinedPower.map { total - $0 } }
        return [
            "power": power.values, "views": views, "active_view_count": views.count, "updates_per_second": fps,
            "combined_mj_per_update": (fps > 0 ? watts.map { 1000 * $0 / fps } : nil) as Any? ?? NSNull(),
            "idle_baseline": idle?.values as Any? ?? NSNull(),
            "idle_adjusted_combined_watts": delta as Any? ?? NSNull(),
            "idle_adjusted_combined_joules": delta.map { $0 * power.seconds } as Any? ?? NSNull(),
            "idle_adjusted_combined_mj_per_update": (fps > 0 ? delta.map { 1000 * $0 / fps } : nil) as Any? ?? NSNull(),
        ]
    }
}

func report(_ output: URL, _ results: [String: ScenarioResult], problem: String? = nil) throws {
    var lines = [
        "# Asciine energy benchmark", "",
        "See [the benchmark protocol](../../energy-benchmark.md) for scope and limitations.", "",
    ]
    if let problem { lines += ["**Run incomplete.** \(problem)", ""] }
    lines += [
        "| Scenario | Samples | Seconds | CPU W | GPU W | Combined W | Δ combined vs idle W | Combined J |",
        "| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |",
    ]
    let idle = results["idle"]?.power.fullCombinedPower
    for (name, _, _) in scenarios {
        guard let power = results[name]?.power else {
            lines.append("| \(name) | — | — | — | — | — | — | — |")
            continue
        }
        let delta = power.fullCombinedPower.flatMap { total in idle.map { total - $0 } }
        let metrics = ["CPU", "GPU", "Combined"].map { power.averages["\($0) Power (W)"] }
        let columns =
            [format(power.seconds)] + metrics.map { format($0) } + [format(delta), format(power.combinedJoules)]
        lines.append("| [\(name)](\(name)/) | \(power.samples) | \(columns.joined(separator: " | ")) |")
    }
    for (name, _, _) in scenarios {
        guard let result = results[name] else { continue }
        let thermal = result.power.thermal.sorted { $0.key < $1.key }
            .map { "\($0.key) \(format($0.value, digits: 1)) s" }.joined(separator: ", ")
        lines += ["", "## \(name)", "", "Thermal pressure · \(thermal.isEmpty ? "Unavailable" : thermal)", ""]
        for rail in ["CPU Power (W)", "GPU Power (W)", combinedRail] {
            if let covered = result.power.coverage[rail], covered < result.power.seconds {
                lines += ["\(rail) coverage · \(format(covered)) of \(format(result.power.seconds)) s", ""]
            }
        }
        lines += ["| Metric | Time-weighted mean |", "| --- | ---: |"]
        let metrics = result.power.averages
        for key in metrics.keys.sorted() where !key.contains("residency at ") {
            lines.append("| \(key) | \(format(metrics[key])) |")
        }
        for (pattern, label) in [
            ("temperature", "Temperature"), ("fan", "Fan speed"),
            ("CPU.*active residency|cluster.*active residency", "CPU active residency"),
            ("GPU.*active residency", "GPU active residency"),
        ] {
            if !metrics.keys.contains(where: { !matches(pattern, in: $0, options: .caseInsensitive).isEmpty }) {
                lines.append("| \(label) | Unavailable |")
            }
        }
        guard !result.views.isEmpty else { continue }
        lines += [
            "", "All timings are in milliseconds. CPU time is for the render callback thread.", "",
            "| Display | Preset | Seed | Target | Grid | Seconds | Updates/s | Callbacks/s | Interval mean / max | Callback wall mean / max | CPU | Metal wait | GPU | Geometry | Resolve | Glow | Pack |",
            "| --- | --- | ---: | --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |",
        ]
        for view in result.views {
            func number(_ key: String) -> String { format(view[key] as? Double) }
            let display = "\(view["display"]!) (\(view["display_id"]!))"
            let interval = "\(number("interval_ms")) / \(number("peak_interval_ms"))"
            let wall = "\(number("callback_ms")) / \(number("peak_callback_ms"))"
            let stages = ["cpu_ms", "wait_ms", "gpu_ms", "geometry_ms", "resolve_ms", "glow_ms", "packing_ms"].map(
                number)
            let columns =
                [
                    display, "\(view["preset"]!)", "\(view["seed"]!)", "\(view["target"]!)", "\(view["grid"]!)",
                    number("seconds"),
                    number("fps"), number("callback_fps"), interval, wall,
                ] + stages
            lines.append("| \(columns.joined(separator: " | ")) |")
        }
    }
    try write(lines.joined(separator: "\n") + "\n", to: output.appendingPathComponent("report.md"))
}
