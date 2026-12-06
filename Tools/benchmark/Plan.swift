#if SWIFT_PACKAGE
import AsciineEngine
#endif
import Foundation

struct BenchmarkTarget {
    let label: String
    let setting: String
    let artifact: String?

    init(_ spec: String) throws {
        let parts = spec.split(separator: "@", maxSplits: 1, omittingEmptySubsequences: false)
        let named = parts[0].split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
        let setting = String(named.last ?? "")
        let label = String(named.first ?? "")
        guard RenderBackend.allCases.contains(where: { $0.rawValue == setting }),
            !matches(#"^[A-Za-z0-9_-]+$"#, in: label).isEmpty,
            parts.count == 1 || !parts[1].isEmpty
        else {
            throw BenchmarkError("Expected [LABEL=]cpu|gpu[@SAVER_PATH|@installed]: \(spec)")
        }
        self.setting = setting
        self.label = label
        artifact = parts.count == 2 ? String(parts[1]) : nil
    }

    var bundle: URL {
        if artifact == "installed" { return installedSaver }
        return artifact.map { URL(fileURLWithPath: $0).standardizedFileURL }
            ?? build.appendingPathComponent("Asciine.saver")
    }
}

struct Trial {
    let directory: String
    let scenario: String
    let cellScale: CellScale?
    let fps: Int
    let target: BenchmarkTarget
    let repetition: Int
}

struct BenchmarkPlan {
    enum Mode: String { case suite, single, compare }
    enum Order: String { case forward, reverse, alternating, counterbalanced, abba }

    let mode: Mode
    let order: Order
    let warmup, measurement, cooldown, timeout, repetitions: Int
    let targets: [BenchmarkTarget]
    let trials: [Trial]

    var minimumPower: Double { Double(measurement) - min(5, Double(measurement) * 0.05) }
    var minimumFrames: Double { Double(measurement) - min(5, max(3, Double(measurement) * 0.05)) }

    init(_ arguments: [String: String]) throws {
        func integer(_ option: String, default fallback: Int, range: ClosedRange<Int>) throws -> Int {
            guard let value = Int(arguments[option] ?? String(fallback)), range.contains(value) else {
                throw BenchmarkError(
                    "\(option) must be an integer between \(range.lowerBound) and \(range.upperBound).")
            }
            return value
        }

        guard let mode = Mode(rawValue: arguments["--mode"] ?? "suite"),
            let order = Order(rawValue: arguments["--order"] ?? (mode == .compare ? "counterbalanced" : "forward"))
        else {
            throw BenchmarkError("Invalid --mode or --order. See --help.")
        }
        self.mode = mode
        self.order = order
        warmup = try integer("--warmup", default: 60, range: 0...3600)
        measurement = try integer("--duration", default: 125, range: 5...3600)
        cooldown = try integer("--cooldown", default: 30, range: 0...3600)
        timeout = try integer("--cooldown-timeout", default: cooldown + 150, range: max(cooldown, 10)...7200)
        let repetitions = try integer("--repetitions", default: mode == .compare ? 2 : 1, range: 1...1000)
        self.repetitions = repetitions

        let targets: [BenchmarkTarget]
        if mode == .compare {
            guard arguments["--backend"] == nil, let list = arguments["--backends"] else {
                throw BenchmarkError("Compare requires --backends with at least two comma-separated targets.")
            }
            targets = try list.components(separatedBy: ",").map(BenchmarkTarget.init)
            guard targets.count >= 2, Set(targets.map(\.label)).count == targets.count else {
                throw BenchmarkError("Compare requires at least two targets with unique labels.")
            }
        } else {
            guard arguments["--backends"] == nil else { throw BenchmarkError("Use --backend for suite or single.") }
            targets = [try BenchmarkTarget(arguments["--backend"] ?? "cpu")]
        }
        self.targets = targets

        let selected: [(name: String, cellScale: CellScale?, fps: Int)]
        if mode == .suite {
            guard arguments["--cell-scale"] == nil, arguments["--density"] == nil, arguments["--fps"] == nil else {
                throw BenchmarkError("Use single or compare mode to select cell scale and FPS.")
            }
            selected = scenarios
        } else {
            let scale = try CellScale.commandLine(arguments["--cell-scale"], density: arguments["--density"]) ?? .normal
            guard let limit = FrameLimit(argument: arguments["--fps"] ?? "30") else {
                throw BenchmarkError("Expected a positive integer or unlimited for --fps.")
            }
            let name: String
            switch scale {
            case .normal: name = "normal"
            case .denser: name = "denser"
            case .threeQuarters, .quarter: name = "scale-\(scale.rawValue)"
            }
            selected = [("\(name)-\(limit.title.lowercased())", scale, limit.rawValue)]
        }
        guard order != .abba || (mode == .compare && targets.count == 2 && repetitions.isMultiple(of: 2)) else {
            throw BenchmarkError("ABBA requires two comparison targets and an even number of repetitions per target.")
        }

        func ordered<T>(_ items: [T], round: Int) -> [T] {
            switch order {
            case .forward, .alternating: return items
            case .reverse: return Array(items.reversed())
            case .abba: return round.isMultiple(of: 2) ? items : Array(items.reversed())
            case .counterbalanced:
                // For two targets, alternate AB and BA. For larger sets, rotate ordinal positions.
                let offset = round % items.count
                return Array(items[offset...] + items[..<offset])
            }
        }

        var trials: [Trial] = []
        func append(_ row: (name: String, cellScale: CellScale?, fps: Int), target: BenchmarkTarget, round: Int) {
            let directory =
                mode == .suite && repetitions == 1
                ? row.name
                : String(format: "%04d", trials.count + 1) + "-\(row.name)-\(target.label)"
            trials.append(
                Trial(
                    directory: directory, scenario: row.name, cellScale: row.cellScale, fps: row.fps,
                    target: target, repetition: round + 1))
        }
        if mode == .compare && (order == .forward || order == .reverse) {
            for target in ordered(targets, round: 0) {
                for round in 0..<repetitions { append(selected[0], target: target, round: round) }
            }
        } else {
            for round in 0..<repetitions {
                let rows =
                    mode == .suite ? [selected[0]] + ordered(Array(selected.dropFirst()), round: round) : selected
                for row in rows {
                    for target in ordered(targets, round: round) { append(row, target: target, round: round) }
                }
            }
        }
        self.trials = trials
    }
}
