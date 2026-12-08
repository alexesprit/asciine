import AsciineCLI
import AsciineEngine
import Foundation

let root = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
let build = root.appendingPathComponent("build/energy")
let power = "/usr/bin/powermetrics"
let sudo = "/usr/bin/sudo"
let scenarios: [(name: String, cellScale: CellScale?, fps: Int)] = [
    ("idle", nil, 0), ("normal-30", .normal, 30), ("normal-60", .normal, 60),
    ("denser-30", .denser, 30), ("denser-60", .denser, 60), ("denser-unlimited", .denser, 0),
]

typealias BenchmarkError = CommandError

final class Interrupt {
    private let lock = NSLock()
    private var pending = false

    func request() {
        lock.lock()
        pending = true
        lock.unlock()
    }

    func check() throws {
        lock.lock()
        defer { lock.unlock() }
        if pending { throw BenchmarkError("Interrupted.") }
    }
}

let interrupt = Interrupt()

func run(_ command: [String], output: Any? = nil, errors: Any? = nil) throws {
    try interrupt.check()
    let process = try launch(command, directory: root, output: output, errors: errors)
    while process.isRunning {
        do {
            try interrupt.check()
        } catch {
            process.terminate()
            process.waitUntilExit()
            throw error
        }
        Thread.sleep(forTimeInterval: 0.1)
    }
    guard process.terminationStatus == 0 else {
        throw BenchmarkError("\(command.joined(separator: " ")) exited with status \(process.terminationStatus).")
    }
}

func waitUntil(_ message: String, interruptible: Bool = true, _ condition: () throws -> Bool) throws {
    let deadline = ProcessInfo.processInfo.systemUptime + 20
    repeat {
        if interruptible { try interrupt.check() }
        if try condition() { return }
        Thread.sleep(forTimeInterval: 0.5)
    } while ProcessInfo.processInfo.systemUptime < deadline
    throw BenchmarkError(message)
}

func write(_ text: String, to path: URL) throws {
    try Data(text.utf8).write(to: path)
}

func saveJSON(_ value: Any, to path: URL) throws {
    try json(value).write(to: path)
}

func outputHandle(_ path: URL) throws -> FileHandle {
    try Data().write(to: path)
    return try FileHandle(forWritingTo: path)
}

let usage = """
    Usage:
      asciine-benchmark run [--mode suite|single|compare] [--output DIRECTORY] [--notes TEXT]
        suite or single: [--backend TARGET]
        compare: --backends TARGET,TARGET[,TARGET...]
        single or compare: [--cell-scale 1|0.75|0.5|0.25] [--fps FPS|unlimited]
        Legacy alias: --density normal|denser.
        [--warmup SECONDS] [--duration SECONDS] [--cooldown SECONDS] [--cooldown-timeout SECONDS]
        [--repetitions COUNT] [--order forward|reverse|alternating|counterbalanced|abba]
        [--preflight | --verify-only]
        TARGET: [LABEL=]cpu|gpu[@SAVER_PATH|@installed]
      asciine-benchmark fps-compare BEFORE_SAVER AFTER_SAVER NEW_OUTPUT_DIRECTORY [--warmup SECONDS] [--duration SECONDS] [--repetitions COUNT]
        Defaults: 5 s warm-up, 12 s measurement, 4 trials per build and backend.
      asciine-benchmark compare CPU_DIRECTORY GPU_DIRECTORY
      asciine-benchmark config verify [--views COUNT]
      Use asciine config to read or change saver settings.
    """

let signalHandlers = [SIGINT, SIGTERM, SIGHUP].map { number in
    signal(number, SIG_IGN)
    let handler = DispatchSource.makeSignalSource(signal: number, queue: .global())
    handler.setEventHandler { interrupt.request() }
    handler.resume()
    return handler
}

private func runBenchmarkCommand() throws {
    let arguments = CommandLine.arguments.dropFirst()
    if arguments.isEmpty || arguments.contains("--help") || arguments.contains("-h") {
        print(usage)
        return
    }
    guard geteuid() != 0 else {
        throw BenchmarkError("Run as your logged-in user. The tool elevates only powermetrics.")
    }
    switch arguments.first {
    case "run":
        try benchmark(
            options(
                arguments.dropFirst(),
                values: [
                    "--output", "--notes", "--mode", "--backend", "--backends", "--cell-scale", "--density",
                    "--fps", "--warmup", "--duration", "--cooldown", "--cooldown-timeout",
                    "--repetitions", "--order",
                ],
                switches: ["--preflight", "--verify-only"]))
    case "compare" where arguments.count == 3:
        try compareRuns(cpu: arguments[arguments.startIndex + 1], gpu: arguments[arguments.startIndex + 2])
    case "fps-compare" where arguments.count >= 4:
        let values = Array(arguments.dropFirst())
        var warmup = 5
        var duration = 12
        var repetitions = 4
        var seen = Set<String>()
        var index = 3
        while index < values.count {
            let option = values[index]
            guard ["--warmup", "--duration", "--repetitions"].contains(option), seen.insert(option).inserted,
                index + 1 < values.count, let value = Int(values[index + 1])
            else { throw CommandError("Invalid fps-compare option: \(option)") }
            switch option {
            case "--warmup": warmup = value
            case "--duration": duration = value
            case "--repetitions": repetitions = value
            default: break
            }
            index += 2
        }
        let paths = values.prefix(3).map { URL(fileURLWithPath: $0).standardizedFileURL }
        try compareFPS(
            before: paths[0], after: paths[1], output: paths[2], warmup: warmup, duration: duration,
            repetitions: repetitions)
    case "config" where arguments.dropFirst().first == "verify":
        try verifyConfiguration(arguments.dropFirst(2))
    default:
        throw BenchmarkError(usage)
    }
}

@main
enum BenchmarkCommand {
    static func main() {
        _ = signalHandlers
        do {
            try runBenchmarkCommand()
        } catch {
            FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }
}
