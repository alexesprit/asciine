import AsciineCLI
import AsciineEngine
import Foundation

func verifyFPSTelemetry(_ rows: [Frame], start: Double, end: Double, expected: [String: Any]) throws -> Frame {
    let overlapping = rows.filter { $0["end"] > start && $0["end"] - $0["seconds"] < end }
        .sorted { $0["end"] < $1["end"] }
    guard let first = overlapping.first, let last = overlapping.last,
        overlapping.allSatisfy({
            $0["seconds"] > 0 && $0.identity == first.identity && $0.displayShape == first.displayShape
                && $0["asciine_seed"] == 7 && $0.matches(expected, benchmark: true)
                && ($0.technique == nil || $0.technique == RenderTechnique.rasterization.rawValue)
        })
    else { throw BenchmarkError("Missing or inconsistent FPS telemetry in the measured interval.") }

    let precision = 0.05
    let contiguous = zip(overlapping, overlapping.dropFirst()).allSatisfy { a, b in
        abs(b["end"] - b["seconds"] - a["end"]) <= precision
    }
    // The host leaves the scheduler running after the measured counters stop so
    // the bucket that contains the end of the interval can be included.
    guard first["end"] - first["seconds"] <= start + precision,
        last["end"] >= end, contiguous
    else { throw BenchmarkError("Missing FPS telemetry coverage in the measured interval.") }
    return first
}

private func fpsTrial(bundle: URL, backend: RenderBackend, home: URL, warmup: Int, duration: Int) throws -> (
    updates: Int, seconds: Double, view: Frame
) {
    let pipe = Pipe()
    let process = try launch(
        [
            "/usr/bin/env", "CFFIXED_USER_HOME=\(home.path)", root.appendingPathComponent("build/asciine-host").path,
            bundle.path, "--fps-trial", backend.rawValue, "--fps-warmup", String(warmup), "--fps-duration",
            String(duration),
        ], output: pipe)
    defer {
        if process.isRunning {
            kill(process.processIdentifier, SIGKILL)
            process.waitUntilExit()
        }
    }

    let deadline = ProcessInfo.processInfo.systemUptime + Double(warmup + duration + 30)
    while process.isRunning {
        try interrupt.check()
        guard ProcessInfo.processInfo.systemUptime < deadline else { throw BenchmarkError("FPS trial timed out.") }
        Thread.sleep(forTimeInterval: 0.1)
    }
    let result = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        .split(whereSeparator: \.isWhitespace)
    guard process.terminationStatus == 0, result.count == 4, let updates = Int(result[0]), updates > 0,
        let seconds = Double(result[1]), seconds.isFinite, seconds > 0,
        let start = Double(result[2]), start.isFinite, let end = Double(result[3]), end.isFinite, end > start
    else { throw BenchmarkError("Invalid FPS trial for \(backend.title) using \(bundle.path).") }
    guard abs(end - start - seconds) <= 0.05 else {
        throw BenchmarkError("Wall clock moved relative to uptime during the FPS trial.")
    }

    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
    let raw = try capture([
        "/usr/bin/log", "show", "--start", formatter.string(from: Date(timeIntervalSince1970: floor(start))),
        "--style", "ndjson", "--predicate",
        "processIdentifier == \(process.processIdentifier) AND category == \"EnergyBenchmark\"",
    ])
    let rows = try parseFrames(raw)
    let settings = try readSettings(
        home.appendingPathComponent("Library/Application Support/io.github.alexesprit.asciine/settings.plist"))
    let expected: [String: Any] = [
        "backend": backend.rawValue, "frameLimit": 0, "cellScale": CellScale.denser.rawValue, "hud": true,
        "showPerformance": false,
        "lowest": 0, "music": false, "benchmarkReefs": settings["benchmarkReefs"] ?? [],
    ]
    let view = try verifyFPSTelemetry(rows, start: start, end: end, expected: expected)
    return (updates, seconds, view)
}

