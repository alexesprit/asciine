import AsciineEngine
import Foundation

package func acquireBenchmarkLock() throws -> FileHandle {
    let directory = files.homeDirectoryForCurrentUser.appendingPathComponent(
        "Library/Application Support/\(Settings.module)")
    try files.createDirectory(at: directory, withIntermediateDirectories: true)
    let path = directory.appendingPathComponent(".benchmark.lock")
    let descriptor = open(path.path, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
    guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    // Keep the lock file in place so all processes lock the same inode.
    guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
        let error = errno
        close(descriptor)
        if error == EWOULDBLOCK {
            throw CommandError("Another Asciine benchmark or configuration update is running for this user.")
        }
        throw POSIXError(POSIXErrorCode(rawValue: error) ?? .EIO)
    }
    return FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
}

package func settingsPath(environment: SettingsEnvironment = .production) throws -> URL {
    try environment.resolveURL()
}

package func readSettings(_ path: URL) throws -> [String: Any] {
    try SettingsStore(url: path).readRaw()
}

/// Legacy 9-key dictionary contract used by energy benchmark reports and CLI payloads.
extension SettingsValues {
    package func benchmarkDictionary() -> [String: Any] {
        var result: [String: Any] = [
            "spanning": spanning,
            "hud": hud,
            "showPerformance": showPerformance,
            "glyphStyle": glyphStyle.rawValue,
            "cellScale": cellScale.rawValue,
            "frameLimit": frameLimit.rawValue,
            "scene": scene.rawValue,
            "backend": effectiveBackend.rawValue,
        ]
        result["denser"] = cellScale.legacyDenser
        return result
    }
}

package func effectiveSettings(_ values: [String: Any]) -> [String: Any] {
    SettingsValues(dictionary: values).benchmarkDictionary()
}

package func atomicSettingsWrite(_ data: Data, to path: URL, permissions: NSNumber?) throws {
    try SettingsStore.atomicWrite(data, to: path, permissions: permissions)
}

package func updateSettings(_ path: URL, _ changes: [String: Any], normalizeBackend: Bool = true) throws -> [String:
    Any]
{
    let (_, values) = try SettingsStore(url: path).update(changes, normalizeBackend: normalizeBackend)
    return values.benchmarkDictionary()
}
