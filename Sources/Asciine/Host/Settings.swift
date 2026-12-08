import CoreFoundation
import Foundation
import Metal

package enum SettingsError: LocalizedError, Equatable {
    case legacyContainerUnavailable(String)
    case invalidPropertyList(String)
    case writeFailed(String)

    package var errorDescription: String? {
        switch self {
        case .legacyContainerUnavailable(let path):
            return "Legacy saver container is unavailable. Install and select Asciine first: \(path)"
        case .invalidPropertyList(let path):
            return "Expected a property list dictionary: \(path)"
        case .writeFailed(let path):
            return "Could not write file beside \(path)"
        }
    }
}

package enum SettingsEnvironment: Equatable {
    case production
    case development
    case custom(URL)

    private static let legacyContainerRelative =
        "Library/Containers/com.apple.ScreenSaver.Engine.legacyScreenSaver/Data/Library"

    package var name: String {
        switch self {
        case .production: return "production"
        case .development: return "development"
        case .custom: return "custom"
        }
    }

    package init?(mode: String, path: String? = nil) {
        switch mode {
        case "production":
            guard path == nil else { return nil }
            self = .production
        case "development":
            guard path == nil else { return nil }
            self = .development
        case "custom":
            guard let path, !path.isEmpty else { return nil }
            self = .custom(URL(fileURLWithPath: path).standardizedFileURL)
        default:
            return nil
        }
    }

    package func resolveURL(
        fileManager: FileManager = .default,
        home: URL? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        osMajorVersion: Int = ProcessInfo.processInfo.operatingSystemVersion.majorVersion
    ) throws -> URL {
        switch self {
        case .custom(let url):
            return url.standardizedFileURL
        case .development:
            let support = Self.applicationSupportDirectory(fileManager: fileManager, home: home)
            return support.appendingPathComponent(Settings.module)
                .appendingPathComponent("development")
                .appendingPathComponent("settings.plist")
        case .production:
            let resolvedHome = home ?? fileManager.homeDirectoryForCurrentUser
            let isContained =
                environment["APP_SANDBOX_CONTAINER_ID"] != nil
                || resolvedHome.path.contains("/Library/Containers/")
            if isContained || osMajorVersion < 14 {
                let support = Self.applicationSupportDirectory(fileManager: fileManager, home: home)
                return support.appendingPathComponent(Settings.module).appendingPathComponent("settings.plist")
            }
            let containerLibrary = resolvedHome.appendingPathComponent(Self.legacyContainerRelative)
            guard fileManager.fileExists(atPath: containerLibrary.path) else {
                throw SettingsError.legacyContainerUnavailable(containerLibrary.path)
            }
            return containerLibrary.appendingPathComponent("Application Support/\(Settings.module)/settings.plist")
        }
    }

    private static func applicationSupportDirectory(fileManager: FileManager, home: URL?) -> URL {
        if let home {
            return home.appendingPathComponent("Library/Application Support")
        }
        return fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
    }
}

