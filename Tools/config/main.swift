import Foundation
import Metal

private let usage = """
    Usage:
      asciine config show
      asciine config set [--scene aquarium|spheres|ocean-drive] [--ocean-time local|cycle|HH:MM] [--backend cpu|gpu] [--technique rasterization|path-tracing] [--glyph-style \(GlyphStyle.arguments)] [--cell-scale 1|0.75|0.5|0.25] [--fps FPS|unlimited] [--hud on|off] [--display-mode independent|shared]
        Legacy alias: --density normal|denser.
        FPS is a positive integer.
    """

private func configure(_ arguments: ArraySlice<String>) throws {
    let flags = arguments.dropFirst()
    let path: URL
    var configuration: [String: Any]
    let saved: [String: Any]
    switch arguments.first {
    case "show" where flags.isEmpty:
        path = try settingsPath()
        saved = try readSettings(path)
        configuration = effectiveSettings(saved)
    case "set":
        let parsed = try options(
            flags,
            values: [
                "--scene", "--cell-scale", "--density", "--fps", "--hud", "--backend", "--display-mode", "--ocean-time",
                "--technique", "--glyph-style",
            ]
        )
        var changes: [String: Any] = [:]
        if let scale = try CellScale.commandLine(parsed["--cell-scale"], density: parsed["--density"]) {
            changes["cellScale"] = scale.rawValue
        }
        for (option, value) in parsed {
            switch (option, value) {
            case ("--cell-scale", _), ("--density", _): continue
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
            case ("--glyph-style", _) where GlyphStyle(rawValue: value) != nil: changes["glyphStyle"] = value
            case ("--technique", _) where RenderTechnique(rawValue: value) != nil: changes["technique"] = value
            default: throw CommandError("Invalid value \(value) for \(option).")
            }
        }
        guard !changes.isEmpty else { throw CommandError("Provide at least one setting.") }
        path = try settingsPath()
        let lock = try acquireBenchmarkLock()
        defer { try? lock.close() }
        configuration = try updateSettings(path, changes)
        saved = try readSettings(path)
    default:
        throw CommandError(usage)
    }
    configuration["oceanTime"] =
        (saved["oceanTime"] as? String).flatMap { OceanDriveClock(argument: $0) == nil ? nil : $0 } ?? "local"
    let technique = (saved["technique"] as? String).flatMap(RenderTechnique.init(rawValue:)) ?? .rasterization
    let scene = (configuration["scene"] as? String).flatMap(SceneChoice.init(rawValue:)) ?? .aquarium
    let backend = (configuration["backend"] as? String).flatMap(RenderBackend.init(rawValue:)) ?? .cpu
    let selection = RenderConfiguration(technique: technique, backend: backend).resolve(
        sceneSupportsPathTracing: scene.supportsPathTracing,
        device: technique == .pathTracing ? MTLCreateSystemDefaultDevice() : nil)
    configuration["technique"] = selection.effective.technique.rawValue
    configuration["requestedTechnique"] = technique.rawValue
    configuration["renderFallback"] = selection.fallbackReason?.message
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
