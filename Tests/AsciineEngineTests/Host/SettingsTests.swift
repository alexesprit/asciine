import AppKit
import Foundation
import Testing

@testable import AsciineEngine

@Suite(.serialized)
struct SettingsTests {
    private static func makeTempDir(_ prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test func canonicalDefaultsMatchProduction() {
        let defaults = SettingsValues()
        #expect(!defaults.spanning)
        #expect(defaults.hud)
        #expect(!defaults.showPerformance)
        #expect(defaults.cellScale == .normal)
        #expect(defaults.glyphStyle == .classic)
        #expect(defaults.frameLimit == .fps30)
        #expect(defaults.scene == .aquarium)
        #expect(defaults.oceanRain == .off)
        #expect(defaults.timeOfDay == .local)
        #expect(defaults.backend == .cpu)
        #expect(defaults.technique == .rasterization)
        #expect(defaults.effectiveBackend == .cpu)
    }

    @Test func serializationRoundTripAndLegacyCompatibility() throws {
        let root = try Self.makeTempDir("asciine-settings-roundtrip")
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("settings.plist")
        let store = SettingsStore(url: file)

        var custom = SettingsValues()
        custom.spanning = true
        custom.hud = false
        custom.showPerformance = true
        custom.cellScale = .threeQuarters
        custom.glyphStyle = .blocks
        custom.frameLimit = .unlimited
        custom.scene = .oceanDrive
        custom.oceanRain = .dynamic
        custom.timeOfDay = .fixed(66_600)
        custom.backend = .gpu
        custom.technique = .pathTracing
        _ = try store.update([
            "spanning": true,
            "hud": false,
            "showPerformance": true,
            "cellScale": CellScale.threeQuarters.rawValue,
            "glyphStyle": GlyphStyle.blocks.rawValue,
            "frameLimit": FrameLimit.unlimited.rawValue,
            "scene": SceneChoice.oceanDrive.rawValue,
            "oceanRain": RainMode.dynamic.rawValue,
            "timeOfDay": "18:30",
            "backend": RenderBackend.gpu.rawValue,
            "technique": RenderTechnique.pathTracing.rawValue,
        ])

        #expect(try store.read() == custom)
        let raw = try store.readRaw()
        #expect(raw["denser"] == nil)

        // Legacy keys: denser Bool, hybrid backend, Bool oceanRain.
        let legacyFile = root.appendingPathComponent("legacy.plist")
        let legacyPlist: [String: Any] = [
            "denser": true,
            "backend": "hybrid",
            "oceanRain": true,
            "futureKey": "keep-me",
        ]
        try PropertyListSerialization.data(fromPropertyList: legacyPlist, format: .xml, options: 0)
            .write(to: legacyFile)
        let legacyStore = SettingsStore(url: legacyFile)
        let decoded = try legacyStore.read()
        #expect(decoded.cellScale == .denser)
        #expect(decoded.backend == .gpu)
        #expect(decoded.oceanRain == .on)

        // Partial update preserves unknown keys and syncs/removes legacy denser.
        _ = try legacyStore.update(["cellScale": CellScale.quarter.rawValue])
        let savedRaw = try legacyStore.readRaw()
        #expect(savedRaw["futureKey"] as? String == "keep-me")
        #expect(savedRaw["denser"] == nil)
        #expect(try legacyStore.read().cellScale == .quarter)
    }

    @Test func rejectsInvalidValuesAndBooleanNumericCrossBridging() {
        let malformed: [String: Any] = [
            "spanning": 1,
            "hud": 0,
            "showPerformance": "true",
            "cellScale": true,
            "denser": 1,
            "glyphStyle": "unknown",
            "frameLimit": false,
            "scene": "mars",
            "oceanRain": "hail",
            "timeOfDay": "25:99",
            "backend": "vulkan",
            "technique": "raymarch",
        ]
        let decoded = SettingsValues(dictionary: malformed)
        #expect(decoded == SettingsValues())

        let negativeFPS = SettingsValues(dictionary: ["frameLimit": -5])
        #expect(negativeFPS.frameLimit == .fps30)

        let floatFPS = SettingsValues(dictionary: ["frameLimit": 45.5])
        #expect(floatFPS.frameLimit == .fps30)
    }

    @Test func timeOfDayUsesOnlyTheGlobalPreference() throws {
        let root = try Self.makeTempDir("asciine-clock-preference")
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("settings.plist")
        let legacy = ["aquariumTime": "07:45", "oceanTime": "cycle"]
        try PropertyListSerialization.data(fromPropertyList: legacy, format: .xml, options: 0).write(to: file)

        let store = SettingsStore(url: file)
        #expect(try store.read().timeOfDay == .local)
        let (raw, values) = try store.update(["scene": "spheres"])
        #expect(values.timeOfDay == .local)
        #expect(raw["timeOfDay"] == nil)
        #expect(raw["aquariumTime"] as? String == "07:45" && raw["oceanTime"] as? String == "cycle")

        _ = try store.update(["timeOfDay": "18:30"])
        _ = try store.update(["timeOfDay": "24:00"])
        #expect(try store.read().timeOfDay == .fixed(66_600))
    }

    @Test func requestedVersusEffectiveRenderConfiguration() {
        var values = SettingsValues()
        values.scene = .aquarium
        values.backend = .gpu
        values.technique = .pathTracing
        let aquariumSelection = values.resolveRenderSelection(device: nil)
        #expect(aquariumSelection.requested == RenderConfiguration(technique: .pathTracing, backend: .gpu))
        #expect(aquariumSelection.effective == RenderConfiguration(technique: .rasterization, backend: .gpu))
        #expect(aquariumSelection.fallbackReason == PathTracingUnavailable.check(nil))

        values.scene = .spheres
        values.backend = .cpu
        let cpuSelection = values.resolveRenderSelection(device: nil)
        #expect(cpuSelection.requested == RenderConfiguration(technique: .pathTracing, backend: .cpu))
        #expect(cpuSelection.effective == RenderConfiguration(technique: .rasterization, backend: .cpu))
        #expect(cpuSelection.fallbackReason == .backend)
    }

    @Test func cacheInvalidationExternalReplacementAndContextSwitching() throws {
        let root = try Self.makeTempDir("asciine-settings-cache")
        defer { try? FileManager.default.removeItem(at: root) }
        let fileA = root.appendingPathComponent("a/settings.plist")
        let fileB = root.appendingPathComponent("b/settings.plist")
        let previous = Settings.environment
        defer { _ = try? Settings.configure(previous) }

        // Switching between two non-existent files must not leak cached values.
        try Settings.configure(.custom(fileA))
        #expect(Settings.values == SettingsValues())
        Settings.apply(["scene": "spheres", "backend": "gpu"])
        #expect(Settings.scene == .spheres && Settings.backend == .gpu)

        try Settings.configure(.custom(fileB))
        #expect(Settings.values == SettingsValues())
        #expect(!FileManager.default.fileExists(atPath: fileB.path))

        // External atomic replacement is detected immediately on the next read.
        try Settings.configure(.custom(fileA))
        #expect(Settings.scene == .spheres)
        _ = try SettingsStore(url: fileA).update(["scene": "ocean-drive", "oceanRain": "on"])
        #expect(Settings.scene == .oceanDrive)
        #expect(Settings.oceanRain == .on)
    }

    @Test func environmentPathResolutionAndProductionDevelopmentIsolation() throws {
        let fakeHome = try Self.makeTempDir("asciine-env-isolation")
        defer { try? FileManager.default.removeItem(at: fakeHome) }
        let files = FileManager.default

        // Unsandboxed macOS 14+ without legacy container fails cleanly and does not create it.
        #expect(throws: SettingsError.self) {
            _ = try SettingsEnvironment.production.resolveURL(
                fileManager: files, home: fakeHome, environment: [:], osMajorVersion: 15)
        }
        let containerLib = fakeHome.appendingPathComponent(
            "Library/Containers/com.apple.ScreenSaver.Engine.legacyScreenSaver/Data/Library")
        #expect(!files.fileExists(atPath: containerLib.path))

        // Development resolves cleanly even when production container is absent, and never creates production.
        let devURL = try SettingsEnvironment.development.resolveURL(
            fileManager: files, home: fakeHome, environment: [:], osMajorVersion: 15)
        let previous = Settings.environment
        defer { _ = try? Settings.configure(previous) }

        try Settings.configure(.custom(devURL))
        Settings.apply(["scene": "ocean-drive", "backend": "gpu", "cellScale": 0.5])
        #expect(files.fileExists(atPath: devURL.path))
        #expect(!files.fileExists(atPath: containerLib.path))

        // On macOS 13 (non-contained), development and production paths must remain distinct.
        let prod13 = try SettingsEnvironment.production.resolveURL(
            fileManager: files, home: fakeHome, environment: [:], osMajorVersion: 13)
        let dev13 = try SettingsEnvironment.development.resolveURL(
            fileManager: files, home: fakeHome, environment: [:], osMajorVersion: 13)
        #expect(prod13 != dev13)
        #expect(!files.fileExists(atPath: prod13.path))

        // Create production container on macOS 15 and prove byte-for-byte mutual isolation.
        try files.createDirectory(at: containerLib, withIntermediateDirectories: true)
        let prodURL = try SettingsEnvironment.production.resolveURL(
            fileManager: files, home: fakeHome, environment: [:], osMajorVersion: 15)
        #expect(prodURL != devURL)

        _ = try SettingsStore(url: prodURL).update(["scene": "aquarium", "backend": "cpu", "frameLimit": 30])
        let prodBytesBefore = try Data(contentsOf: prodURL)

        // Modifying development leaves production byte-for-byte unchanged.
        try Settings.configure(.custom(devURL))
        Settings.apply(["scene": "spheres", "glyphStyle": "dots", "hud": false])
        #expect(try Data(contentsOf: prodURL) == prodBytesBefore)

        // Modifying production leaves development byte-for-byte unchanged.
        let devBytesBefore = try Data(contentsOf: devURL)
        try Settings.configure(.custom(prodURL))
        Settings.apply(["frameLimit": 60, "showPerformance": true])
        #expect(try Data(contentsOf: devURL) == devBytesBefore)

        // Sandboxed process on macOS 14+ resolves directly inside its own home/Application Support.
        let sandboxHome = fakeHome.appendingPathComponent(
            "Library/Containers/com.apple.ScreenSaver.Engine.legacyScreenSaver/Data")
        let sandboxProd = try SettingsEnvironment.production.resolveURL(
            fileManager: files, home: sandboxHome,
            environment: ["APP_SANDBOX_CONTAINER_ID": "com.apple.ScreenSaver.Engine.legacyScreenSaver"],
            osMajorVersion: 15)
        #expect(
            sandboxProd.path
                == sandboxHome.appendingPathComponent(
                    "Library/Application Support/\(Settings.module)/settings.plist"
                ).path)
    }

    @Test func environmentModeParserRejectsInvalidCombinations() {
        #expect(SettingsEnvironment(mode: "production", path: nil) == .production)
        #expect(SettingsEnvironment(mode: "development", path: nil) == .development)
        #expect(
            SettingsEnvironment(mode: "custom", path: "/tmp/test.plist")
                == .custom(URL(fileURLWithPath: "/tmp/test.plist")))
        #expect(SettingsEnvironment(mode: "production", path: "/tmp/x.plist") == nil)
        #expect(SettingsEnvironment(mode: "development", path: "/tmp/x.plist") == nil)
        #expect(SettingsEnvironment(mode: "custom", path: nil) == nil)
        #expect(SettingsEnvironment(mode: "custom", path: "") == nil)
        #expect(SettingsEnvironment(mode: "staging", path: nil) == nil)
    }

    @Test @MainActor func settingsControlsAndStoreStayConsistent() throws {
        let root = try Self.makeTempDir("asciine-settings-ui")
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("ui-settings.plist")
        let previous = Settings.environment
        defer { _ = try? Settings.configure(previous) }

        try Settings.configure(.custom(file))
        _ = try SettingsStore(url: file).update([
            "scene": "ocean-drive",
            "backend": "gpu",
            "oceanRain": "on",
            "timeOfDay": "18:00",
            "glyphStyle": "lines",
            "cellScale": 0.5,
            "hud": false,
            "futureKey": "untouched",
        ])

        let controls = SettingsControlsView()
        controls.load()
        var changeCount = 0
        controls.onChange = { changeCount += 1 }
        // Simulate changing a popup in the controls stack and verify both UI and store stay consistent.
        let popups = controls.stack.arrangedSubviews
            .compactMap { $0 as? NSStackView }
            .flatMap(\.arrangedSubviews)
            .compactMap { $0 as? NSPopUpButton }
        let glyphPopup = try #require(popups.first { $0.itemTitles == GlyphStyle.allCases.map(\.title) })
        #expect(glyphPopup.titleOfSelectedItem == GlyphStyle.lines.title)
        glyphPopup.selectItem(withTitle: GlyphStyle.dots.title)
        let action = try #require(glyphPopup.action)
        _ = (glyphPopup.target as AnyObject?)?.perform(action, with: glyphPopup)

        #expect(changeCount == 1)
        let stored = try SettingsStore(url: file).read()
        #expect(stored.glyphStyle == .dots)
        #expect(stored.scene == .oceanDrive)
        #expect(stored.oceanRain == .on)
        #expect(stored.timeOfDay == .fixed(64_800))
        #expect(stored.cellScale == .denser)
        #expect(stored.hud == false)
        let raw = try SettingsStore(url: file).readRaw()
        #expect(raw["futureKey"] as? String == "untouched")

        let rows = controls.stack.arrangedSubviews.compactMap { $0 as? NSStackView }
        let timeRow = try #require(
            rows.first { row in
                row.arrangedSubviews.contains { $0 is NSDatePicker }
            })
        let picker = try #require(timeRow.arrangedSubviews.compactMap { $0 as? NSDatePicker }.first)
        #expect(!timeRow.isHidden && !picker.isHidden)
        picker.dateValue = Date(timeIntervalSinceReferenceDate: 27_900)
        #expect(picker.sendAction(picker.action, to: picker.target))
        #expect(Settings.values.timeOfDay == .fixed(27_900))
        for scene in ["spheres", "aquarium", "ocean-drive"] {
            Settings.apply(["scene": scene])
            controls.load()
            #expect(timeRow.isHidden == (scene == "spheres"))
            #expect(Settings.values.timeOfDay == .fixed(27_900))
            #expect(picker.dateValue == Date(timeIntervalSinceReferenceDate: 27_900))
        }
    }

    @Test @MainActor func partialControlEditsPreserveExternalChangesAndRequestedFallbacks() throws {
        let root = try Self.makeTempDir("asciine-settings-partial")
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("settings.plist")
        let previous = Settings.environment
        defer { _ = try? Settings.configure(previous) }

        try Settings.configure(.custom(file))
        _ = try SettingsStore(url: file).update([
            "scene": "aquarium",
            "backend": "gpu",
            "technique": "path-tracing",
            "glyphStyle": "classic",
            "frameLimit": 30,
            "hud": true,
        ])

        let controls = SettingsControlsView()
        controls.load()

        // Simulate an external CLI update after the sidebar loaded.
        _ = try SettingsStore(url: file).update([
            "glyphStyle": "blocks",
            "oceanRain": "dynamic",
        ])

        // Change only FPS in the UI; external glyphStyle/oceanRain and fallback-masked technique must survive.
        let popups = controls.stack.arrangedSubviews
            .compactMap { $0 as? NSStackView }
            .flatMap(\.arrangedSubviews)
            .compactMap { $0 as? NSPopUpButton }
        let fpsPopup = try #require(popups.first { $0.itemTitles.contains(FrameLimit.fps60.title) })
        fpsPopup.selectItem(withTag: FrameLimit.fps60.rawValue)
        let fpsAction = try #require(fpsPopup.action)
        _ = (fpsPopup.target as AnyObject?)?.perform(fpsAction)

        let stored = try SettingsStore(url: file).read()
        #expect(stored.frameLimit == .fps60)
        #expect(stored.glyphStyle == .blocks)
        #expect(stored.oceanRain == .dynamic)
        #expect(stored.technique == .pathTracing)
        #expect(stored.backend == .gpu)

        // Controls refreshed to reflect the externally changed glyph style.
        let glyphPopup = try #require(popups.first { $0.itemTitles == GlyphStyle.allCases.map(\.title) })
        #expect(glyphPopup.titleOfSelectedItem == GlyphStyle.blocks.title)

        // Cycling glyph style via shortcut reads authoritative disk state and updates both store and popup.
        _ = try SettingsStore(url: file).update(["glyphStyle": "dots"])
        controls.cycleGlyphStyle()
        #expect(try SettingsStore(url: file).read().glyphStyle == .lines)
        #expect(glyphPopup.titleOfSelectedItem == GlyphStyle.lines.title)
    }

    @Test @MainActor func malformedFilesAreProtectedAndSaveFailuresRecoverCleanly() throws {
        let root = try Self.makeTempDir("asciine-settings-errors")
        defer { try? FileManager.default.removeItem(at: root) }
        let malformedFile = root.appendingPathComponent("malformed.plist")
        let corruptBytes = Data("<<<not a plist>>>".utf8)
        try corruptBytes.write(to: malformedFile)

        let store = SettingsStore(url: malformedFile)
        #expect(throws: Error.self) {
            _ = try store.read()
        }
        #expect(throws: Error.self) {
            _ = try store.update(["hud": false])
        }
        // Existing malformed file must never be silently destroyed.
        #expect(try Data(contentsOf: malformedFile) == corruptBytes)

        let previous = Settings.environment
        defer { _ = try? Settings.configure(previous) }

        try Settings.configure(.custom(malformedFile))
        #expect(Settings.lastSaveError == nil)

        // Establish in-memory values, then verify failed partial apply retains them and surfaces error.
        Settings.apply(["oceanRain": "on", "glyphStyle": "blocks", "cellScale": 0.5])
        #expect(Settings.lastSaveError != nil)
        #expect(Settings.values.oceanRain == .on)
        #expect(Settings.values.glyphStyle == .blocks)
        #expect(Settings.values.cellScale == .denser)

        Settings.apply(["hud": false])
        #expect(Settings.lastSaveError != nil)
        #expect(Settings.values.hud == false)
        // Unrelated session-local fields must not reset to defaults on partial fallback apply.
        #expect(Settings.values.oceanRain == .on)
        #expect(Settings.values.glyphStyle == .blocks)
        #expect(Settings.values.cellScale == .denser)
        #expect(try Data(contentsOf: malformedFile) == corruptBytes)

        let controls = SettingsControlsView()
        controls.load()
        #expect(!controls.saveErrorLabel.isHidden)
        #expect(controls.saveErrorLabel.stringValue.contains("Reapply changes"))

        // Once storage recovers, a partial save uses the restored file as its base.
        try FileManager.default.removeItem(at: malformedFile)
        _ = try store.update(["oceanRain": "dynamic"])
        Settings.apply(["frameLimit": 60])
        #expect(Settings.lastSaveError == nil)
        let restored = try store.read()
        #expect(restored.frameLimit == .fps60)
        #expect(restored.oceanRain == .dynamic)
        #expect(restored.glyphStyle == SettingsValues().glyphStyle)
        #expect(restored.cellScale == SettingsValues().cellScale)
        #expect(restored.hud)
        #expect(Settings.values == restored)
        controls.load()
        #expect(controls.saveErrorLabel.isHidden)

        // Unavailable directory (file blocking parent path) also surfaces an error without crashing.
        let blockingFile = root.appendingPathComponent("not-a-dir")
        try Data("x".utf8).write(to: blockingFile)
        let unreachable = blockingFile.appendingPathComponent("settings.plist")
        try Settings.configure(.custom(unreachable))
        Settings.apply(["scene": "spheres"])
        #expect(Settings.lastSaveError != nil)
        #expect(Settings.values.scene == .spheres)
    }
}
