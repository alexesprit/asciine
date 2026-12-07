#if SWIFT_PACKAGE
import AsciineEngine
#endif
import Foundation

private let module = "io.github.alexesprit.asciine"

func acquireBenchmarkLock() throws -> FileHandle {
    let directory = files.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/\(module)")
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

func settingsPath() throws -> URL {
    var library = files.homeDirectoryForCurrentUser.appendingPathComponent("Library")
    if ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 14 {
        library = library.appendingPathComponent(
            "Containers/com.apple.ScreenSaver.Engine.legacyScreenSaver/Data/Library")
        guard files.fileExists(atPath: library.path) else {
            throw CommandError(
                "Legacy saver container is unavailable. Install and select Asciine first: \(library.path)")
        }
    }
    return library.appendingPathComponent("Application Support/\(module)/settings.plist")
}

private func readPlist(_ path: URL) throws -> [String: Any] {
    let plist = try PropertyListSerialization.propertyList(from: Data(contentsOf: path), options: [], format: nil)
    guard let values = plist as? [String: Any] else {
        throw CommandError("Expected a property list dictionary: \(path.path)")
    }
    return values
}

func readSettings(_ path: URL) throws -> [String: Any] {
    try files.fileExists(atPath: path.path) ? readPlist(path) : [:]
}

func effectiveSettings(_ values: [String: Any]) -> [String: Any] {
    let frameLimit = (values["frameLimit"] as? Int).flatMap(FrameLimit.init(rawValue:)) ?? .fps30
    let cellScale = CellScale(saved: values["cellScale"], legacyDenser: values["denser"])
    var settings: [String: Any] = [
        "spanning": values["spanning"] as? Bool ?? false,
        "hud": values["hud"] as? Bool ?? true, "showPerformance": values["showPerformance"] as? Bool ?? false,
        "glyphStyle": GlyphStyle(saved: values["glyphStyle"]).rawValue,
        "cellScale": cellScale.rawValue, "frameLimit": frameLimit.rawValue,
        "scene": (SceneChoice(rawValue: values["scene"] as? String ?? "") ?? .aquarium).rawValue,
        "backend": (RenderBackend(rawValue: values["backend"] as? String ?? "") ?? .cpu).rawValue,
    ]
    settings["denser"] = cellScale.legacyDenser
    return settings
}

func atomicSettingsWrite(_ data: Data, to path: URL, permissions: NSNumber?) throws {
    let directory = path.deletingLastPathComponent()
    try files.createDirectory(at: directory, withIntermediateDirectories: true)
    let pending = directory.appendingPathComponent(".settings-\(UUID().uuidString)")
    defer { try? files.removeItem(at: pending) }
    guard files.createFile(atPath: pending.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
        throw CommandError("Could not write settings beside \(path.path)")
    }
    let handle = try FileHandle(forWritingTo: pending)
    defer { try? handle.close() }
    if let permissions, fchmod(handle.fileDescriptor, mode_t(permissions.uint16Value)) != 0 {
        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
    try handle.synchronize()
    guard rename(pending.path, path.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
}

func updateSettings(_ path: URL, _ changes: [String: Any], normalizeBackend: Bool = true) throws -> [String: Any] {
    var values = try readSettings(path)
    values.merge(changes) { _, requested in requested }
    if let requestedScale = changes["cellScale"] as? Double, let scale = CellScale(rawValue: requestedScale) {
        values["denser"] = scale.legacyDenser
    }
    if normalizeBackend, let raw = values["backend"] as? String, let backend = RenderBackend(rawValue: raw) {
        values["backend"] = backend.rawValue
    }
    let permissions =
        files.fileExists(atPath: path.path)
        ? try files.attributesOfItem(atPath: path.path)[.posixPermissions] as? NSNumber : nil
    let data = try PropertyListSerialization.data(fromPropertyList: values, format: .xml, options: 0)
    try atomicSettingsWrite(data, to: path, permissions: permissions)
    return effectiveSettings(values)
}
