import AsciineCLI
import AsciineEngine
import CryptoKit
import Foundation

let installedSaver = files.homeDirectoryForCurrentUser.appendingPathComponent("Library/Screen Savers/Asciine.saver")
let saverExecutable = "Contents/MacOS/Asciine"

private func saverHostRunning() throws -> Bool {
    let (_, status) = try commandOutput(["/usr/bin/pgrep", "-u", String(getuid()), "-x", "legacyScreenSaver"])
    guard status == 0 || status == 1 else { throw BenchmarkError("Could not check for cached saver hosts.") }
    return status == 0
}

private func stopCachedSaver() throws {
    // The idle legacy host can retain the previous bundle.
    let (output, status) = try commandOutput(
        ["/usr/bin/killall", "-u", NSUserName(), "legacyScreenSaver"],
        mergeErrors: true)
    if status != 0 && !output.contains("No matching processes") {
        throw BenchmarkError(output.trimmingCharacters(in: .whitespacesAndNewlines))
    }
    try waitUntil("A cached legacy saver host is still running.", interruptible: false) { try !saverHostRunning() }
}

private func bundleFileNumber(_ path: URL) throws -> UInt64 {
    guard let number = try files.attributesOfItem(atPath: path.path)[.systemFileNumber] as? NSNumber else {
        throw BenchmarkError("Could not identify the saver bundle at \(path.path).")
    }
    return number.uint64Value
}

