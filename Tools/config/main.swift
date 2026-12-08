import AsciineCLI
import AsciineEngine
import Foundation
import Metal

private let usage = """
    Usage:
      asciine config show [--env production|development | --settings PATH]
      asciine config set [--env production|development | --settings PATH] [--scene aquarium|spheres|ocean-drive] [--time-of-day local|cycle|HH:MM] [--ocean-rain off|on|dynamic] [--backend cpu|gpu] [--technique rasterization|path-tracing] [--glyph-style \(GlyphStyle.arguments)] [--cell-scale 1|0.75|0.5|0.25] [--fps FPS|unlimited] [--hud on|off] [--display-mode independent|shared]
        Legacy alias: --density normal|denser.
        FPS is a positive integer.
      asciine-config wallpaper status [STORE_PLIST]
      asciine-config wallpaper use SAVER_PATH [STORE_PLIST]
    """

private func resolveEnvironment(from parsed: [String: String]) throws -> SettingsEnvironment {
    let envFlag = parsed["--env"]
    let settingsFlag = parsed["--settings"]
    guard envFlag == nil || settingsFlag == nil else {
        throw CommandError("Use either --env or --settings, not both.")
    }
    if let settingsFlag {
        guard let environment = SettingsEnvironment(mode: "custom", path: settingsFlag) else {
            throw CommandError("Expected a non-empty file path for --settings.")
        }
        return environment
    }
    let mode = envFlag ?? "production"
    guard let environment = SettingsEnvironment(mode: mode, path: nil) else {
        throw CommandError("Expected --env production|development.")
    }
    return environment
}

private func runWallpaper(_ arguments: ArraySlice<String>) throws {
    let args = Array(arguments)
    switch args.first {
    case "status" where args.count == 1 || args.count == 2:
        let store = args.count == 2 ? URL(fileURLWithPath: args[1]) : WallpaperStore.defaultStoreURL
        for line in try WallpaperStore.status(storeURL: store) {
            print(line)
        }
    case "use" where args.count == 2 || args.count == 3:
        let store = args.count == 3 ? URL(fileURLWithPath: args[2]) : WallpaperStore.defaultStoreURL
        try WallpaperStore.use(saverPath: args[1], storeURL: store)
    default:
        throw CommandError(usage)
    }
}

private func configDictionary(
    _ values: SettingsValues,
    path: URL,
    environment: SettingsEnvironment,
    device: MTLDevice?
) -> [String: Any] {
    var result = values.benchmarkDictionary()
    result["timeOfDay"] = values.timeOfDay.argument
    result["oceanRain"] = values.oceanRain.rawValue
    let selection = values.resolveRenderSelection(device: values.technique == .pathTracing ? device : nil)
    result["technique"] = selection.effective.technique.rawValue
    result["requestedTechnique"] = values.technique.rawValue
    result["renderFallback"] = selection.fallbackReason?.message
    result["environment"] = environment.name
    result["path"] = path.path
    return result
}

private func configure(_ arguments: ArraySlice<String>) throws {
    if arguments.first == "wallpaper" {
        try runWallpaper(arguments.dropFirst())
        return
    }
    let flags = arguments.dropFirst()
    let environment: SettingsEnvironment
    let path: URL
    let values: SettingsValues
    switch arguments.first {
    case "show":
        let parsed = try options(flags, values: ["--env", "--settings"])
        environment = try resolveEnvironment(from: parsed)
        path = try settingsPath(environment: environment)
        values = try SettingsStore(url: path).read()
    case "set":
        let parsed = try options(
            flags,
            values: [
                "--env", "--settings",
                "--scene", "--cell-scale", "--density", "--fps", "--hud", "--backend", "--display-mode",
                "--time-of-day", "--ocean-rain", "--technique", "--glyph-style",
            ]
        )
        environment = try resolveEnvironment(from: parsed)
        var changes: [String: Any] = [:]
        if let scale = try CellScale.commandLine(parsed["--cell-scale"], density: parsed["--density"]) {
            changes["cellScale"] = scale.rawValue
        }
        for (option, value) in parsed {
            switch (option, value) {
            case ("--env", _), ("--settings", _), ("--cell-scale", _), ("--density", _):
                continue
            case ("--display-mode", "shared"), ("--display-mode", "independent"):
                changes["spanning"] = value == "shared"
            case ("--time-of-day", _):
                guard let clock = SceneClock(argument: value) else {
                    throw CommandError("Expected --time-of-day local|cycle|HH:MM.")
                }
                changes["timeOfDay"] = clock.argument
            case ("--ocean-rain", _) where RainMode(rawValue: value) != nil:
                changes["oceanRain"] = value
            case ("--fps", _):
                guard let limit = FrameLimit(argument: value) else {
                    throw CommandError("Expected a positive integer or unlimited for --fps.")
                }
                changes["frameLimit"] = limit.rawValue
            case ("--hud", "on"), ("--hud", "off"):
                changes["hud"] = value == "on"
            case ("--scene", _) where SceneChoice(rawValue: value) != nil:
                changes["scene"] = value
            case ("--backend", _) where RenderBackend(rawValue: value) != nil:
                changes["backend"] = value
            case ("--glyph-style", _) where GlyphStyle(rawValue: value) != nil:
                changes["glyphStyle"] = value
            case ("--technique", _) where RenderTechnique(rawValue: value) != nil:
                changes["technique"] = value
            default:
                throw CommandError("Invalid value \(value) for \(option).")
            }
        }
        guard !changes.isEmpty else { throw CommandError("Provide at least one setting.") }
        path = try settingsPath(environment: environment)
        let lock = environment == .production ? try acquireBenchmarkLock() : nil
        defer { try? lock?.close() }
        (_, values) = try SettingsStore(url: path).update(changes)
    default:
        throw CommandError(usage)
    }
    let configuration = configDictionary(
        values,
        path: path,
        environment: environment,
        device: values.technique == .pathTracing ? MTLCreateSystemDefaultDevice() : nil)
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
