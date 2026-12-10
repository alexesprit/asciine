import AsciineCLI
import AsciineEngine
import Foundation

func scenarioSettings(_ path: URL, cellScale: CellScale, fps: Int, reefs: [BenchmarkReef], backend: String) throws
    -> [String: Any]
{
    let bindings = reefs.map(\.values)
    let technique = RenderTechnique.rasterization.rawValue
    var settings = try updateSettings(
        path,
        [
            // Older comparison artifacts still read the audio and swim height settings.
            "cellScale": cellScale.rawValue, "frameLimit": fps, "music": false, "hud": true,
            "showPerformance": false, "lowest": 0.0, "benchmarkReefs": bindings,
            "scene": SceneChoice.aquarium.rawValue, "backend": backend, "technique": technique,
        ], normalizeBackend: false)
    settings["backend"] = backend
    settings["technique"] = technique
    settings["music"] = false
    settings["lowest"] = 0.0
    settings["benchmarkReefs"] = bindings
    return settings
}

func verifyConfiguration(_ arguments: ArraySlice<String>) throws {
    let count = try parseVerifyOptions(arguments)
    let now = Date().timeIntervalSince1970
    let (_, rows) = try runtimeRows(since: now - 8)
    let expected = try effectiveSettings(readSettings(settingsPath()))
    let checked = try verifyFrames(rows.filter { $0["end"] >= now - 5 }, expected: expected, count: count)
    FileHandle.standardOutput.write(try json(["verifiedViews": checked.values.map(\.values)]))
}

private func parseVerifyOptions(_ arguments: ArraySlice<String>) throws -> Int {
    let parsed = try options(arguments, values: ["--views"])
    guard let count = Int(parsed["--views"] ?? "3"), count > 0 else {
        throw BenchmarkError("--views must be a positive integer.")
    }
    return count
}