package struct SettingsValues: Equatable {
    package var spanning = false
    package var hud = true
    package var showPerformance = false
    package var cellScale = CellScale.normal
    package var glyphStyle = GlyphStyle.classic
    package var frameLimit = FrameLimit.fps30
    package var scene = SceneChoice.aquarium
    package var oceanRain = RainMode.off
    package var oceanTime = "local"
    package var backend = RenderBackend.cpu
    package var technique = RenderTechnique.rasterization

    package init() {}

    package init(dictionary: [String: Any]) {
        self.init()
        take { dictionary[$0] }
    }

    package var effectiveBackend: RenderBackend {
        scene.supportedBackends.contains(backend) ? backend : scene.supportedBackends[0]
    }

    package var renderConfiguration: RenderConfiguration {
        RenderConfiguration(technique: technique, backend: effectiveBackend)
    }

    package func resolveRenderSelection(device: MTLDevice?) -> RenderSelection {
        renderConfiguration.resolve(sceneSupportsPathTracing: scene.supportsPathTracing, device: device)
    }

    func sceneOptions(environment: [String: String] = ProcessInfo.processInfo.environment) -> SceneOptions {
        SceneOptions(
            rain: oceanRain,
            clock: OceanDriveClock(argument: oceanTime) ?? .local,
            environment: environment)
    }

    /// Whatever `source` has a valid value for replaces what is here.
    package mutating func take(_ source: (String) -> Any?) {
        if let rawRain = source("oceanRain"),
            (rawRain as? String).flatMap(RainMode.init(rawValue:)) != nil || Self.exactBool(rawRain) != nil
        {
            oceanRain = RainMode(saved: rawRain)
        }
        if let time = source("oceanTime") as? String, OceanDriveClock(argument: time) != nil { oceanTime = time }
        if let v = Self.exactBool(source("spanning")) { spanning = v }
        if let raw = source("scene") as? String, let choice = SceneChoice(rawValue: raw) { scene = choice }
        if let v = Self.exactBool(source("hud")) { hud = v }
        if let v = Self.exactBool(source("showPerformance")) { showPerformance = v }
        if let rawGlyph = source("glyphStyle") as? String, GlyphStyle(rawValue: rawGlyph) != nil {
            glyphStyle = GlyphStyle(saved: rawGlyph)
        }
        if let scale = Self.exactDouble(source("cellScale")), let parsed = CellScale(rawValue: scale) {
            cellScale = parsed
        } else if let denser = Self.exactBool(source("denser")) {
            cellScale = denser ? .denser : .normal
        }
        if let v = Self.exactInt(source("frameLimit")), let limit = FrameLimit(rawValue: v) { frameLimit = limit }
        if let v = source("backend") as? String, let backend = RenderBackend(rawValue: v) { self.backend = backend }
        if let v = source("technique") as? String, let technique = RenderTechnique(rawValue: v) {
            self.technique = technique
        }
    }

    private static func exactBool(_ value: Any?) -> Bool? {
        guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
        return number.boolValue
    }

    private static func exactInt(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        let type = String(cString: number.objCType)
        guard !type.contains("f") && !type.contains("d") else { return nil }
        return number.intValue
    }

    private static func exactDouble(_ value: Any?) -> Double? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        return number.doubleValue
    }
}

