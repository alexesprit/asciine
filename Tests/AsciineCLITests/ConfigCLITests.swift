import Foundation
import Testing

@Suite(.serialized)
struct ConfigCLITests {
    private static let buildLock = NSLock()

    private static var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    static func ensureConfigBinary() throws -> URL {
        if let override = ProcessInfo.processInfo.environment["ASCIINE_CONFIG_BIN"], !override.isEmpty {
            let binary = URL(fileURLWithPath: override)
            try #require(FileManager.default.isExecutableFile(atPath: binary.path), "Missing \(binary.path)")
            return binary
        }
        buildLock.lock()
        defer { buildLock.unlock() }
        let binary = repoRoot.appendingPathComponent("build/asciine-config")
        let make = Process()
        make.executableURL = URL(fileURLWithPath: "/usr/bin/make")
        make.arguments = ["-C", repoRoot.path, "-s", "build/asciine-config"]
        make.standardOutput = FileHandle.nullDevice
        let errPipe = Pipe()
        make.standardError = errPipe
        try make.run()
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        make.waitUntilExit()
        try #require(make.terminationStatus == 0, "\(String(decoding: errData, as: UTF8.self))")
        return binary
    }

    private static func runConfig(
        binary: URL, _ arguments: [String], home: URL
    ) throws -> (status: Int32, stdout: String, stderr: String) {
        let process = Process()
        process.executableURL = binary
        process.arguments = arguments
        var env = ProcessInfo.processInfo.environment
        env["HOME"] = home.path
        env["CFFIXED_USER_HOME"] = home.path
        env.removeValue(forKey: "APP_SANDBOX_CONTAINER_ID")
        process.environment = env
        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe
        try process.run()
        let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (
            process.terminationStatus,
            String(decoding: outData, as: UTF8.self),
            String(decoding: errData, as: UTF8.self)
        )
    }

    @Test func isolatesDevelopmentAndProductionSettingsAcrossCLIInvocations() throws {
        let binary = try Self.ensureConfigBinary()
        let files = FileManager.default
        let fakeHome = files.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("asciine-config-cli-\(UUID().uuidString)")
        try files.createDirectory(at: fakeHome, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: fakeHome) }

        let prodContainer = fakeHome.appendingPathComponent(
            "Library/Containers/com.apple.ScreenSaver.Engine.legacyScreenSaver/Data/Library")
        let prodPlist = prodContainer.appendingPathComponent(
            "Application Support/io.github.alexesprit.asciine/settings.plist")
        let devPlist = fakeHome.appendingPathComponent(
            "Library/Application Support/io.github.alexesprit.asciine/development/settings.plist")

        // Production absent: dev show succeeds with canonical defaults and creates neither file.
        let initialDev = try Self.runConfig(binary: binary, ["show", "--env", "development"], home: fakeHome)
        try #require(initialDev.status == 0, "\(initialDev.stderr)")
        let initialJSON = try #require(
            JSONSerialization.jsonObject(with: Data(initialDev.stdout.utf8)) as? [String: Any])
        #expect(initialJSON["environment"] as? String == "development")
        #expect(initialJSON["path"] as? String == devPlist.path)
        try #require(
            (initialJSON["path"] as? String)?.hasPrefix(fakeHome.path + "/") == true,
            "Refusing to run destructive CLI test outside controlled fixture home")
        #expect(initialJSON["scene"] as? String == "aquarium")
        #expect(initialJSON["backend"] as? String == "cpu")
        #expect(initialJSON["oceanRain"] as? String == "off")
        #expect(!files.fileExists(atPath: devPlist.path))
        #expect(!files.fileExists(atPath: prodContainer.path))

        // Production absent: dev set writes only dev plist and never creates production container/file.
        let setDev = try Self.runConfig(
            binary: binary,
            [
                "set", "--env", "development", "--scene", "ocean-drive", "--backend", "gpu",
                "--ocean-rain", "dynamic", "--time-of-day", "18:30", "--glyph-style", "blocks",
            ], home: fakeHome)
        try #require(setDev.status == 0, "\(setDev.stderr)")
        let clockJSON = try #require(JSONSerialization.jsonObject(with: Data(setDev.stdout.utf8)) as? [String: Any])
        #expect(clockJSON["timeOfDay"] as? String == "18:30")
        #expect(clockJSON["aquariumTime"] == nil && clockJSON["oceanTime"] == nil)
        let invalidClock = try Self.runConfig(
            binary: binary, ["set", "--env", "development", "--time-of-day", "classic"], home: fakeHome)
        #expect(invalidClock.status != 0 && invalidClock.stderr.contains("--time-of-day"))
        #expect(files.fileExists(atPath: devPlist.path))
        #expect(!files.fileExists(atPath: prodContainer.path))
        #expect(!files.fileExists(atPath: prodPlist.path))

        // Create production container + plist and prove mutual byte-for-byte isolation.
        try files.createDirectory(at: prodContainer, withIntermediateDirectories: true)
        let initialProd = try Self.runConfig(binary: binary, ["show", "--env", "production"], home: fakeHome)
        try #require(initialProd.status == 0, "\(initialProd.stderr)")
        let initialProdJSON = try #require(
            JSONSerialization.jsonObject(with: Data(initialProd.stdout.utf8)) as? [String: Any])
        #expect(initialProdJSON["timeOfDay"] as? String == "local")
        try #require(
            initialProdJSON["path"] as? String == prodPlist.path,
            "Refusing to run destructive production CLI test outside controlled fixture home")
        let setProd = try Self.runConfig(
            binary: binary,
            ["set", "--env", "production", "--scene", "spheres", "--fps", "60"],
            home: fakeHome)
        try #require(setProd.status == 0, "\(setProd.stderr)")
        let prodBytes = try Data(contentsOf: prodPlist)
        let devBytesBefore = try Data(contentsOf: devPlist)

        // Updating dev leaves production byte-for-byte unchanged.
        let setDevAgain = try Self.runConfig(
            binary: binary, ["set", "--env", "development", "--hud", "off"], home: fakeHome)
        try #require(setDevAgain.status == 0, "\(setDevAgain.stderr)")
        #expect(try Data(contentsOf: prodPlist) == prodBytes)
        let devBytesAfter = try Data(contentsOf: devPlist)
        #expect(devBytesAfter != devBytesBefore)

        // Updating production leaves development byte-for-byte unchanged.
        let setProdAgain = try Self.runConfig(
            binary: binary, ["set", "--env", "production", "--cell-scale", "0.5"], home: fakeHome)
        try #require(setProdAgain.status == 0, "\(setProdAgain.stderr)")
        #expect(try Data(contentsOf: devPlist) == devBytesAfter)

        // Reject mutually exclusive --env and --settings flags.
        let conflict = try Self.runConfig(
            binary: binary,
            ["show", "--env", "development", "--settings", fakeHome.appendingPathComponent("x.plist").path],
            home: fakeHome)
        #expect(conflict.status != 0)
    }
}