private func withTemporaryInstall(_ settings: URL, artifact: URL, operation: () throws -> Void) throws {
    let installed = installedSaver
    var directory = ObjCBool(false)
    guard files.fileExists(atPath: installed.path, isDirectory: &directory), directory.boolValue else {
        throw BenchmarkError("Install and select Asciine first: \(installed.path)")
    }
    let hadSettings = files.fileExists(atPath: settings.path)
    let original = hadSettings ? try Data(contentsOf: settings) : nil
    let permissions =
        hadSettings ? try files.attributesOfItem(atPath: settings.path)[.posixPermissions] as? NSNumber : nil
    let backup = installed.deletingLastPathComponent().appendingPathComponent(".asciine-energy-\(UUID().uuidString)")
    try files.createDirectory(at: backup, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    print("Recovery directory: \(backup.path)")
    fflush(stdout)
    let savedBundle = backup.appendingPathComponent("Asciine.saver")
    let staged = backup.appendingPathComponent("benchmark.saver")
    var installedFileNumber: UInt64?

    let runResult = Result {
        if let original {
            try atomicSettingsWrite(
                original, to: backup.appendingPathComponent("settings.plist"), permissions: permissions)
        } else {
            try write("", to: backup.appendingPathComponent("settings-was-absent"))
        }
        try write(settings.path + "\n", to: backup.appendingPathComponent("settings-path.txt"))
        try interrupt.check()
        try run(["/usr/bin/ditto", artifact.path, staged.path])
        let fileNumber = try bundleFileNumber(staged)
        try files.moveItem(at: installed, to: savedBundle)
        try files.moveItem(at: staged, to: installed)
        installedFileNumber = fileNumber
        try stopCachedSaver()
        try operation()
    }
    let dismissal = Result { if installedFileNumber != nil { try dismiss() } }
    let restoredBundle = Result {
        if files.fileExists(atPath: savedBundle.path) {
            if let installedFileNumber {
                guard try bundleFileNumber(installed) == installedFileNumber else {
                    throw BenchmarkError("The installed saver was replaced during the benchmark.")
                }
                try files.moveItem(at: installed, to: staged)
                guard try bundleFileNumber(staged) == installedFileNumber else {
                    try files.moveItem(at: staged, to: installed)
                    throw BenchmarkError("The installed saver was replaced during cleanup.")
                }
            }
            try files.moveItem(at: savedBundle, to: installed)
            try stopCachedSaver()
        }
    }
    let restoredSettings = Result {
        if installedFileNumber != nil {
            if let original {
                try atomicSettingsWrite(original, to: settings, permissions: permissions)
            } else if files.fileExists(atPath: settings.path) {
                try files.removeItem(at: settings)
            }
        }
    }
    do {
        try restoredBundle.get()
        try restoredSettings.get()
        try files.removeItem(at: backup)
    } catch {
        throw BenchmarkError(
            "Automatic cleanup needs attention: \(error.localizedDescription). Recovery files: \(backup.path)")
    }
    try runResult.get()
    try dismissal.get()
}

private func activeViews(since start: Double, expected: [String: Any], displays: [Display]) throws -> [UInt32: [Double]]
{
    let (_, rows) = try runtimeRows(since: start)
    let recent = Date().timeIntervalSince1970 - 5
    let views = try verifyFrames(
        rows.filter { $0["end"] >= recent }, expected: expected, count: displays.count, benchmark: true)
    guard rows.allSatisfy({ views[$0.identity] != nil && $0.matches(expected, benchmark: true) }) else {
        throw BenchmarkError("Detected extra, preview, or differently configured saver views before measurement.")
    }
    let mapped = try assignDisplays(views, to: displays)
    return Dictionary(uniqueKeysWithValues: mapped.map { key, display in (display.id, views[key]!.displayShape) })
}

private func activate(start: Double, expected: [String: Any], displays: [Display]) throws {
    try run(["/usr/bin/open", "-a", "/System/Library/CoreServices/ScreenSaverEngine.app"])
    let cellScale = CellScale(saved: expected["cellScale"], legacyDenser: expected["denser"])
    let hint =
        cellScale.legacyDenser == nil ? " The selected saver must support --cell-scale \(cellScale.rawValue)." : ""
    let message =
        "Did not see all full-size rendering views with the requested settings and backend. "
        + "Live energy trials require an instrumented saver that reports effective rasterization." + hint
    try waitUntil(message) {
        (try? activeViews(since: start, expected: expected, displays: displays)) != nil
    }
}

private func checkScreenLock(in output: URL, plan: BenchmarkPlan, verifyOnly: Bool, preflight: Bool = false) throws {
    let status = readScreenLockStatus()
    try write(status + "\n", to: output.appendingPathComponent("screen-lock.txt"))
    if !preflight {
        try verifyScreenLock(status, minimumDelay: verifyOnly ? 21 : Double(plan.warmup + plan.measurement + 20))
    }
}

private func observe(
    until deadline: Double, process: Process? = nil, conditions: BenchmarkConditions,
    active: Bool, states: FileHandle
) throws -> Bool {
    var nominal = true
    while true {
        try interrupt.check()
        let state = Session()
        try conditions.verify(state, active: active)
        try states.write(contentsOf: json(state.values, pretty: false))
        nominal = nominal && state.thermal == "nominal"
        let remaining = deadline - ProcessInfo.processInfo.systemUptime
        if let process {
            if !process.isRunning {
                guard process.terminationStatus == 0 else {
                    throw BenchmarkError("powermetrics exited with status \(process.terminationStatus).")
                }
                return nominal
            }
            guard remaining > 0 else { throw BenchmarkError("Timed out waiting for powermetrics.") }
        } else if remaining <= 0 {
            return nominal
        }
        Thread.sleep(forTimeInterval: min(process == nil ? 2 : 1, remaining))
    }
}

private func collectPower(
    _ directory: URL, name: String, samples: Int, samplers: String,
    deadline: Double, conditions: BenchmarkConditions, active: Bool,
    states: FileHandle
) throws -> (start: Double, end: Double, nominal: Bool) {
    let output = try outputHandle(directory.appendingPathComponent(name + ".txt"))
    defer { try? output.close() }
    let errors = try outputHandle(directory.appendingPathComponent(name + ".stderr"))
    defer { try? errors.close() }
    let start = Date().timeIntervalSince1970
    let process = try launch(
        [sudo, "-n", power, "-a", "0", "-i", "1000", "-n", String(samples), "-s", samplers],
        output: output, errors: errors)
    defer {
        if process.isRunning { process.terminate() }
        process.waitUntilExit()
    }
    let nominal = try observe(until: deadline, process: process, conditions: conditions, active: active, states: states)
    return (start, Date().timeIntervalSince1970, nominal)
}

private func cooldown(
    _ directory: URL, plan: BenchmarkPlan, conditions: BenchmarkConditions,
    samplers: String, reference: inout [String: Double]?
) throws -> PowerSummary {
    try dismiss()
    try stopCachedSaver()
    let stopped = Date().timeIntervalSince1970
    let uptime = ProcessInfo.processInfo.systemUptime
    let deadline = uptime + Double(plan.timeout)
    let states = try outputHandle(directory.appendingPathComponent("cooldown-session.ndjson"))
    defer { try? states.close() }
    let status = directory.appendingPathComponent("cooldown.json")
    var blocks: [[String: Any]] = []
    var consecutive: [(summary: PowerSummary, raw: String)] = []
    var block = 0
    var hasTemperature = reference != nil
    func sensors(_ summary: PowerSummary) -> [String: Double] {
        summary.averages.filter { name, _ in
            let label = name.lowercased()
            return summary.coverage[name] == summary.seconds && (label.contains("temperature") || label.contains("fan"))
        }
    }
    do {
        while ProcessInfo.processInfo.systemUptime < deadline {
            block += 1
            let name = "cooldown-\(block)"
            let window = try collectPower(
                directory, name: name, samples: 4, samplers: samplers,
                deadline: deadline, conditions: conditions, active: false, states: states)
            let (raw, _) = try runtimeRows(since: stopped, parse: false)
            try write(raw, to: directory.appendingPathComponent("cooldown-frames.ndjson"))
            guard try !saverHostRunning(), try !parseFrames(raw).contains(where: { $0["end"] >= stopped }) else {
                throw BenchmarkError("Detected a stale saver host or preview during cooldown.")
            }
            let reading = try String(contentsOf: directory.appendingPathComponent(name + ".txt"), encoding: .utf8)
            let summary = try summarizePower(reading, minimum: 3.8)
            let nominal = window.nominal && summary.thermal.keys.allSatisfy { $0.lowercased() == "nominal" }
            blocks.append([
                "raw": name + ".txt", "start": window.start, "end": window.end,
                "nominal": nominal, "power": summary.values,
            ])
            if nominal {
                consecutive.append((summary, reading))
                if consecutive.count > 2 { consecutive.removeFirst() }
            } else {
                consecutive.removeAll()
            }
            let elapsed = ProcessInfo.processInfo.systemUptime - uptime
            let current = sensors(summary)
            let previous = consecutive.first.map { sensors($0.summary) } ?? [:]
            let currentHasTemperature = current.keys.contains { $0.lowercased().contains("temperature") }
            hasTemperature = hasTemperature || currentHasTemperature
            let stable =
                currentHasTemperature && current.keys == previous.keys
                && current.allSatisfy { name, value in
                    let fan = name.lowercased().contains("fan")
                    guard let prior = previous[name] else { return false }
                    return abs(prior - value) <= (fan ? 150 : 1)
                        && (reference?[name].map { value <= $0 + (fan ? 200 : 2) } ?? true)
                } && (reference?.keys.allSatisfy { current[$0] != nil } ?? true)
            if elapsed >= Double(plan.timeout) { break }
            if elapsed >= Double(plan.cooldown), consecutive.count == 2, hasTemperature ? stable : true {
                if hasTemperature && reference == nil { reference = current }
                try saveJSON(
                    [
                        "status": hasTemperature ? "sensor_stable" : "fixed_cooldown",
                        "seconds": elapsed, "blocks": blocks, "idle_baseline_blocks": [block - 1, block],
                    ],
                    to: status)
                return try summarizePower(consecutive.map(\.raw).joined(separator: "\n"), minimum: 7.6)
            }
        }
        throw BenchmarkError("Thermal stabilization timed out.")
    } catch {
        try saveJSON(
            [
                "status": ProcessInfo.processInfo.systemUptime >= deadline ? "timed_out" : "failed",
                "problem": error.localizedDescription, "blocks": blocks,
            ], to: status)
        throw BenchmarkError("Cooldown did not stabilize: \(error.localizedDescription)")
    }
}

private func collect(
    _ directory: URL, expected: [String: Any]?, conditions: BenchmarkConditions,
    samplers: String, plan: BenchmarkPlan, grid: inout [UInt32: [Double]]?
) throws -> [[String: Any]] {
    let active = expected != nil
    let displays = conditions.initial.displays
    let began = Date().timeIntervalSince1970
    let measurement = Result {
        if let expected { try activate(start: began, expected: expected, displays: displays) }
        let states = try outputHandle(directory.appendingPathComponent("session.ndjson"))
        defer { try? states.close() }
        _ = try observe(
            until: ProcessInfo.processInfo.systemUptime + Double(plan.warmup),
            conditions: conditions, active: active, states: states)
        if let expected {
            let shapes = try activeViews(since: began, expected: expected, displays: displays)
            guard grid == nil || grid == shapes else {
                throw BenchmarkError("The grid or display mapping differs from the first run of this scenario.")
            }
            grid = shapes
        }
        let window = try collectPower(
            directory, name: "powermetrics", samples: plan.measurement,
            samplers: samplers,
            deadline: ProcessInfo.processInfo.systemUptime + Double(plan.measurement + 25),
            conditions: conditions, active: active, states: states)
        try saveJSON(
            ["activation": began, "start": window.start, "end": window.end],
            to: directory.appendingPathComponent("window.json"))
        try conditions.verify(snapshot(directory, "end"), active: active, checkSettings: true)
        if !active, try saverHostRunning() { throw BenchmarkError("A cached saver host appeared during the idle run.") }
        return (window.start, window.end)
    }
    let telemetry = Result {
        let (raw, _) = try runtimeRows(since: began, parse: false)
        try write(raw, to: directory.appendingPathComponent("frames.ndjson"))
        return try parseFrames(raw).filter { $0["end"] >= began }
    }
    if case let .failure(error) = telemetry {
        try? write(error.localizedDescription + "\n", to: directory.appendingPathComponent("frames.stderr"))
    }
    let (start, end) = try measurement.get()
    let views = try summarizeFrames(
        telemetry.get(), expected: expected, displays: displays, start: start, end: end,
        minimum: plan.minimumFrames)
    if let grid,
        !views.allSatisfy({ view in
            guard let display = view["display_id"] as? UInt32, let shape = grid[display] else { return false }
            return view["grid"] as? String == "\(Int(shape[3]))×\(Int(shape[4]))"
        })
    {
        throw BenchmarkError("The grid changed after activation.")
    }
    return views
}

private func makeOutputDirectory(_ requested: String?) throws -> URL {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone(secondsFromGMT: 0)
    formatter.dateFormat = "yyyy-MM-dd'T'HHmmss'Z'"
    let output =
        requested.map { URL(fileURLWithPath: $0).standardizedFileURL }
        ?? root.appendingPathComponent("docs/benchmarks/\(formatter.string(from: Date()))")
    try files.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
    guard mkdir(output.path, 0o755) == 0 else {
        throw BenchmarkError(
            "Could not create a new results directory at \(output.path): \(String(cString: strerror(errno)))")
    }
    return output
}

func sourceSnapshot() throws -> (revision: String, diff: String, status: String) {
    let git = "/usr/bin/git"
    let inputs = ["Sources", "Resources", "Makefile", "Tools/benchmark", "Tools/cli"]
    let diffOptions = [
        "diff", "--binary", "--no-color", "--no-ext-diff", "--no-textconv",
        "--src-prefix=a/", "--dst-prefix=b/",
    ]
    let revision = try capture([git, "rev-parse", "HEAD"], directory: root).trimmingCharacters(
        in: .whitespacesAndNewlines)
    var diff = try capture([git] + diffOptions + [revision, "--"] + inputs, directory: root)
    let untracked = try capture(
        [git, "ls-files", "--others", "--exclude-standard", "-z", "--"] + inputs, directory: root)
    for path in untracked.split(separator: "\0").sorted() {
        let (addition, status) = try commandOutput(
            [git] + diffOptions + ["--no-index", "--", "/dev/null", String(path)], directory: root)
        guard status == 1, !addition.isEmpty else {
            throw BenchmarkError("Could not capture untracked benchmark source: \(path)")
        }
        diff += addition
    }
    return (revision, diff, try capture([git, "status", "--porcelain", "--untracked-files=normal"], directory: root))
}

private func recordHost(
    _ output: URL, source: (revision: String, diff: String, status: String), notes: String,
    preflight: Bool, verifyOnly: Bool, plan: BenchmarkPlan
) throws {
    try write(source.diff, to: output.appendingPathComponent("source.diff"))
    try write(source.status, to: output.appendingPathComponent("git-status.txt"))
    try saveJSON(
        [
            "revision": source.revision, "dirty": !source.status.isEmpty, "notes": notes,
            "mode": plan.mode.rawValue, "order": plan.order.rawValue, "repetitions": plan.repetitions,
            "warmup_seconds": plan.warmup, "minimum_seconds": plan.minimumFrames,
            "minimum_power_seconds": plan.minimumPower, "planned_samples": plan.measurement,
            "cooldown_seconds": plan.cooldown, "cooldown_timeout_seconds": plan.timeout,
            "started_utc": ISO8601DateFormatter().string(from: Date()),
            "preflight": preflight, "verify_only": verifyOnly, "backend": plan.targets[0].setting,
            "trials": plan.trials.map { trial in
                [
                    "directory": trial.directory, "scenario": trial.scenario, "target": trial.target.label,
                    "backend": trial.target.setting, "artifact": trial.target.bundle.path,
                    "repetition": trial.repetition,
                ]
            },
        ], to: output.appendingPathComponent("run.json"))
    let system = try capture(["/usr/bin/sw_vers"])
    let hardware = try capture(["/usr/sbin/sysctl", "hw.model", "hw.ncpu", "hw.memsize", "machdep.cpu.brand_string"])
    try write(system + hardware, to: output.appendingPathComponent("host.txt"))
    try write(
        capture(["/usr/sbin/system_profiler", "SPDisplaysDataType"]), to: output.appendingPathComponent("displays.txt"))
}

func hash(_ executable: URL) throws -> String {
    try SHA256.hash(data: Data(contentsOf: executable)).map { String(format: "%02x", $0) }.joined()
}

private func recordArtifact(_ target: BenchmarkTarget, in output: URL) throws -> String {
    let artifact = target.bundle
    guard let bundle = Bundle(url: artifact), bundle.bundleIdentifier == "io.github.alexesprit.asciine" else {
        throw BenchmarkError("Expected an Asciine saver bundle at \(artifact.path).")
    }
    let digest = try hash(artifact.appendingPathComponent(saverExecutable))
    let manifest = URL(fileURLWithPath: artifact.path + ".build.txt")
    let provenance: String?
    if files.fileExists(atPath: manifest.path) {
        let data = try String(contentsOf: manifest, encoding: .utf8)
        guard data.split(whereSeparator: \.isWhitespace).first == Substring(digest) else {
            throw BenchmarkError("Artifact build metadata checksum does not match \(artifact.path).")
        }
        provenance = data
    } else {
        provenance = nil
    }
    try saveJSON(
        [
            "artifact": artifact.path, "binary_sha256": digest, "requested_backend": target.setting,
            "build_provenance": provenance as Any? ?? NSNull(),
            "bundle_version": bundle.object(forInfoDictionaryKey: "CFBundleVersion") ?? NSNull(),
        ],
        to: output.appendingPathComponent("target-\(target.label).json"))
    return digest
}

private func probePower(in output: URL, preflight: Bool) throws -> String {
    let (help, _) = try commandOutput([power, "-h"], mergeErrors: true)
    let supported = Set(matches(#"^    (\w+)\s{2,}.*$"#, in: help, options: .anchorsMatchLines).map { $0[1] })
    guard supported.contains("cpu_power") && supported.contains("gpu_power") else {
        throw BenchmarkError("This Mac does not advertise the required CPU and GPU power samplers.")
    }
    let samplers = ["cpu_power", "gpu_power", "ane_power", "thermal", "smc"]
        .filter { supported.contains($0) }.joined(separator: ",")
    try write(samplers + "\n" + help, to: output.appendingPathComponent("samplers.txt"))
    if !preflight { try run([sudo, "-v"]) }
    let probe = try outputHandle(output.appendingPathComponent("powermetrics-probe.txt"))
    defer { try? probe.close() }
    do {
        try run([sudo, "-n", power, "-i", "1000", "-n", "1", "-s", samplers], output: probe, errors: probe)
    } catch {
        throw BenchmarkError(
            "The elevated powermetrics probe failed. See powermetrics-probe.txt. \(error.localizedDescription)")
    }
    return samplers
}

func benchmark(_ arguments: [String: String]) throws {
    let plan = try BenchmarkPlan(arguments)
    let preflight = arguments["--preflight"] != nil
    let verifyOnly = arguments["--verify-only"] != nil
    guard !preflight || !verifyOnly else {
        throw BenchmarkError("Choose either --preflight or --verify-only.")
    }
    let lock = preflight ? nil : try acquireBenchmarkLock()
    defer { try? lock?.close() }
    let source = try sourceSnapshot()
    let output = try makeOutputDirectory(arguments["--output"])
    var results: [String: ScenarioResult] = [:]
    func saveReport(problem: String? = nil) throws {
        if plan.mode == .suite && plan.repetitions == 1 {
            try report(output, results, problem: problem)
            try comparisonReport(output, plan: plan, results: results, problem: problem, filename: "comparison.md")
        } else {
            try comparisonReport(output, plan: plan, results: results, problem: problem)
        }
    }
    do {
        let (_, toolStatus) = try commandOutput(
            ["/usr/bin/make", "-q", "build/energy/asciine-benchmark"], directory: root)
        guard toolStatus == 0 else {
            throw BenchmarkError("Rebuild the Swift tool with make benchmark-tool before running.")
        }
        if !preflight && plan.targets.contains(where: { $0.artifact == nil }) {
            try run(["/usr/bin/make", "benchmark-saver"])
            let afterBuild = try sourceSnapshot()
            guard source.revision == afterBuild.revision, source.diff == afterBuild.diff else {
                throw BenchmarkError("Benchmark sources changed during the build. Retry the run.")
            }
        }
        try write(
            hash(build.appendingPathComponent("asciine-benchmark")) + "\n",
            to: output.appendingPathComponent("asciine-benchmark-sha256.txt"))
        var hashes: [String: String] = [:]
        for target in plan.targets where !preflight || target.artifact != nil {
            hashes[target.label] = try recordArtifact(target, in: output)
        }
        if let digest = hashes[plan.targets[0].label], plan.targets.count == 1 {
            try write(digest + "\n", to: output.appendingPathComponent("bundle-sha256.txt"))
        }
        try recordHost(
            output, source: source, notes: arguments["--notes"] ?? "",
            preflight: preflight, verifyOnly: verifyOnly, plan: plan)
        try checkScreenLock(in: output, plan: plan, verifyOnly: verifyOnly, preflight: preflight)
        if !preflight { try quitSettings() }
        let initial = try snapshot(output, "initial")
        let displays = initial.displays
        guard displays.count == 3, displays.allSatisfy({ $0.online && !$0.asleep && !$0.mirrored }) else {
            throw BenchmarkError("Expected three awake, online, non-mirrored displays.")
        }
        let reefs = try benchmarkReefs(for: displays)
        try saveJSON(reefs.map(\.values), to: output.appendingPathComponent("asciine-displays.json"))
        let conditions = try BenchmarkConditions(
            initial: initial, powerSettings: capture(["/usr/bin/pmset", "-g", "custom"]),
            brightness: displayBrightness())
        try write(conditions.powerSettings, to: output.appendingPathComponent("power-settings.txt"))
        try saveJSON(conditions.brightness, to: output.appendingPathComponent("brightness.json"))
        if !preflight { try conditions.verify(initial, active: false) }
        guard initial.canDismiss else {
            throw BenchmarkError("This terminal lacks permission to post the native saver dismissal event.")
        }
        let settings = try settingsPath()
        _ = try readSettings(settings)
        _ = try runtimeRows(since: Date().timeIntervalSince1970 - 2)
        let samplers = verifyOnly ? "" : try probePower(in: output, preflight: preflight)
        if preflight {
            try saveReport(problem: "Preflight only. No benchmark scenarios were run.")
            print(output.appendingPathComponent("report.md").path)
            return
        }
        let awake = try launch(["/usr/bin/caffeinate", "-di"])
        defer {
            if awake.isRunning { awake.terminate() }
            awake.waitUntilExit()
        }
        var reference: [String: Double]?
        var grids: [String: [UInt32: [Double]]] = [:]
        for trial in plan.trials where !verifyOnly || trial.cellScale != nil {
            try interrupt.check()
            let name = trial.directory
            let target = trial.target
            print(
                verifyOnly
                    ? "Verifying \(name)" : "\(name) · \(plan.warmup)s warm-up, \(plan.measurement) power samples")
            fflush(stdout)
            let directory = output.appendingPathComponent(name)
            try files.createDirectory(at: directory, withIntermediateDirectories: false)
            try withTemporaryInstall(settings, artifact: target.bundle) {
                let binary = installedSaver.appendingPathComponent(saverExecutable)
                guard let digest = hashes[target.label], try hash(binary) == digest else {
                    throw BenchmarkError("Installed benchmark executable differs from the selected artifact.")
                }
                try write(digest + "\n", to: directory.appendingPathComponent("installed-binary-sha256.txt"))
                let idle =
                    verifyOnly
                    ? nil
                    : try cooldown(
                        directory, plan: plan, conditions: conditions,
                        samplers: samplers, reference: &reference)
                if trial.cellScale != nil { try checkScreenLock(in: directory, plan: plan, verifyOnly: verifyOnly) }
                try conditions.verify(snapshot(directory, "start"), active: false, checkSettings: true)
                let expected = try trial.cellScale.map {
                    try scenarioSettings(settings, cellScale: $0, fps: trial.fps, reefs: reefs, backend: target.setting)
                }
                try saveJSON(expected as Any? ?? NSNull(), to: directory.appendingPathComponent("configuration.json"))
                if verifyOnly, let expected {
                    let began = Date().timeIntervalSince1970
                    let activation = Result {
                        try activate(start: began, expected: expected, displays: displays)
                        try conditions.verify(Session(), active: true)
                    }
                    let (raw, _) = try runtimeRows(since: began, parse: false)
                    try write(raw, to: directory.appendingPathComponent("verification.ndjson"))
                    if plan.mode == .suite && plan.repetitions == 1 {
                        try write(raw, to: output.appendingPathComponent("\(name)-verification.ndjson"))
                    }
                    try activation.get()
                    return
                }
                let views = try collect(
                    directory, expected: expected, conditions: conditions, samplers: samplers,
                    plan: plan, grid: &grids[trial.scenario])
                guard try hash(binary) == digest else {
                    throw BenchmarkError("Installed benchmark executable changed during the run.")
                }
                let reading = try String(
                    contentsOf: directory.appendingPathComponent("powermetrics.txt"), encoding: .utf8)
                let summary = try summarizePower(reading, minimum: plan.minimumPower)
                let result = ScenarioResult(power: summary, views: views, idle: trial.cellScale == nil ? nil : idle)
                var values = result.values
                values["target"] = target.label
                if !views.isEmpty { values["verified_backend"] = target.setting }
                try saveJSON(values, to: directory.appendingPathComponent("summary.json"))
                results[name] = result
            }
            if !verifyOnly { try saveReport(problem: "Benchmark in progress.") }
        }
    } catch {
        try saveReport(problem: error.localizedDescription)
        throw BenchmarkError(
            "\(error.localizedDescription)\nReport: \(output.appendingPathComponent("report.md").path)")
    }
    try saveReport(problem: verifyOnly ? "Configuration verification only. No power scenarios were run." : nil)
    print(output.appendingPathComponent("report.md").path)
}