package struct SettingsStore {
    package let url: URL

    package init(url: URL) {
        self.url = url.standardizedFileURL
    }

    package func readRaw(fileManager: FileManager = .default) throws -> [String: Any] {
        guard fileManager.fileExists(atPath: url.path) else { return [:] }
        let plist = try PropertyListSerialization.propertyList(from: Data(contentsOf: url), options: [], format: nil)
        guard let values = plist as? [String: Any] else {
            throw SettingsError.invalidPropertyList(url.path)
        }
        return values
    }

    package func read(fileManager: FileManager = .default) throws -> SettingsValues {
        SettingsValues(dictionary: try readRaw(fileManager: fileManager))
    }

    /// Applies a partial key update while preserving untouched values (including unrecognized ones) and permissions.
    /// Throws on malformed or unreadable existing files instead of overwriting them.
    package func update(
        _ changes: [String: Any],
        normalizeBackend: Bool = true,
        fileManager: FileManager = .default
    ) throws -> (raw: [String: Any], values: SettingsValues) {
        var raw = try readRaw(fileManager: fileManager)
        raw.merge(changes) { _, requested in requested }
        if let requestedScale = changes["cellScale"] as? Double, let scale = CellScale(rawValue: requestedScale) {
            raw["denser"] = scale.legacyDenser
        }
        if normalizeBackend, let backendRaw = raw["backend"] as? String,
            let backend = RenderBackend(rawValue: backendRaw)
        {
            raw["backend"] = backend.rawValue
        }
        try writePlist(raw, fileManager: fileManager)
        return (raw, SettingsValues(dictionary: raw))
    }

    private func writePlist(_ values: [String: Any], fileManager: FileManager) throws {
        let permissions =
            fileManager.fileExists(atPath: url.path)
            ? try fileManager.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber : nil
        let data = try PropertyListSerialization.data(fromPropertyList: values, format: .xml, options: 0)
        try Self.atomicWrite(data, to: url, permissions: permissions, fileManager: fileManager)
    }

    package static func atomicWrite(
        _ data: Data,
        to path: URL,
        permissions: NSNumber? = nil,
        fileManager: FileManager = .default
    ) throws {
        let directory = path.deletingLastPathComponent()
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let pending = directory.appendingPathComponent(".asciine-tmp-\(UUID().uuidString)")
        defer { try? fileManager.removeItem(at: pending) }
        guard fileManager.createFile(atPath: pending.path, contents: data, attributes: [.posixPermissions: 0o600])
        else {
            throw SettingsError.writeFailed(path.path)
        }
        let handle = try FileHandle(forWritingTo: pending)
        defer { try? handle.close() }
        if let permissions, fchmod(handle.fileDescriptor, mode_t(permissions.uint16Value)) != 0 {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        try handle.synchronize()
        guard rename(pending.path, path.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }
}

/// Process-scoped settings facade backed by the configured `SettingsEnvironment`.
///
/// Defaults strictly to `.production` so the installed screensaver requires no configuration.
/// Development hosts and tests explicitly select `.development` or `.custom(URL)` before
/// initializing any settings-dependent view or renderer.
package enum Settings {
    package static let module = "io.github.alexesprit.asciine"

    private struct Stamp: Equatable {
        var inode: UInt64
        var seconds: Int
        var nanoseconds: Int
        var size: Int64
    }

    private static var activeEnvironment: SettingsEnvironment = .production
    private static var cached: (url: URL?, stamp: Stamp?, values: SettingsValues)?
    package private(set) static var lastSaveError: Error?

    package static var environment: SettingsEnvironment { activeEnvironment }

    package static var file: URL? { try? activeEnvironment.resolveURL() }

    @discardableResult
    package static func configure(_ environment: SettingsEnvironment) throws -> URL {
        let resolved = try environment.resolveURL()
        activeEnvironment = environment
        cached = nil
        lastSaveError = nil
        return resolved
    }

    private static func stamp(for url: URL?) -> Stamp? {
        guard let url else { return nil }
        var s = stat()
        guard stat(url.path, &s) == 0 else { return nil }
        return Stamp(
            inode: UInt64(s.st_ino), seconds: s.st_mtimespec.tv_sec,
            nanoseconds: s.st_mtimespec.tv_nsec, size: Int64(s.st_size))
    }

    /// The options sheet and saver can run in different processes. Reload when the file changes.
    private static func current() -> SettingsValues {
        let url = file
        let now = stamp(for: url)
        if let c = cached, c.url == url, c.stamp == now { return c.values }
        var values = SettingsValues()
        if let url, now != nil, let loaded = try? SettingsStore(url: url).read() {
            values = loaded
        }
        cached = (url, now, values)
        return values
    }

    /// Applies a partial key update via read-modify-write so unrelated external changes are preserved.
    /// A failed save applies changes to the cache only while that cache remains current.
    /// The next successful save uses the file and the newly requested keys, replacing that temporary state.
    package static func apply(_ changes: [String: Any]) {
        guard !changes.isEmpty else { return }
        do {
            let url = try activeEnvironment.resolveURL()
            let (_, updated) = try SettingsStore(url: url).update(changes)
            lastSaveError = nil
            cached = (url, stamp(for: url), updated)
        } catch {
            lastSaveError = error
            var next = current()
            next.take { changes[$0] }
            let url = try? activeEnvironment.resolveURL()
            cached = (url, stamp(for: url), next)
        }
    }

    package static var values: SettingsValues { current() }

    static func readRaw() -> [String: Any] {
        guard let url = file else { return [:] }
        return (try? SettingsStore(url: url).readRaw()) ?? [:]
    }

    static var hud: Bool {
        get { current().hud }
        set { apply(["hud": newValue]) }
    }

    static var showPerformance: Bool {
        get { current().showPerformance }
        set { apply(["showPerformance": newValue]) }
    }

    static var glyphStyle: GlyphStyle {
        get { current().glyphStyle }
        set { apply(["glyphStyle": newValue.rawValue]) }
    }

    static var cellScale: CellScale {
        get { current().cellScale }
        set { apply(["cellScale": newValue.rawValue]) }
    }

    static var sceneOptions: SceneOptions {
        current().sceneOptions()
    }

    static var oceanRain: RainMode {
        get { current().oceanRain }
        set { apply(["oceanRain": newValue.rawValue]) }
    }

    static var oceanTime: String {
        get { current().oceanTime }
        set { apply(["oceanTime": newValue]) }
    }

    static var scene: SceneChoice {
        get { current().scene }
        set { apply(["scene": newValue.rawValue]) }
    }

    static var backend: RenderBackend {
        get { current().effectiveBackend }
        set { apply(["backend": newValue.rawValue]) }
    }

    static var technique: RenderTechnique {
        get { current().technique }
        set { apply(["technique": newValue.rawValue]) }
    }

    static var frameLimit: FrameLimit {
        get { current().frameLimit }
        set { apply(["frameLimit": newValue.rawValue]) }
    }
}
