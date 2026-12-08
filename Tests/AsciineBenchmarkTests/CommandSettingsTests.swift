import Foundation
import Testing

@testable import AsciineBenchmark
import AsciineCLI

struct CommandSettingsTests {
    @Test func readsValuedOptionsAndSwitches() throws {
        let parsed = try options(
            ["--backend", "gpu", "--fps", "unlimited", "--verify-only"][...],
            values: ["--backend", "--fps"], switches: ["--verify-only"])
        #expect(parsed == ["--backend": "gpu", "--fps": "unlimited", "--verify-only": ""])
    }

    @Test(arguments: [["--fps"], ["--fps", "--backend", "gpu"], ["--fps", "30", "--fps", "60"], ["--unknown"]])
    func rejectsIncompleteDuplicateOrUnknownOptions(arguments: [String]) {
        #expect(throws: CommandError.self) {
            try options(arguments[...], values: ["--fps", "--backend"])
        }
    }

    @Test func settingUpdatesNormalizeLegacyBackendAndPreserveUnknownValuesAndPermissions() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("asciine-settings-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("settings.plist")
        let legacy = ["backend": "hybrid", "scene": "unrecognized", "futureKey": "preserve"]
        let data = try PropertyListSerialization.data(fromPropertyList: legacy, format: .xml, options: 0)
        try data.write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: file.path)
        let effective = try updateSettings(file, ["frameLimit": 0])
        #expect(effective["backend"] as? String == "gpu")
        #expect(effective["scene"] as? String == "aquarium")
        #expect(effective["frameLimit"] as? Int == 0)
        #expect(effective["glyphStyle"] as? String == "classic")
        let styled = try updateSettings(file, ["glyphStyle": "dots"])
        #expect(styled["glyphStyle"] as? String == "dots")
        let stored = try readSettings(file)
        #expect(stored["glyphStyle"] as? String == "dots")
        #expect(stored["backend"] as? String == "gpu")
        #expect(stored["scene"] as? String == "unrecognized")
        #expect(stored["futureKey"] as? String == "preserve")
        let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
        #expect(attributes[.posixPermissions] as? Int == 0o640)
    }
}
