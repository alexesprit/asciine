import Foundation

private let usage = """
    Usage:
      asciine config show
      asciine config set [--scene aquarium|spheres|ocean-drive] [--ocean-time local|cycle|HH:MM] [--backend cpu|gpu] [--density normal|denser] [--fps FPS|unlimited] [--hud on|off] [--display-mode independent|shared]
        FPS is a positive integer.
    """

private func configure(_ arguments: ArraySlice<String>) throws {
    let flags = arguments.dropFirst()
    let path: URL
    var configuration: [String: Any]
    var oceanTime: String?
    switch arguments.first {
    case "show" where flags.isEmpty:
        path = try settingsPath()
        let saved = try readSettings(path)
        configuration = effectiveSettings(saved)
        oceanTime = saved["oceanTime"] as? String
    case "set":
        let parsed = try options(
            flags, values: ["--scene", "--density", "--fps", "--hud", "--backend", "--display-mode", "--ocean-time"])
        var changes: [String: Any] = [:]
        for (option, value) in parsed {
            switch (option, value) {
            case ("--density", "normal"), ("--density", "denser"): changes["denser"] = value == "denser"
            case ("--display-mode", "shared"), ("--display-mode", "independent"):
                changes["spanning"] = value == "shared"
            case ("--ocean-time", _) where OceanDriveClock(argument: value) != nil: changes["oceanTime"] = value
            case ("--fps", _):
                guard let limit = FrameLimit(argument: value) else {
                    throw CommandError("Expected a positive integer or unlimited for --fps.")
                }
                changes["frameLimit"] = limit.rawValue
            case ("--hud", "on"), ("--hud", "off"): changes["hud"] = value == "on"
            case ("--scene", _) where SceneChoice(rawValue: value) != nil: changes["scene"] = value
            case ("--backend", _) where RenderBackend(rawValue: value) != nil: changes["backend"] = value
            default: throw CommandError("Invalid value \(value) for \(option).")
            }
        }
        guard !changes.isEmpty else { throw CommandError("Provide at least one setting.") }
        path = try settingsPath()
        let lock = try acquireBenchmarkLock()
        defer { try? lock.close() }
        configuration = try updateSettings(path, changes)
        oceanTime = try readSettings(path)["oceanTime"] as? String
    default:
        throw CommandError(usage)
    }
    configuration["oceanTime"] = oceanTime.flatMap { OceanDriveClock(argument: $0) == nil ? nil : $0 } ?? "local"
    configuration["path"] = path.path
    FileHandle.standardOutput.write(try json(configuration))
}

do {
    let arguments = CommandLine.arguments.dropFirst()
    if arguments.isEmpty || arguments.contains("--help") || arguments.contains("-h") {
        print(usage)
    } else {
        guard geteuid() != 0 else { throw CommandError("Run as your logged-in user.") }
        try configure(arguments)
    }
} catch {
    FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
    exit(1)
}
