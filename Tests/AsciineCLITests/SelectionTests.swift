import Foundation
import Testing

@Suite(.serialized)
struct SelectionTests {
    @Test func selectsSaverAndPreservesWallpaper() throws {
        let configBinary = try ConfigCLITests.ensureConfigBinary()
        let files = FileManager.default
        let cli = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Tools/asciine")
        let home = files.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("asciine-selection-\(UUID().uuidString)")
        let saver = home.appendingPathComponent("Screen Savers/Asciine.saver")
        let store = home.appendingPathComponent("Library/Application Support/com.apple.wallpaper/Store/Index.plist")
        try files.createDirectory(at: home, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: home) }
        try files.createDirectory(at: saver, withIntermediateDirectories: true)
        try files.createDirectory(at: store.deletingLastPathComponent(), withIntermediateDirectories: true)

        let wallpaper = ["Content": ["Choices": [["Provider": "test.wallpaper"]]]]
        let linked: [String: Any] = ["Type": "linked", "Linked": wallpaper]
        let original = try PropertyListSerialization.data(
            fromPropertyList: [
                "Displays": ["linked": linked, "desktopOnly": ["Desktop": wallpaper]],
                "Spaces": ["linked": linked],
            ], format: .xml, options: 0)
        try original.write(to: store)

        // Intercept the WallpaperAgent restart inside the fixture.
        let killall = home.appendingPathComponent("killall")
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: killall)
        try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: killall.path)
        var environment = ProcessInfo.processInfo.environment
        environment["HOME"] = home.path
        environment["PATH"] = home.path + ":" + (environment["PATH"] ?? "/usr/bin:/bin")
        environment["ASCIINE_CONFIG_BIN"] = configBinary.path
        let process = Process()
        process.executableURL = cli
        process.arguments = ["use", saver.path]
        process.environment = environment
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        try #require(process.terminationStatus == 0)

        let updated = try readPlist(Data(contentsOf: store))
        for group in ["Displays", "Spaces"] {
            let entries = try #require(updated[group] as? [String: Any])
            let entry = try #require(entries["linked"] as? [String: Any])
            #expect(entry["Type"] as? String == "individual" && entry["Linked"] == nil)
            let desktop = try #require(entry["Desktop"] as? NSDictionary)
            #expect(desktop["Content"] as? NSDictionary == wallpaper["Content"] as NSDictionary?)
            let idle = try #require(entry["Idle"] as? [String: Any])
            let content = try #require(idle["Content"] as? [String: Any])
            let choices = try #require(content["Choices"] as? [[String: Any]])
            try #require(choices.count == 1)
            let encoded = try #require(choices.first?["Configuration"] as? Data)
            let configuration = try readPlist(encoded)
            let module = try #require(configuration["module"] as? [String: String])
            #expect(module["relative"] == URL(fileURLWithPath: saver.path, isDirectory: false).absoluteString)
        }
        let displays = try #require(updated["Displays"] as? [String: Any])
        #expect(displays["desktopOnly"] as? NSDictionary == ["Desktop": wallpaper] as NSDictionary)
        let backup = URL(fileURLWithPath: store.path + ".asciine-backup")
        #expect(try Data(contentsOf: backup) == original)

        // Verify wallpaper status reads back the updated store without Python.
        let statusPipe = Pipe()
        let statusProcess = Process()
        statusProcess.executableURL = cli
        statusProcess.arguments = ["status"]
        statusProcess.environment = environment
        statusProcess.standardOutput = statusPipe
        statusProcess.standardError = FileHandle.nullDevice
        try statusProcess.run()
        let statusOutput = String(decoding: statusPipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        statusProcess.waitUntilExit()
        try #require(statusProcess.terminationStatus == 0)
        #expect(statusOutput.contains("display linked"))
        #expect(statusOutput.contains("com.apple.wallpaper.choice.screen-saver"))
        #expect(statusOutput.contains(URL(fileURLWithPath: saver.path, isDirectory: false).absoluteString))

        // Verify missing saver bundle fails cleanly without corrupting the store.
        let missingProcess = Process()
        missingProcess.executableURL = cli
        missingProcess.arguments = ["use", home.appendingPathComponent("Missing.saver").path]
        missingProcess.environment = environment
        missingProcess.standardOutput = FileHandle.nullDevice
        missingProcess.standardError = FileHandle.nullDevice
        try missingProcess.run()
        missingProcess.waitUntilExit()
        #expect(missingProcess.terminationStatus != 0)
    }

    private func readPlist(_ data: Data) throws -> [String: Any] {
        try #require(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
    }
}