func compareFPS(before: URL, after: URL, output: URL, warmup: Int = 5, duration: Int = 12, repetitions: Int = 4) throws
{
    guard (1...60).contains(warmup), (1...300).contains(duration), (1...10).contains(repetitions) else {
        throw BenchmarkError("FPS warm-up must be 1–60 s, duration 1–300 s, and repetitions 1–10.")
    }
    let beforeHash = try hash(before.appendingPathComponent(saverExecutable))
    let afterHash = try hash(after.appendingPathComponent(saverExecutable))
    guard mkdir(output.path, 0o755) == 0 else { throw BenchmarkError("Could not create new directory \(output.path).") }
    print(output.path)
    let home = output.appendingPathComponent("home")
    try files.createDirectory(at: home, withIntermediateDirectories: false)
    let csv = try outputHandle(output.appendingPathComponent("trials.csv"))
    defer { try? csv.close() }
    try csv.write(contentsOf: Data("backend,build,updates,seconds,updates/s\n".utf8))

    var firstView: Frame?
    var table = ["| Backend | Before, mean ± SD | After, mean ± SD | Change |", "| --- | ---: | ---: | ---: |"]
    for backend in [RenderBackend.cpu, .gpu] {
        var rates: [String: [Double]] = [:]
        for _ in 0..<repetitions / 2 {
            for (label, bundle) in [("before", before), ("after", after), ("after", after), ("before", before)] {
                let trial = try fpsTrial(
                    bundle: bundle, backend: backend, home: home, warmup: warmup, duration: duration)
                if let firstView, firstView.displayShape != trial.view.displayShape {
                    throw BenchmarkError("Display or grid changed during the FPS comparison.")
                }
                firstView = trial.view
                let rate = Double(trial.updates) / trial.seconds
                rates[label, default: []].append(rate)
                let line = "\(backend.rawValue),\(label),\(trial.updates),\(trial.seconds),\(rate)\n"
                try csv.write(contentsOf: Data(line.utf8))
                print("\(backend.title) \(label): \(format(rate, digits: 1)) updates/s")
                fflush(stdout)
            }
        }
        if !repetitions.isMultiple(of: 2) {
            for (label, bundle) in [("before", before), ("after", after)] {
                let trial = try fpsTrial(
                    bundle: bundle, backend: backend, home: home, warmup: warmup, duration: duration)
                if let firstView, firstView.displayShape != trial.view.displayShape {
                    throw BenchmarkError("Display or grid changed during the FPS comparison.")
                }
                firstView = trial.view
                let rate = Double(trial.updates) / trial.seconds
                rates[label, default: []].append(rate)
                try csv.write(
                    contentsOf: Data("\(backend.rawValue),\(label),\(trial.updates),\(trial.seconds),\(rate)\n".utf8))
                print("\(backend.title) \(label): \(format(rate, digits: 1)) updates/s")
                fflush(stdout)
            }
        }
        let baseline = RunStatistics(rates["before", default: []])
        let candidate = RunStatistics(rates["after", default: []])
        guard let a = baseline.mean, let b = candidate.mean else { throw BenchmarkError("Missing FPS trials.") }
        let change = String(format: "%+.2f%%", (b / a - 1) * 100)
        table.append(
            "| \(backend.title) | \(format(a)) ± \(format(baseline.deviation)) | \(format(b)) ± \(format(candidate.deviation)) | \(change) |"
        )
    }
    guard let view = firstView else { throw BenchmarkError("Missing FPS telemetry.") }
    let report = """
        # Unlimited FPS comparison

        Display \(Int(view["display"])), \(Int(view["width"])) × \(Int(view["height"])) pixels, \(Int(view["cols"])) × \(Int(view["rows"])) cells, Denser, seed 7, fixed 12:00.
        Each trial used \(warmup) s of warmup and \(duration) s of measurement, with \(repetitions) trials per build and backend. Rates are layer updates/s.

        \(table.joined(separator: "\n"))

        Before `\(before.path)`, SHA-256 `\(beforeHash)`

        After `\(after.path)`, SHA-256 `\(afterHash)`

        [Individual trials](trials.csv)

        """
    let path = output.appendingPathComponent("report.md")
    try write(report, to: path)
    print(path.path)
}
