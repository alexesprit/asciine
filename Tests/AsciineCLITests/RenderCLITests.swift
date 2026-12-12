import AppKit
import Compression
import CryptoKit
import Foundation
import Testing

@testable import AsciineDiagnostics

private enum RenderCLIHelper {
    static var renderBinary: URL? {
        guard let path = ProcessInfo.processInfo.environment["ASCIINE_RENDER_BIN"], !path.isEmpty else {
            return nil
        }
        return URL(fileURLWithPath: path)
    }

    static var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    struct Result {
        let status: Int32
        let stdout: String
        let stderr: String
    }

    static func run(
        _ arguments: [String],
        cwd: URL = repoRoot,
        environmentOverrides: [String: String?] = [:],
        binary: URL? = nil
    ) throws -> Result {
        let binary = try #require(binary ?? renderBinary, "Set ASCIINE_RENDER_BIN to run render CLI tests.")
        let process = Process()
        process.executableURL = binary
        process.arguments = arguments
        process.currentDirectoryURL = cwd
        var env = ProcessInfo.processInfo.environment
        for (key, value) in environmentOverrides {
            if let value {
                env[key] = value
            } else {
                env.removeValue(forKey: key)
            }
        }
        process.environment = env
        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe
        try process.run()
        let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return Result(
            status: process.terminationStatus,
            stdout: String(decoding: outData, as: UTF8.self),
            stderr: String(decoding: errData, as: UTF8.self))
    }

    static func readU32Words(_ url: URL) throws -> [UInt32] {
        let data = try Data(contentsOf: url)
        return TemporalCapture.unpackU32(data, count: data.count / 4)
    }

    static func readFloats(_ url: URL) throws -> [Float] {
        let data = try Data(contentsOf: url)
        let count = data.count / 4
        var result = [Float](repeating: 0, count: count)
        data.withUnsafeBytes { bytes in
            for i in 0..<count {
                let offset = i * 4
                let bits =
                    UInt32(bytes[offset])
                    | (UInt32(bytes[offset + 1]) << 8)
                    | (UInt32(bytes[offset + 2]) << 16)
                    | (UInt32(bytes[offset + 3]) << 24)
                result[i] = Float(bitPattern: bits)
            }
        }
        return result
    }

    static func isClose(_ a: Float, _ b: Float, relTol: Double = 1e-6, absTol: Double = 1e-7) -> Bool {
        abs(Double(a) - Double(b)) <= max(relTol * max(abs(Double(a)), abs(Double(b))), absTol)
    }
}

@Suite(
    .serialized,
    .enabled(
        if: ProcessInfo.processInfo.environment["ASCIINE_RENDER_BIN"] != nil,
        "Run make check-snapshot-inspect to enable render CLI tests"))
struct SnapshotInspectCLITests {
    @Test func comparesSyntheticCapturesAndReportsIncompatibleReferences() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent("asciine-compare-\(UUID().uuidString)")
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }
        let reference = root.appendingPathComponent("reference")
        let candidate = root.appendingPathComponent("candidate")
        let input: [String: Any] = [
            "backend": "cpu", "preset": "test", "seed": 7, "tick": 90, "ticksPerSecond": 60,
            "width": 1, "height": 1, "cols": 1, "rows": 1, "cellWidth": 1, "cellHeight": 1,
            "scale": 1, "lowest": 0, "denser": false,
        ]
        var manifest: [String: Any] = [
            "format": 1, "revision": "fixture", "system": "test", "device": "test",
            "frames": [["input": input, "camera": Array(repeating: 0, count: 16)]],
        ]
        let manifestData = try JSONSerialization.data(withJSONObject: manifest)
        let stages = try (Data(repeating: 0, count: 36) as NSData).compressed(using: .zlib) as Data
        for directory in [reference, candidate] {
            try files.createDirectory(at: directory, withIntermediateDirectories: true)
            try manifestData.write(to: directory.appendingPathComponent("manifest.json"))
            try stages.write(to: directory.appendingPathComponent("cpu-test-90.stages.zlib"))
        }
        let args = ["snapshot", "compare", reference.path, candidate.path]
        let identical = try RenderCLIHelper.run(args + [root.appendingPathComponent("identical").path])
        #expect(identical.status == 0, "\(identical.stderr)")

        // Provenance differences diagnose environments; they never change the pixel verdict.
        for (directory, receipt) in [
            (reference, "Xcode old; Swift old; Metal old"), (candidate, "Xcode new; Swift new; Metal new"),
        ] {
            manifest["buildProvenance"] = [
                [
                    "artifact": "asciine-render", "sha256": "fixture", "status": "recorded", "buildReceipt": receipt,
                ]
            ]
            try JSONSerialization.data(withJSONObject: manifest).write(
                to: directory.appendingPathComponent("manifest.json"))
        }
        let provenanceReport = root.appendingPathComponent("provenance")
        let provenanceResult = try RenderCLIHelper.run(args + [provenanceReport.path])
        #expect(provenanceResult.status == 0, "\(provenanceResult.stderr)")
        let report = try #require(
            JSONSerialization.jsonObject(with: Data(contentsOf: provenanceReport.appendingPathComponent("report.json")))
                as? [String: Any])
        let referenceProvenance = try #require(report["referenceBuildProvenance"] as? [[String: Any]])
        let candidateProvenance = try #require(report["candidateBuildProvenance"] as? [[String: Any]])
        #expect(referenceProvenance.first?["buildReceipt"] as? String == "Xcode old; Swift old; Metal old")
        #expect(candidateProvenance.first?["buildReceipt"] as? String == "Xcode new; Swift new; Metal new")
        let markdown = try String(contentsOf: provenanceReport.appendingPathComponent("report.md"), encoding: .utf8)
        #expect(markdown.contains("Xcode old; Swift old; Metal old"))
        #expect(markdown.contains("Xcode new; Swift new; Metal new"))

        try manifestData.write(to: reference.appendingPathComponent("manifest.json"))
        let legacyReport = root.appendingPathComponent("legacy")
        let legacyResult = try RenderCLIHelper.run(args + [legacyReport.path])
        #expect(legacyResult.status == 0, "\(legacyResult.stderr)")
        let legacy = try #require(
            JSONSerialization.jsonObject(with: Data(contentsOf: legacyReport.appendingPathComponent("report.json")))
                as? [String: Any])
        #expect((legacy["referenceBuildProvenance"] as? [[String: Any]])?.isEmpty == true)
        let legacyMarkdown = try String(contentsOf: legacyReport.appendingPathComponent("report.md"), encoding: .utf8)
        #expect(legacyMarkdown.contains("Unavailable: this manifest has no build provenance."))
        try manifestData.write(to: candidate.appendingPathComponent("manifest.json"))
        manifest.removeValue(forKey: "buildProvenance")

        // Coverage is categorical: even one changed cell must still fail.
        var changed = Data(repeating: 0, count: 36)
        changed[0] = 1
        try (changed as NSData).compressed(using: .zlib).write(
            to: candidate.appendingPathComponent("cpu-test-90.stages.zlib"))
        let different = try RenderCLIHelper.run(args + [root.appendingPathComponent("different").path])
        #expect(different.status == 1)

        manifest["format"] = 99
        try JSONSerialization.data(withJSONObject: manifest).write(
            to: reference.appendingPathComponent("manifest.json"))
        let incompatibleReport = root.appendingPathComponent("incompatible")
        let incompatible = try RenderCLIHelper.run(args + [incompatibleReport.path])
        #expect(incompatible.status != 0)
        #expect(incompatible.stderr.contains("Unsupported snapshot format 99"))
        #expect(incompatible.stderr.contains(reference.path))
        #expect(files.fileExists(atPath: incompatibleReport.appendingPathComponent("report.json").path))

        try files.removeItem(at: reference.appendingPathComponent("manifest.json"))
        let missing = try RenderCLIHelper.run(args + [root.appendingPathComponent("missing").path])
        #expect(missing.status != 0)
        #expect(missing.stderr.contains("Supply a complete capture directory"))
        #expect(missing.stderr.contains(reference.path))
    }

    @Test func decodesFormatOneOwnerOffline() throws {
        let files = FileManager.default
        let capture = files.temporaryDirectory.appendingPathComponent("asciine-inspect-\(UUID().uuidString)")
        try files.createDirectory(at: capture, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: capture) }

        let fixture: [String: Any] = [
            "backend": "gpu", "preset": "test", "seed": 7, "tick": 90, "ticksPerSecond": 60,
            "width": 5, "height": 3, "cols": 3, "rows": 2, "cellWidth": 2, "cellHeight": 2,
            "scale": 1, "lowest": 0, "denser": false,
        ]
        let frame: [String: Any] = ["input": fixture, "camera": Array(repeating: 0, count: 16)]
        let manifest: [String: Any] = [
            "format": 1, "revision": "fixture", "system": "test", "device": "test", "frames": [frame],
        ]
        let manifestData = try JSONSerialization.data(withJSONObject: manifest)
        try manifestData.write(to: capture.appendingPathComponent("manifest.json"))

        // Literal row-major owners: requested, other, uncovered;
        // other, requested, requested. The uncovered cell deliberately carries
        // the requested ID so material-zero exclusion is independently checked.
        var raw = Data([1, 1, 0, 1, 1, 1])  // Coverage plane.
        raw.append(
            Data([
                2, 0x34, 0x12, 2, 0x34, 0x00, 0, 0x34, 0x12,
                2, 0x34, 0x00, 2, 0x34, 0x12, 2, 0x34, 0x12,
            ]))
        for value: Float in Array(repeating: 1, count: 6) + Array(repeating: 0.75, count: 6) {
            var bits = value.bitPattern.littleEndian
            withUnsafeBytes(of: &bits) { raw.append(contentsOf: $0) }
        }
        raw.append(Data(repeating: 0, count: 6 * 12))  // Material parameters.
        raw.append(Data(repeating: UInt8(ascii: "#") - 32, count: 6))
        raw.append(Data(Array(repeating: [UInt8(12), 34, 56], count: 6).flatMap { $0 }))
        raw.append(Data(repeating: 0, count: 6 * 4 + 5 * 3 * 4))  // Glow and composite.

        let compressed = try (raw as NSData).compressed(using: .zlib) as Data
        try compressed.write(to: capture.appendingPathComponent("gpu-test-90.stages.zlib"))

        let baseArgs = ["snapshot", "inspect", capture.path, "--backend", "gpu", "--tick", "90", "--owner"]
        let result = try RenderCLIHelper.run(baseArgs + ["4660"], cwd: capture)
        try #require(result.status == 0, "\(result.stderr)")
        for expected in ["Visible cells: 3 of 6", "#0C2238 (3)", "Glyph counts: # 3", "0.750 / 0.750 / 0.750"] {
            #expect(result.stdout.contains(expected), "Missing \(expected) in \(result.stdout)")
        }

        let png = try Data(contentsOf: capture.appendingPathComponent("build/gpu-test-90-owner-4660/inspection.png"))
        let pngWidth =
            (UInt32(png[16]) << 24) | (UInt32(png[17]) << 16) | (UInt32(png[18]) << 8) | UInt32(png[19])
        let pngHeight =
            (UInt32(png[20]) << 24) | (UInt32(png[21]) << 16) | (UInt32(png[22]) << 8) | UInt32(png[23])
        #expect(pngWidth == 10 && pngHeight == 3)
        let image = try #require(NSBitmapImageRep(data: png))
        // The 6x4 pixel grid is centered in a 5x3 viewport: one pixel is
        // clipped from the left and top (half-cell padding rounds outward).
        // The right panel is white for selected cells, black otherwise.
        #expect(image.bitsPerSample == 8)
        let expected = [
            [255, 0, 0, 0, 0],
            [0, 255, 255, 255, 255],
            [0, 255, 255, 255, 255],
        ]
        for y in 0..<3 {
            for x in 0..<5 {
                var channels = [Int](repeating: 0, count: image.samplesPerPixel)
                image.getPixel(&channels, atX: x + 5, y: y)
                #expect(
                    Array(channels.prefix(3)) == Array(repeating: expected[y][x], count: 3),
                    "mask pixel (\(x),\(y))")
            }
        }

        let zeroResult = try RenderCLIHelper.run(baseArgs + ["0"], cwd: capture)
        try #require(zeroResult.status == 0, "\(zeroResult.stderr)")
        #expect(zeroResult.stdout.contains("Visible cells: 0 of 6"))

        let duplicate = try RenderCLIHelper.run(baseArgs + ["4660"], cwd: capture)
        #expect(duplicate.status != 0)
    }
}

@Suite(
    .serialized,
    .enabled(
        if: ProcessInfo.processInfo.environment["ASCIINE_RENDER_BIN"] != nil,
        "Run make check-ocean-drive to enable render CLI tests"))
struct OceanCaptureCLITests {
    @Test func canonicalSnapshotTrafficAndHistoricalCompatibility() throws {
        let files = FileManager.default
        let root = RenderCLIHelper.repoRoot.appendingPathComponent("build/traffic-fixture-\(UUID().uuidString)")
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        // Keep captures and comparison evidence under build for inspection.
        let on = root.appendingPathComponent("on"), off = root.appendingPathComponent("off")
        for (directory, environment) in [(on, "0"), (off, "1")] {
            let result = try RenderCLIHelper.run(
                ["snapshot", "capture", directory.path, "fixture", "--scene", "ocean-drive"],
                environmentOverrides: ["ASCIINE_OCEAN_NO_TRAFFIC": environment])
            try #require(result.status == 0, "\(result.stderr)")
        }
        func manifest(_ directory: URL) throws -> [String: Any] {
            try #require(
                JSONSerialization.jsonObject(with: Data(contentsOf: directory.appendingPathComponent("manifest.json")))
                    as? [String: Any])
        }
        var saved = try manifest(off)
        var frames = try #require(saved["frames"] as? [[String: Any]])
        #expect(frames.count == 6)
        for frame in frames {
            let input = try #require(frame["input"] as? [String: Any])
            #expect(input["trafficEnabled"] as? Bool == true)
        }
        let compare = ["snapshot", "compare", on.path, off.path]
        let identical = try RenderCLIHelper.run(compare + [root.appendingPathComponent("identical").path])
        #expect(identical.status == 0, "\(identical.stderr)")
        for (key, value) in [("different", false as Bool?), ("historical", nil)] {
            for i in frames.indices {
                var input = try #require(frames[i]["input"] as? [String: Any])
                input["trafficEnabled"] = value
                frames[i]["input"] = input
            }
            saved["frames"] = frames
            try JSONSerialization.data(withJSONObject: saved).write(to: off.appendingPathComponent("manifest.json"))
            let result = try RenderCLIHelper.run(compare + [root.appendingPathComponent(key).path])
            #expect(result.status == 2)
            #expect(
                result.stderr.contains(
                    key == "historical" ? "traffic configuration is unknown" : "fixture inputs differ"))
        }
        let inspection = try RenderCLIHelper.run([
            "snapshot", "inspect", off.path, "--backend", "gpu", "--tick", "90", "--owner", "30",
            "--out", root.appendingPathComponent("inspection").path,
        ])
        #expect(inspection.status == 0, "\(inspection.stderr)")
        // Even two historical captures must not silently infer a matching unknown configuration.
        try Data(contentsOf: off.appendingPathComponent("manifest.json")).write(
            to: on.appendingPathComponent("manifest.json"))
        let unknown = try RenderCLIHelper.run(compare + [root.appendingPathComponent("both-historical").path])
        #expect(unknown.status == 2 && unknown.stderr.contains("traffic configuration is unknown"))
    }

    @Test func fullStreetRejectsMissingAndInvalidAssets() throws {
        let binary = try #require(RenderCLIHelper.renderBinary)
        let files = FileManager.default
        let root = try files.url(
            for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: binary, create: true)
        defer { try? files.removeItem(at: root) }
        let staged = root.appendingPathComponent("asciine-render")
        try files.copyItem(at: binary, to: staged)
        let product = binary.deletingLastPathComponent()
        for name in ["Shaders", "OceanDrive"] {
            try files.copyItem(at: product.appendingPathComponent(name), to: root.appendingPathComponent(name))
        }

        let capture = ["--scene", "ocean-drive", "--size", "320x200", "--time-of-day", "00:00"]
        let output = root.appendingPathComponent("capture.png")
        let arguments = capture + ["--out", output.path]
        let complete = try RenderCLIHelper.run(arguments, binary: staged)
        try #require(complete.status == 0, "\(complete.stderr)")
        let promenade = root.appendingPathComponent("OceanDrive/Street/Promenade.json")
        let saved = root.appendingPathComponent("Promenade.json")
        try files.moveItem(at: promenade, to: saved)
        let missing = try RenderCLIHelper.run(arguments, binary: staged)
        #expect(missing.status == 2)
        #expect(missing.stderr.contains("Street/Promenade.json"))
        #expect(missing.stderr.contains("Mesh file is missing"))
        try files.moveItem(at: saved, to: promenade)

        let palm = root.appendingPathComponent("OceanDrive/Vegetation/Palm.json")
        try Data("{}".utf8).write(to: palm, options: .atomic)
        var trace = ["raytrace", "--mode", "cpu", "--out", output.path] + capture
        let invalid = try RenderCLIHelper.run(trace, binary: staged)
        #expect(invalid.status == 2)
        #expect(invalid.stderr.contains("Vegetation/Palm.json") && invalid.stderr.contains("invalid mesh JSON"))
        trace.append("--require-assets")
        let strict = try RenderCLIHelper.run(trace, binary: staged)
        #expect(strict.status == invalid.status && strict.stderr == invalid.stderr)
    }

    @Test func snapshotCaptureRecordsBuildReceiptsAndRejectsStaleReceipts() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent("asciine-snapshot-provenance-\(UUID().uuidString)")
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }
        let source = try #require(RenderCLIHelper.renderBinary)
        let binary = root.appendingPathComponent("asciine-render")
        try files.copyItem(at: source, to: binary)
        try files.copyItem(
            at: source.deletingLastPathComponent().appendingPathComponent("Shaders"),
            to: root.appendingPathComponent("Shaders"))
        // Ocean Drive's normal resource loader needs the same authored runtime assets.
        try files.copyItem(
            at: source.deletingLastPathComponent().appendingPathComponent("OceanDrive"),
            to: root.appendingPathComponent("OceanDrive"))
        let receiptURL = URL(fileURLWithPath: binary.path + ".build.txt")
        // Own the receipt fixture: supported direct SwiftPM builds may have no receipts.
        let fixture = "Synthetic Xcode, Swift and Metal build provenance\n"
        let shaders = try files.contentsOfDirectory(
            at: root.appendingPathComponent("Shaders"), includingPropertiesForKeys: nil
        )
        .filter { $0.pathExtension == "metallib" }
        for artifact in [binary] + shaders {
            let digest = SHA256.hash(data: try Data(contentsOf: artifact)).map { String(format: "%02x", $0) }.joined()
            try (digest + "\n" + fixture).write(
                to: URL(fileURLWithPath: artifact.path + ".build.txt"), atomically: true, encoding: .utf8)
        }

        func capture(_ name: String) throws -> [[String: Any]] {
            let output = root.appendingPathComponent(name)
            let result = try RenderCLIHelper.run(
                ["snapshot", "capture", output.path, "fixture", "--scene", "ocean-drive"], binary: binary)
            try #require(result.status == 0, "\(result.stderr)")
            let manifest = try #require(
                JSONSerialization.jsonObject(with: Data(contentsOf: output.appendingPathComponent("manifest.json")))
                    as? [String: Any])
            #expect(manifest["format"] as? Int == 1)
            return try #require(manifest["buildProvenance"] as? [[String: Any]])
        }

        let recorded = try capture("recorded")
        #expect(recorded.count == 3)
        #expect(recorded.allSatisfy { $0["status"] as? String == "recorded" })
        let executable = try #require(recorded.first { $0["artifact"] as? String == "asciine-render" })
        let receipt = try #require(executable["buildReceipt"] as? String)
        #expect(receipt.hasSuffix(fixture))
        for shader in recorded where (shader["artifact"] as? String)?.hasPrefix("Shaders/") == true {
            #expect((shader["buildReceipt"] as? String)?.hasSuffix(fixture) == true)
        }

        try files.removeItem(at: receiptURL)
        let missing = try #require(try capture("missing").first { $0["artifact"] as? String == "asciine-render" })
        #expect(missing["status"] as? String == "receipt-unavailable")
        #expect(missing["sha256"] as? String == executable["sha256"] as? String)
        #expect(missing["buildReceipt"] == nil)

        try (String(repeating: "0", count: 64) + "\nIncorrect toolchain\n").write(
            to: receiptURL, atomically: true, encoding: .utf8)
        let stale = try #require(try capture("stale").first { $0["artifact"] as? String == "asciine-render" })
        #expect(stale["status"] as? String == "receipt-mismatch")
        #expect(stale["buildReceipt"] == nil)
    }

    @Test func deterministicFixedTimeCapturesAndOptions() throws {
        let files = FileManager.default
        let dir = files.temporaryDirectory.appendingPathComponent("asciine-ocean-cap-\(UUID().uuidString)")
        try files.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: dir) }

        let frame = dir.appendingPathComponent("frame.png")
        let baseArgs = [
            "--scene", "ocean-drive", "--seed", "7", "--scale", "1",
            "--size", "320x200", "--no-hud", "--times", "0", "--out", frame.path,
        ]

        func capture(_ extra: [String] = [], traffic: Bool = true) throws -> Data {
            let result = try RenderCLIHelper.run(
                baseArgs + extra,
                environmentOverrides: ["ASCIINE_OCEAN_NO_TRAFFIC": traffic ? "0" : "1"])
            try #require(result.status == 0, "\(result.stderr)")
            return try Data(contentsOf: frame)
        }

        let midnight = try capture(["--time-of-day", "00:00"])
        #expect(midnight == (try capture(["--time-of-day", "00:00", "--rain-mode", "off"])))
        #expect(midnight != (try capture(["--time-of-day", "12:00"])))
        #expect(midnight != (try capture(["--time-of-day", "00:00", "--rain-mode", "on"])))
        #expect(midnight != (try capture(["--time-of-day", "00:00"], traffic: false)))

        let undersized = try RenderCLIHelper.run(baseArgs + ["--size", "15x16"])
        #expect(undersized.status == 2)
    }
}

@Suite(
    .serialized,
    .enabled(
        if: ProcessInfo.processInfo.environment["ASCIINE_RENDER_BIN"] != nil,
        "Run make check-ocean-assets to enable render CLI tests"))
struct OceanAssetCLITests {
    @Test func strictAssetLoadingAndRealRenderers() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent("asciine-ocean-asset-\(UUID().uuidString)")
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }

        let runtimeDir = RenderCLIHelper.repoRoot.appendingPathComponent("Sources/Asciine/OceanDrive/Assets/Runtime")

        func render(_ path: URL, mode: String, output: URL, extra: [String] = []) throws -> RenderCLIHelper.Result {
            try RenderCLIHelper.run(
                [
                    "raytrace", "--scene", "ocean-drive", "--mode", mode,
                    "--asset", path.path, "--freeze", "--time", "0", "--size", "320x200",
                    "--out", output.appendingPathExtension("png").path,
                    "--diagnostics", output.path,
                ] + extra)
        }

        let asset = root.appendingPathComponent("Triangle.json")
        var document: [String: Any] = [
            "version": 1,
            "kind": "street",
            "vertices": [
                ["position": [0, 0, 0], "normal": [0, 0, 1]],
                ["position": [1, 0, 0], "normal": [0, 0, 1]],
                ["position": [0, 1, 0], "normal": [0, 0, 1]],
            ],
            "triangles": [["indices": [0, 1, 2], "material": 0]],
            "materials": [["finish": 3, "pigment": [1, 0.5, 0.25]]],
            "surfaces": [] as [Any],
        ]
        try JSONSerialization.data(withJSONObject: document).write(to: asset)

        for mode in ["cpu", "raster", "path-tracing"] {
            let output = root.appendingPathComponent(mode)
            let result = try render(asset, mode: mode, output: output)
            try #require(result.status == 0, "\(result.stderr)")
            #expect(result.stdout.contains("Loaded \(asset.path)"), "\(result.stdout)")
            let tags = Set(try RenderCLIHelper.readU32Words(output.appendingPathComponent("tags.u32")))
            #expect(tags == [0, 0x103], "Unexpected tags for \(mode): \(tags)")
        }

        document["triangles"] = [["indices": [0, 1, 100], "material": 0]]
        try JSONSerialization.data(withJSONObject: document).write(to: asset)
        let invalid = try render(asset, mode: "raster", output: root.appendingPathComponent("invalid"))
        #expect(invalid.status != 0 && invalid.stderr.contains("\(asset.path): triangle 0"), "\(invalid.stderr)")

        try files.removeItem(at: asset)
        let missing = try render(asset, mode: "raster", output: root.appendingPathComponent("missing"))
        #expect(missing.status != 0 && missing.stderr.contains(asset.path), "\(missing.stderr)")

        let coupeURL = runtimeDir.appendingPathComponent("Vehicles/Coupe.json")
        var coupe =
            try #require(
                JSONSerialization.jsonObject(with: Data(contentsOf: coupeURL)) as? [String: Any])
        var vehicle = try #require(coupe["vehicle"] as? [String: Any])
        vehicle["front"] = (vehicle["front"] as? Double ?? 0) + 0.01
        coupe["vehicle"] = vehicle
        try JSONSerialization.data(withJSONObject: coupe).write(to: asset)

        let validStandalone = try RenderCLIHelper.run(["validate-ocean-asset", asset.path])
        #expect(validStandalone.status == 0, "\(validStandalone.stderr)")

        let mismatchedBundled = try RenderCLIHelper.run([
            "validate-ocean-asset", asset.path, "--bundled", "Vehicles/Coupe",
        ])
        #expect(
            mismatchedBundled.status != 0
                && mismatchedBundled.stderr.contains("dimensions differ from traffic settings"),
            "\(mismatchedBundled.stderr)")

        for (assetID, expectedMessage) in [("Coupe", "relative to Assets/Runtime"), ("vehicles/Coupe", "exact case")] {
            let result = try RenderCLIHelper.run(["validate-ocean-asset", asset.path, "--bundled", assetID])
            #expect(result.status != 0 && result.stderr.contains(expectedMessage), "\(result.stderr)")
        }

        let palmURL = runtimeDir.appendingPathComponent("Vegetation/Palm.json")
        var palm =
            try #require(JSONSerialization.jsonObject(with: Data(contentsOf: palmURL)) as? [String: Any])
        var palmData = try #require(palm["palm"] as? [String: Any])
        var hinge = try #require(palmData["hinge"] as? [Double])
        hinge[1] += 0.05
        palmData["hinge"] = hinge
        palm["palm"] = palmData
        try JSONSerialization.data(withJSONObject: palm).write(to: asset)
        let badPalm = try RenderCLIHelper.run(["validate-ocean-asset", asset.path])
        #expect(badPalm.status != 0 && badPalm.stderr.contains("must meet at the hinge"), "\(badPalm.stderr)")

        for mode in ["cpu", "raster", "path-tracing"] {
            let output = root.appendingPathComponent("wet-coupe-\(mode)")
            let result = try render(coupeURL, mode: mode, output: output, extra: ["--rain-mode", "on"])
            try #require(result.status == 0, "\(result.stderr)")
            let tags = Set(try RenderCLIHelper.readU32Words(output.appendingPathComponent("tags.u32")))
            #expect(tags.contains(0x102) && tags.contains(where: { ($0 >> 8) >= 96 }), "\(mode): \(tags)")
        }
    }
}

@Suite(
    .serialized,
    .enabled(
        if: ProcessInfo.processInfo.environment["ASCIINE_RENDER_BIN"] != nil,
        "Run make check-raytrace to enable render CLI tests"))
struct RaytraceCaptureCLITests {
    @Test(arguments: ["ggx", "diffuse-ggx"])
    func recordsAcceptedSpheresMaterialsAndKeepsVersionOneReadable(goldMode: String) throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent("asciine-materials-\(UUID().uuidString)")
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }
        let overrides = """
            [
                {"surface":"ground","mode":"diffuse","pigment":[0.8,0.18,0.33]},
                {"surface":"blue","mode":"ggx","pigment":[0.3,0.6,0.9],"roughness":0,"f0":[0.2,0.4,0.6]},
                {"surface":"gold","mode":"\(goldMode)","pigment":[0.8,0.7,0.3],"roughness":0.003,"f0":[0.9,0.2,0.4]}
            ]
            """
        let common = [
            "raytrace", "--scene", "spheres", "--mode", "path-tracing", "--size", "320x200", "--freeze",
            "--samples", "4", "--bounces", "2", "--denoise", "off", "--trace-seed", "19",
        ]
        let authored = root.appendingPathComponent("authored")
        let edited = root.appendingPathComponent("edited")
        for (folder, extra) in [(authored, []), (edited, ["--spheres-materials", overrides])] {
            let result = try RenderCLIHelper.run(
                common + ["--diagnostics", folder.path, "--out", folder.appendingPathExtension("png").path] + extra)
            try #require(result.status == 0, "\(result.stderr)")
        }
        let authoredCapture = try TemporalCapture(folder: authored)
        let editedCapture = try TemporalCapture(folder: edited)
        #expect(authoredCapture.meta.version == 1 && editedCapture.meta.version == 1)
        let authoredManifest =
            try JSONSerialization.jsonObject(
                with: Data(contentsOf: authored.appendingPathComponent("capture.json"))) as? [String: Any]
        #expect(authoredManifest?["spheresMaterials"] == nil && authoredManifest?["spheresLighting"] == nil)
        let editedManifest =
            try JSONSerialization.jsonObject(
                with: Data(contentsOf: edited.appendingPathComponent("capture.json"))) as? [String: Any]
        let materials = try #require(editedManifest?["spheresMaterials"] as? [String: Any])
        let surfaces = try #require(materials["surfaces"] as? [[String: Any]])
        try #require(surfaces.count == 4)
        #expect(materials["revision"] as? Int == 3)
        #expect(surfaces.compactMap { $0["slot"] as? Int } == [0, 1, 2, 3])
        #expect(surfaces.compactMap { $0["surface"] as? String } == ["ground", "coral", "blue", "gold"])
        #expect(surfaces.compactMap { $0["overridden"] as? Bool } == [true, false, true, true])
        #expect(surfaces.compactMap { $0["mode"] as? String } == ["diffuse", "diffuse", "ggx", goldMode])
        #expect((surfaces[0]["pigment"] as? [NSNumber])?.map(\.floatValue) == [0.8, 0.18, 0.33])
        #expect(
            (surfaces[1]["pigment"] as? [NSNumber])?.map(\.floatValue) == [
                Float(241) / 255, Float(119) / 255, Float(77) / 255,
            ])
        #expect((surfaces[2]["effectiveAlpha"] as? NSNumber)?.floatValue == 0)
        #expect((surfaces[3]["roughness"] as? NSNumber)?.floatValue == 0.003)
        #expect((surfaces[3]["pigment"] as? [NSNumber])?.map(\.floatValue) == [0.8, 0.7, 0.3])
        #expect((surfaces[3]["f0"] as? [NSNumber])?.map(\.floatValue) == [0.9, 0.2, 0.4])
        let alpha = try #require(surfaces[3]["effectiveAlpha"] as? NSNumber).floatValue
        #expect(abs(alpha - 0.0001) < 1e-9)

        let tags = try editedCapture.u32Plane("tags.u32")
        #expect(tags == (try authoredCapture.u32Plane("tags.u32")))
        #expect(try editedCapture.u32Plane("material-slots.u32") == authoredCapture.u32Plane("material-slots.u32"))
        let ground = tags.indices.filter { tags[$0] == 0x102 }
        try #require(!ground.isEmpty)
        let editedCells = try editedCapture.rawPlane("cells.rgba8")
        let authoredCells = try authoredCapture.rawPlane("cells.rgba8")
        #expect(
            ground.contains { cell in
                let rgb = cell * 4..<(cell * 4 + 3)
                return editedCells[rgb] != authoredCells[rgb]
            })
        if goldMode == "diffuse-ggx" {
            let pure = root.appendingPathComponent("pure-gold")
            let pureOverrides = overrides.replacingOccurrences(of: "\"diffuse-ggx\"", with: "\"ggx\"")
            let result = try RenderCLIHelper.run(
                common + [
                    "--diagnostics", pure.path, "--out", pure.appendingPathExtension("png").path,
                    "--spheres-materials", pureOverrides,
                ])
            try #require(result.status == 0, "\(result.stderr)")
            let pureCapture = try TemporalCapture(folder: pure)
            #expect(tags == (try pureCapture.u32Plane("tags.u32")))
            let gold = tags.indices.filter { tags[$0] == 0x402 }
            try #require(!gold.isEmpty)
            let mixedRadiance = try editedCapture.rawPlane("raw-attributes.f32")
            let pureRadiance = try pureCapture.rawPlane("raw-attributes.f32")
            #expect(
                gold.contains { cell in
                    let sample = cell * 16..<(cell + 1) * 16
                    return mixedRadiance[sample] != pureRadiance[sample]
                })
        }
    }

    @Test func capturesEffectiveSpheresLightingTogetherWithMaterialOverrides() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent("asciine-lighting-\(UUID().uuidString)")
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }
        let folder = root.appendingPathComponent("capture")
        let result = try RenderCLIHelper.run([
            "raytrace", "--scene", "spheres", "--mode", "path-tracing", "--size", "320x200", "--freeze",
            "--samples", "4", "--bounces", "1", "--denoise", "off", "--trace-seed", "19",
            "--diagnostics", folder.path, "--out", root.appendingPathComponent("frame.png").path,
            "--spheres-materials", #"[{"surface":"ground","mode":"diffuse","pigment":[0.5,0.25,0.2]}]"#,
            "--spheres-lighting",
            #"{"primary":{"azimuth":45,"elevation":90,"color":[0.5,1,0],"intensity":2},"environment":{"enabled":false}}"#,
        ])
        try #require(result.status == 0, "\(result.stderr)")
        let capture = try TemporalCapture(folder: folder)
        let manifest =
            try JSONSerialization.jsonObject(
                with: Data(contentsOf: folder.appendingPathComponent("capture.json"))) as? [String: Any]
        let lighting = try #require(manifest?["spheresLighting"] as? [String: [String: [Double]]])
        #expect(lighting["primary"]?["direction"] == [0, 1, 0])
        let rgb = try #require(lighting["primary"]?["linearRGB"])
        #expect(rgb.count == 3 && abs(rgb[0] - 0.42808228) < 1e-6 && rgb[1] == 2 && rgb[2] == 0)
        #expect(lighting["secondary"]?["direction"] == [0, 1, 0])
        #expect(lighting["secondary"]?["linearRGB"] == [0, 0, 0])
        #expect(lighting["environment"]?["skyLowLinearRGB"] == [0, 0, 0])
        #expect(lighting["environment"]?["skyHighLinearRGB"] == [0, 0, 0])
        #expect(manifest?["spheresMaterials"] != nil && capture.meta.version == 1)
        let tags = try capture.u32Plane("tags.u32")
        let effects = try capture.float4Plane("effects.f32")
        let raw = try capture.float4Plane("raw-attributes.f32")
        let directGround = tags.indices.filter { tags[$0] == 0x102 && effects[$0].x == 0 && effects[$0].w == 0 }
        try #require(directGround.count > 10)
        for cell in directGround {
            let color = raw[cell]
            #expect(abs(color.x * color.w - 0.21404114) < 1e-5)
            #expect(abs(color.y * color.w - 0.5) < 1e-5)
            #expect(color.z == 0)
        }
    }

    @Test func rejectsInvalidSpheresLightingCapturesBeforePublishing() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent("asciine-invalid-lighting-\(UUID().uuidString)")
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }
        let output = root.appendingPathComponent("frame.png")
        let diagnostics = root.appendingPathComponent("diagnostics")
        let valid = #"{"secondary":{"enabled":true}}"#
        let cases: [(String, [String], String)] = [
            ("[]", [], "JSON object"),
            (#"{"primary":{"enabled":true,"enabled":"wrong"}}"#, [], "JSON object"),
            (#"{"primary":{"enabled":true,},}"#, [], "JSON object"),
            (#"{"primary":{"color":[0,1,0,]}}"#, [], "JSON object"),
            ("{}", [], "empty override"),
            (#"{"environment":{"enabled":1}}"#, [], "enabled"),
            (#"{"primary":{"intensity":1e400}}"#, [], "--spheres-lighting"),
            (#"{"primary":{"intensity":-1e-500}}"#, [], "intensity"),
            (#"{"primary":{"elevation":91}}"#, [], "elevation"),
            (#"{"secondary":{"color":[0,true,1]}}"#, [], "color"),
            (#"{"environment":{"skyLow":[0,0,-0.1]}}"#, [], "skyLow"),
            (#"{"primary":{"direction":[0,1,0]}}"#, [], "direction"),
            (valid, ["--spheres-lighting", valid], "Repeated option"),
            (valid, ["--scene", "aquarium"], "requires an offscreen Spheres"),
            (valid, ["--mode", "cpu"], "requires an offscreen Spheres"),
            (valid, ["--window"], "requires an offscreen Spheres"),
        ]
        let common = [
            "raytrace", "--scene", "spheres", "--mode", "path-tracing", "--size", "320x200", "--out", output.path,
        ]
        for (json, extra, message) in cases {
            let result = try RenderCLIHelper.run(
                common + ["--diagnostics", diagnostics.path, "--spheres-lighting", json] + extra)
            #expect(result.status == 2 && result.stderr.contains(message), "\(result.stderr)")
            #expect(!files.fileExists(atPath: output.path) && !files.fileExists(atPath: diagnostics.path))
        }
        let result = try RenderCLIHelper.run(common + ["--spheres-lighting", valid])
        #expect(result.status == 2 && result.stderr.contains("with --diagnostics"))
    }

    @Test func rejectsInvalidSpheresMaterialCapturesBeforePublishing() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent("asciine-invalid-materials-\(UUID().uuidString)")
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }
        let output = root.appendingPathComponent("frame.png")
        let diagnostics = root.appendingPathComponent("diagnostics")
        let valid = #"[{"surface":"ground","mode":"diffuse","pigment":[0.1,0.2,0.3]}]"#
        let combinations: [(String, [String], String)] = [
            ("{", [], "nonempty JSON array"),
            ("[]", [], "nonempty JSON array"),
            (
                #"[{"surface":"ground","mode":"diffuse","m\u006fde":"unknown","pigment":[0,0,0]}]"#,
                [], "nonempty JSON array"
            ),
            (#"[{"surface":"ground","mode":"diffuse","pigment":[0,0,0],},]"#, [], "nonempty JSON array"),
            (#"[{"surface":"unknown","mode":"diffuse","pigment":[0,0,0]}]"#, [], "'unknown'"),
            (#"[{"surface":"ground","mode":"diffuse","pigment":[true,0,0]}]"#, [], "pigment"),
            (#"[{"surface":"ground","mode":"mirror","pigment":[0,0,0],"probability":-1}]"#, [], "probability"),
            (#"[{"surface":"ground","mode":"ggx","pigment":[0,0,0],"roughness":1.1,"f0":[1,1,1]}]"#, [], "roughness"),
            (
                #"[{"surface":"ground","mode":"ggx","pigment":[0,0,0],"roughness":1e-50,"f0":[1,1,1]}]"#,
                [], "Positive roughness is too small"
            ),
            (
                #"[{"surface":"ground","mode":"ggx","pigment":[0,0,0],"roughness":1e-325,"f0":[1,1,1]}]"#, [],
                "roughness"
            ),
            (#"[{"surface":"ground","mode":"ggx","pigment":[0,0,0],"roughness":0.1,"f0":[1,1]}]"#, [], "f0"),
            (
                #"[{"surface":"ground","mode":"diffuse-ggx","pigment":[0.8,0,0],"roughness":0,"f0":[0,0,0],"probability":0}]"#,
                [], "Unexpected field"
            ),
            (
                #"[{"surface":"ground","mode":"diffuse-ggx","pigment":[0.8,0,0],"roughness":0,"f0":[0,true,0]}]"#,
                [], "f0"
            ),
            (#"[{"surface":"ground","mode":"diffuse","pigment":[0,0,0],"probability":0}]"#, [], "Unexpected field"),
            ("[\(valid.dropFirst().dropLast()),\(valid.dropFirst().dropLast())]", [], "repeats surface"),
            (valid, ["--spheres-materials", valid], "Repeated option"),
            (valid, ["--scene", "aquarium"], "requires an offscreen Spheres"),
            (valid, ["--mode", "cpu"], "requires an offscreen Spheres"),
            (valid, ["--window"], "requires an offscreen Spheres"),
            (valid, ["--bounces", "0"], "Invalid value for --bounces"),
            (valid, ["--mis", "off"], "GGX transport requires MIS"),
        ]
        let common = ["raytrace", "--mode", "path-tracing", "--size", "320x200", "--out", output.path]
        for (json, extra, message) in combinations {
            let result = try RenderCLIHelper.run(
                common + ["--diagnostics", diagnostics.path, "--spheres-materials", json] + extra)
            #expect(result.status == 2 && result.stderr.contains(message), "\(result.stderr)")
            #expect(!files.fileExists(atPath: output.path) && !files.fileExists(atPath: diagnostics.path))
        }
        let result = try RenderCLIHelper.run(common + ["--spheres-materials", valid])
        #expect(result.status == 2 && result.stderr.contains("with --diagnostics"))
        #expect(!files.fileExists(atPath: output.path))
    }

    @Test func retryWithAnExistingDiagnosticsDirectoryPreservesTheOverrideCapture() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent("asciine-material-retry-\(UUID().uuidString)")
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }
        let output = root.appendingPathComponent("frame.png")
        let diagnostics = root.appendingPathComponent("diagnostics")
        let arguments = [
            "raytrace", "--mode", "path-tracing", "--size", "320x200", "--freeze", "--denoise", "off",
        ]
        let destinations = ["--out", output.path, "--diagnostics", diagnostics.path]
        let first = try RenderCLIHelper.run(
            arguments + destinations + [
                "--spheres-materials", #"[{"surface":"ground","mode":"diffuse","pigment":[1,0,0]}]"#,
            ])
        try #require(first.status == 0, "\(first.stderr)")
        let capture = try TemporalCapture(folder: diagnostics)
        let paths =
            capture.meta.planes.map { diagnostics.appendingPathComponent($0) }
            + [diagnostics.appendingPathComponent("capture.json"), output]
        let original = try paths.map { try Data(contentsOf: $0) }

        let newEdit = ["--spheres-materials", #"[{"surface":"ground","mode":"diffuse","pigment":[0,1,0]}]"#]
        let retry = try RenderCLIHelper.run(arguments + destinations + newEdit)
        #expect(retry.status == 2 && retry.stderr.contains("Could not create new directory"))
        #expect(try paths.map { try Data(contentsOf: $0) } == original)

        let freshDiagnostics = root.appendingPathComponent("fresh")
        let invalidOutput = ["--out", diagnostics.path, "--diagnostics", freshDiagnostics.path]
        let failed = try RenderCLIHelper.run(arguments + invalidOutput + newEdit)
        #expect(failed.status == 2 && failed.stderr.contains("PNG"))
        #expect(!files.fileExists(atPath: freshDiagnostics.path))
    }

    @Test func reportsFireflyFilterRequestAndEffectiveState() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent("asciine-firefly-\(UUID().uuidString)")
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }
        let common = [
            "raytrace", "--scene", "spheres", "--mode", "path-tracing", "--size", "320x200", "--freeze",
            "--out", root.appendingPathComponent("frame.png").path,
        ]
        for (denoise, requested, effective) in [("off", "on", "inactive(denoise-off)"), ("spatial", "on", "on")] {
            let result = try RenderCLIHelper.run(common + ["--denoise", denoise, "--firefly-filter", requested])
            try #require(result.status == 0, "\(result.stderr)")
            #expect(result.stdout.contains("firefly_filter=true firefly_filter_effective=\(effective)"))
        }
        let retired = try RenderCLIHelper.run([
            "raytrace", "--reflection-history", "--scene", "ocean-drive", "--mode", "path-tracing",
            "--size", "320x200", "--time-of-day", "00:00", "--out", root.appendingPathComponent("retired.png").path,
        ])
        #expect(retired.status == 2 && retired.stderr.contains("Unknown ray tracing option --reflection-history"))
    }

    @Test func offscreenTrialKeepsTheMeasurementStartFixed() throws {
        let arguments = [
            "raytrace", "--benchmark-trial", "--mode", "raster", "--scene", "spheres",
            "--size", "256x160", "--time", "7.25", "--benchmark-observe",
            "--benchmark-warmup", "3", "--benchmark-prewarm-ms", "0",
        ]
        for frames in [1, 4] {
            let result = try RenderCLIHelper.run(arguments + ["--benchmark-frames", String(frames)])
            try #require(result.status == 0, "\(result.stderr)")
            let json = try #require(JSONSerialization.jsonObject(with: Data(result.stdout.utf8)) as? [String: Any])
            let plan = try #require(json["plan"] as? [String: Any])
            let samples = try #require(json["samples"] as? [[String: Double]])
            let timings = try #require(json["timings"] as? [String: Double])
            let durations = try #require(json["durationsMS"] as? [String: Double])
            let observed = try #require(json["lastFrameObservation"] as? [String: Double])
            #expect(json["schemaVersion"] as? Int == 2)
            #expect(json["measurementVersion"] as? Int == 1)
            #expect(json["completedFrames"] as? Int == frames)
            #expect(plan["firstMeasuredFrame"] as? Int == 3)
            #expect(plan["profile"] as? Bool == false)
            #expect(json["stageSamplesMS"] is NSNull)
            #expect(samples.count == frames)
            #expect(samples.allSatisfy { ($0["gpuMS"] ?? 0) > 0 })
            let loopMS = try #require(durations["measurement"])
            #expect(timings["loopMSPerFrame"] == loopMS / Double(frames))
            // Spheres draws from its scene clock. Frame zero uses the initial time,
            // so the single measured draw must consume the scene at 7.30 seconds.
            let sceneSeconds = try #require(observed["sceneSeconds"])
            #expect(abs(sceneSeconds - (7.30 + Double(frames - 1) / 60)) < 0.000_01)
            let start = try #require(observed["gpuStartSeconds"])
            let end = try #require(observed["gpuEndSeconds"])
            let gpuMS = try #require(samples.last?["gpuMS"])
            #expect(abs(gpuMS - (end - start) * 1_000) < 1e-9)
        }
    }

    @Test(arguments: ["cpu", "raster"])
    func trialRejectsRasterCameraZOffset(mode: String) throws {
        let result = try RenderCLIHelper.run([
            "raytrace", "--benchmark-trial", "--mode", mode, "--scene", "spheres", "--camera-z-offset", "1",
        ])
        #expect(result.status != 0 && result.stderr.contains("--camera-z-offset requires path tracing"))
    }

    @Test func trialRecordsEffectiveOceanDriveConfiguration() throws {
        let arguments = [
            "raytrace", "--benchmark-trial", "--mode", "path-tracing", "--scene", "ocean-drive",
            "--size", "240x140", "--time-of-day", "00:00", "--freeze",
            "--benchmark-frames", "1", "--benchmark-warmup", "0", "--benchmark-prewarm-ms", "0",
            "--weather-preset", "heavy-rain", "--cloud-coverage", "0.5", "--moon-phase", "0.25", "--moon-angle", "-90",
            "--wetness", "0.75", "--roughness", "0.25", "--road-glyph", "radiance",
        ]
        let result = try RenderCLIHelper.run(
            arguments + ["--no-wind", "--production-lighting", "--night-sky-fill", "0.5"])
        try #require(result.status == 0, "\(result.stderr)")
        let json = try #require(JSONSerialization.jsonObject(with: Data(result.stdout.utf8)) as? [String: Any])
        let workload = try #require(json["workload"] as? [String: Any])
        let street = try #require(workload["oceanDrive"] as? [String: Any])
        let weather = try #require(street["weatherOverride"] as? [String: Any])
        let trace = try #require(street["trace"] as? [String: Any])
        #expect(street["moonPhaseOverride"] as? Double == 0.25)
        let angle = try #require(street["moonHourAngleOverrideRadians"] as? Double)
        #expect(abs(angle - 3 * .pi / 2) < 1e-6)
        #expect(weather["cloudCoverage"] as? Double == 0.5)
        #expect((weather["rainIntensity"] as? Double ?? 0) > 0.9)
        #expect(trace["wetnessOverride"] as? Double == 0.75)
        #expect(trace["roughness"] as? Double == 0.25)
        #expect(trace["roadGlyph"] as? String == "radiance")
        #expect(trace["wind"] as? Bool == false)
        #expect(trace["visibleRain"] as? Bool == true)
        #expect(trace["frozen"] as? Bool == false)
        #expect(trace["nightSkyFill"] as? Double == 0.5)

        let lamps = try RenderCLIHelper.run(
            arguments + [
                "--cpu-palms", "--street-lamp", "dark", "--street-lamp-intensity", "20",
                "--street-lamp-emission", "lambertian",
            ])
        try #require(lamps.status == 0, "\(lamps.stderr)")
        let lampResult = try #require(JSONSerialization.jsonObject(with: Data(lamps.stdout.utf8)) as? [String: Any])
        let lampWorkload = try #require(lampResult["workload"] as? [String: Any])
        let lampStreet = try #require(lampWorkload["oceanDrive"] as? [String: Any])
        let lampTrace = try #require(lampStreet["trace"] as? [String: Any])
        let diagnostic = try #require(lampTrace["lampDiagnostic"] as? [String: Any])
        #expect(lampTrace["cpuPalms"] as? Bool == true)
        #expect((lampTrace["lampEmission"] as? [String: String])?["kind"] == "lambertian")
        #expect(diagnostic["mode"] as? String == "dark")
        #expect(diagnostic["intensity"] as? Double == 20)
    }

    @Test func trialRecordsEffectiveAquariumConfiguration() throws {
        let result = try RenderCLIHelper.run([
            "raytrace", "--benchmark-trial", "--mode", "path-tracing", "--scene", "aquarium",
            "--size", "240x140", "--time-of-day", "12:00", "--freeze",
            "--benchmark-frames", "1", "--benchmark-warmup", "0", "--benchmark-prewarm-ms", "0",
            "--aquarium-diagnostics", #"{"directional":99,"waterOptics":false}"#,
            "--aquarium-inspection", #"{"exposure":1.5,"clam":0.75,"fill":0.5}"#,
        ])
        try #require(result.status == 0, "\(result.stderr)")
        let json = try #require(JSONSerialization.jsonObject(with: Data(result.stdout.utf8)) as? [String: Any])
        let workload = try #require(json["workload"] as? [String: Any])
        let aquarium = try #require(workload["aquarium"] as? [String: Any])
        let diagnostics = try #require(aquarium["diagnostics"] as? [String: Any])
        let trace = try #require(aquarium["trace"] as? [String: Any])
        #expect(diagnostics["directional"] as? Double == 4)
        #expect(diagnostics["waterOptics"] as? Bool == false)
        #expect(trace["showsTransportBackdrop"] as? Bool == false)
        #expect(trace["exposureOverride"] as? Double == 1.5)
        #expect(trace["fill"] as? Double == 0.5)
        #expect((trace["pigments"] as? [String: Double])?["clam"] == 0.75)
    }

    @Test func trialRejectsWindowAndNondeterministicClock() throws {
        let window = try RenderCLIHelper.run(["raytrace", "--benchmark-trial", "--mode", "raster", "--window"])
        #expect(window.status != 0 && window.stderr.contains("--window"))
        let clock = try RenderCLIHelper.run(["raytrace", "--benchmark-trial", "--mode", "cpu", "--scene", "aquarium"])
        #expect(clock.status != 0 && clock.stderr.contains("fixed or cycle --time-of-day"))
    }

    @Test(arguments: [["--day-at", "2"], ["--rain-at", "2"], ["--sequence-step", "0.1"]])
    func trialRejectsScheduledSequenceOptions(options: [String]) throws {
        let result = try RenderCLIHelper.run(
            [
                "raytrace", "--benchmark-trial", "--scene", "ocean-drive", "--mode", "path-tracing",
                "--time-of-day", "00:00",
            ] + options)
        #expect(result.status != 0 && result.stderr.contains("Scheduled lighting, rain and sequence steps"))
    }

    @Test func canonicalTracingModesCaptureTheirDiagnosticOutputs() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent("asciine-trace-modes-\(UUID().uuidString)")
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }

        for mode in ["visibility", "shadows", "mirror", "path-tracing"] {
            let folder = try capture(root, mode, ["--mode", mode])
            let metadata = try TemporalCapture(folder: folder).meta
            let modeIndex = try #require(metadata.arguments.firstIndex(of: "--mode"))
            #expect(metadata.arguments[modeIndex + 1] == mode)
            #expect(
                files.fileExists(atPath: folder.appendingPathComponent("reflections.png").path) == (mode == "mirror"))
        }

        let invalid = try RenderCLIHelper.run(["raytrace", "--mode", "unknown"])
        #expect(invalid.status != 0)
        #expect(invalid.stderr.contains("Expected --mode cpu|raster|visibility|shadows|mirror|path-tracing."))
    }

    @Test func rejectsRemovedBenchmarkCommands() throws {
        for flag in ["--benchmark", "--benchmark-layer"] {
            let result = try RenderCLIHelper.run(["raytrace", flag])
            #expect(result.status != 0 && result.stderr.contains(flag))
        }
    }

    @Test func rejectsAmbiguousCameraBenchmarkConfigurations() throws {
        for extra in [
            [], ["--benchmark-trial"], ["--benchmark-trial", "--freeze", "--camera-z-offset", "1"],
            ["--benchmark-trial", "--freeze", "--motion-stress", "camera"],
        ] {
            let result = try RenderCLIHelper.run(["raytrace", "--camera-motion", "translation"] + extra)
            #expect(result.status != 0 && result.stderr.contains("--camera-motion requires"))
        }
        let result = try RenderCLIHelper.run(["raytrace", "--camera-motion", "unknown"])
        #expect(result.status != 0 && result.stderr.contains("Expected --camera-motion"))
    }

    @Test func colorAuditReproducesClippingAndBoundsCandidateReplay() throws {
        let malformed = try RenderCLIHelper.run(["raytrace", "color-audit", "aquarium"])
        #expect(malformed.status != 0)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(
            "asciine-color-audit-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let result = try RenderCLIHelper.run(["raytrace", "color-audit", folder.path])
        try #require(result.status == 0, "\(result.stderr)")
        let rows = try #require(
            JSONSerialization.jsonObject(with: Data(contentsOf: folder.appendingPathComponent("measurements.json")))
                as? [[String: Any]])
        let bright = try #require(rows.first { $0["name"] as? String == "neutral-16.0-lines" })
        let surfaces = try #require(bright["samples"] as? [[String: Any]])
        let stored = try #require(surfaces[0]["stored_glyph_linear"] as? [Double])
        #expect(stored[0] == 1 && stored[1] == 1)
        let candidates = try #require(bright["replays"] as? [[String: Any]])
        let bounded = try #require(candidates.first { $0["mode"] as? String == "bounded-peak" })
        let candidateSamples = try #require(bounded["samples"] as? [[String: Any]])
        let mapped = try #require(candidateSamples[0]["mapped_linear"] as? [Double])
        #expect(mapped[0] < 1 && mapped[0] > 0.9)
        #expect(abs(mapped[1] / mapped[0] - 0.25) < 0.005)
        let integratedFolder = folder.appendingPathComponent("integrated")
        let integratedResult = try RenderCLIHelper.run([
            "raytrace", "color-audit", integratedFolder.path, "--output-transform", "bounded-peak",
        ])
        try #require(integratedResult.status == 0, "\(integratedResult.stderr)")
        let integratedRows = try #require(
            JSONSerialization.jsonObject(
                with: Data(contentsOf: integratedFolder.appendingPathComponent("measurements.json")))
                as? [[String: Any]])
        let integratedBright = try #require(integratedRows.first { $0["name"] as? String == "neutral-16.0-lines" })
        let integratedSamples = try #require(integratedBright["samples"] as? [[String: Any]])
        let integratedRGB = try #require(integratedSamples[0]["stored_glyph_linear"] as? [Double])
        #expect(integratedRGB == mapped)
        let legacyRaw = try #require(surfaces[0]["raw_surface"] as? [Double])
        #expect(integratedSamples[0]["raw_surface"] as? [Double] == legacyRaw)
    }

    @Test func rejectsOutputTransformsOutsideTransportResolve() throws {
        for mode in ["cpu", "raster", "visibility", "shadows", "mirror"] {
            let result = try RenderCLIHelper.run([
                "raytrace", "--scene", "aquarium", "--mode", mode,
                "--output-transform", "bounded-peak",
            ])
            #expect(result.status != 0 && result.stderr.contains("--output-transform requires path tracing"))
        }
    }

    @Test func rejectsInvalidAquariumProbeInputs() throws {
        for payload in ["[]", "{\"unknown\":1}", "{\"scattering\":-1}", "{\"exposure\":0}"] {
            let result = try RenderCLIHelper.run([
                "raytrace", "--scene", "aquarium", "--mode", "path-tracing", "--aquarium-inspection", payload,
            ])
            #expect(result.status != 0)
        }
        let result = try RenderCLIHelper.run([
            "raytrace", "--scene", "spheres", "--mode", "path-tracing", "--aquarium-inspection", "{}",
        ])
        #expect(result.status != 0)
        #expect(result.stderr.contains("requires Aquarium path tracing"))
    }

    @Test func aquariumProducesTraceCoverageAndAnimatedFish() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent("asciine-reef-trace-\(UUID().uuidString)")
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }

        let sequence = try capture(
            root, "reef",
            [
                "--scene", "aquarium", "--mode", "path-tracing", "--samples", "4", "--temporal", "bounded", "--time",
                "7.25",
                "--sequence", "8",
            ],
            freeze: false)
        func frame(_ number: Int) throws -> TemporalCapture {
            try TemporalCapture(folder: URL(fileURLWithPath: sequence.path + String(format: "-%04d", number)))
        }
        let first = try frame(0).u32Plane("tags.u32")
        let lastFrame = try frame(7)
        let last = try lastFrame.u32Plane("tags.u32")
        let owners = Set(first.map { $0 >> 8 })
        #expect(Set<UInt32>([1, 4, 5, 6, 7, 8, 9]).isSubset(of: owners))
        #expect(owners.contains { (20..<100).contains($0) })
        #expect(owners.contains { $0 >= 100 })
        #expect(zip(first, last).contains { before, after in before >> 8 == 1 && after >> 8 != 1 })
        let events = try lastFrame.events()
        #expect(
            zip(last, events).contains { tag, event in
                tag >> 8 == 1 && event == TemporalEvent(reason: 0, outcome: .accepted)
            })
    }

    @Test func deterministicSpheresAndOceanDriveCaptures() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent("asciine-rt-cap-\(UUID().uuidString)")
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }

        let s1 = try capture(root, "spheres-1", ["--mode", "path-tracing", "--samples", "4"])
        let s2 = try capture(root, "spheres-2", ["--mode", "path-tracing", "--samples", "4"])
        let sLegacy = try capture(
            root, "spheres-legacy", ["--mode", "path-tracing", "--samples", "4", "--output-transform", "legacy"])
        let s3 = try capture(root, "spheres-3", ["--mode", "path-tracing", "--samples", "4", "--seed", "8"])
        for file in ["tags.u32", "raw-attributes.f32", "cells.rgba8"] {
            #expect(
                try Data(contentsOf: s1.appendingPathComponent(file))
                    == Data(contentsOf: s2.appendingPathComponent(file)))
            #expect(
                try Data(contentsOf: s1.appendingPathComponent(file))
                    == Data(contentsOf: sLegacy.appendingPathComponent(file)))
        }
        #expect(
            try Data(contentsOf: s1.appendingPathComponent("raw-attributes.f32"))
                != Data(contentsOf: s3.appendingPathComponent("raw-attributes.f32")))
        #expect(
            try Data(contentsOf: s1.appendingPathComponent("attributes.f32"))
                != Data(contentsOf: s1.appendingPathComponent("raw-attributes.f32")))
        #expect(
            try Data(contentsOf: s1.appendingPathComponent("tags.u32"))
                == Data(contentsOf: s3.appendingPathComponent("tags.u32")))

        let referenceOptions = ["--mode", "path-tracing", "--denoise", "off", "--trace-seed", "271828"]
        let single = try capture(root, "reference-single", referenceOptions + ["--samples", "16"])
        let sequence = try capture(
            root,
            "reference-sequence", referenceOptions + ["--samples", "4", "--reference-spp", "16", "--sequence", "2"])
        let first = URL(fileURLWithPath: sequence.path + "-0000")
        let second = URL(fileURLWithPath: sequence.path + "-0001")
        let raw = "raw-attributes.f32"
        #expect(
            try Data(contentsOf: first.appendingPathComponent("tags.u32"))
                == Data(contentsOf: s1.appendingPathComponent("tags.u32")))
        let batched = try Data(contentsOf: first.appendingPathComponent(raw))
        let unbatched = try Data(contentsOf: single.appendingPathComponent(raw))
        #expect(batched == (try Data(contentsOf: second.appendingPathComponent(raw))))
        #expect(batched.count == unbatched.count)
        let batchedFloats = try RenderCLIHelper.readFloats(first.appendingPathComponent(raw))
        let unbatchedFloats = try RenderCLIHelper.readFloats(single.appendingPathComponent(raw))
        #expect(zip(batchedFloats, unbatchedFloats).allSatisfy { RenderCLIHelper.isClose($0, $1) })

        let temporal = try capture(
            root,
            "temporal", referenceOptions + ["--samples", "4", "--temporal", "bounded", "--sequence", "4"])
        let temporalFirst = URL(fileURLWithPath: temporal.path + "-0000")
        let temporalLast = URL(fileURLWithPath: temporal.path + "-0003")
        let temporalLastFloats = try RenderCLIHelper.readFloats(temporalLast.appendingPathComponent(raw))
        #expect(zip(temporalLastFloats, unbatchedFloats).allSatisfy { RenderCLIHelper.isClose($0, $1) })
        #expect(
            try Data(contentsOf: temporalFirst.appendingPathComponent("fresh-radiance.f32"))
                != Data(contentsOf: temporalLast.appendingPathComponent("fresh-radiance.f32")))
        let stats = try TemporalCapture(folder: temporalLast).temporalLayers().stats
        let active = stats.filter { $0.effectivePaths > 0 }
        #expect(
            !active.isEmpty
                && active.allSatisfy {
                    $0.age == 4 && abs($0.effectivePaths - 16) <= 1e-6 * 16 && $0.priorWeight == 0.75
                })

        for spp in [1, 2, 4] {
            let fixedOptions = referenceOptions + ["--samples", String(spp), "--sequence", "4"]
            let fixed = try capture(root, "fixed-\(spp)", fixedOptions)
            let combined = try capture(root, "combined-\(spp)", fixedOptions + ["--temporal", "bounded"])
            let control = try capture(root, "fresh-\(spp)", fixedOptions + ["--temporal", "bounded", "--fresh-only"])
            for frame in 0..<4 {
                let suffix = String(format: "-%04d", frame)
                let fixedFrame = URL(fileURLWithPath: fixed.path + suffix)
                let mixedFrame = URL(fileURLWithPath: combined.path + suffix)
                let controlFrame = URL(fileURLWithPath: control.path + suffix)
                #expect(
                    try Data(contentsOf: mixedFrame.appendingPathComponent("fresh-radiance.f32"))
                        == Data(contentsOf: controlFrame.appendingPathComponent("fresh-radiance.f32")))
                #expect(
                    try Data(contentsOf: controlFrame.appendingPathComponent("temporal-radiance.f32"))
                        == Data(contentsOf: controlFrame.appendingPathComponent("fresh-radiance.f32")))
                #expect(
                    try Data(contentsOf: fixedFrame.appendingPathComponent(raw))
                        == Data(contentsOf: controlFrame.appendingPathComponent(raw)))
            }
        }

        for incompatible in [
            ["--samples", "8"], ["--accumulate", "8"], ["--reference-spp", "16", "--trace-seed", "7"],
        ] {
            let result = try RenderCLIHelper.run(
                ["raytrace", "--mode", "path-tracing", "--denoise", "off", "--temporal", "bounded"] + incompatible)
            #expect(result.status != 0 && result.stderr.contains("Bounded temporal accumulation requires"))
        }

        let cutArgs = ["--mode", "path-tracing", "--samples", "2", "--motion-stress", "cut", "--sequence", "13"]
        let cutControl = try capture(root, "cut-off", cutArgs, freeze: false)
        let cutFresh = try capture(
            root, "cut-fresh", cutArgs + ["--temporal", "bounded", "--fresh-only"], freeze: false)
        let cutFrame = URL(fileURLWithPath: cutFresh.path + "-0012")
        let controlFrame = URL(fileURLWithPath: cutControl.path + "-0012")
        #expect(
            try Data(contentsOf: cutFrame.appendingPathComponent(raw))
                == Data(contentsOf: controlFrame.appendingPathComponent(raw)))
        let cut = try TemporalCapture(folder: cutFrame)
        #expect(
            Set(try cut.events()) == [
                TemporalEvent(reason: 11, outcome: nil),
                TemporalEvent(reason: 2, outcome: .rejected),
            ])
        #expect(cut.meta.frame == 12 && cut.meta.samples == 2 && cut.meta.freshOnly)

        let montage = root.appendingPathComponent("montage")
        let montageRun = try RenderCLIHelper.run(["temporal", "montage", cutFrame.path, montage.path])
        try #require(montageRun.status == 0, "\(montageRun.stderr)")
        #expect(files.fileExists(atPath: montage.appendingPathComponent("index.html").path))
        let montagePNGs = try files.contentsOfDirectory(at: montage, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "png" }
        #expect(montagePNGs.count == 9)

        let deform = try capture(
            root,
            "deform",
            [
                "--scene", "ocean-drive", "--require-assets", "--mode", "path-tracing",
                "--samples", "2", "--sequence", "2", "--temporal", "bounded",
                "--rain-mode", "on", "--visible-rain",
            ], freeze: false)
        let deformFrame = URL(fileURLWithPath: deform.path + "-0001")
        let deformCapture = try TemporalCapture(folder: deformFrame)
        let palmEvents = zip(try deformCapture.events(), try deformCapture.u32Plane("tags.u32"))
            .compactMap { event, tag in
                tag & 255 == 9 ? event : nil
            }
        #expect(palmEvents.contains(TemporalEvent(reason: 0, outcome: .accepted)))

        let commonOcean = ["--scene", "ocean-drive", "--require-assets", "--time-of-day", "12:00", "--time", "7.25"]
        let raster = try capture(root, "raster", commonOcean + ["--mode", "raster"])
        let traced = try capture(root, "traced", commonOcean + ["--mode", "visibility"])
        let palms = try capture(root, "cpu-palms", commonOcean + ["--mode", "visibility", "--cpu-palms"])
        let rTags = try RenderCLIHelper.readU32Words(raster.appendingPathComponent("tags.u32"))
        let tTags = try RenderCLIHelper.readU32Words(traced.appendingPathComponent("tags.u32"))
        let pTags = try RenderCLIHelper.readU32Words(palms.appendingPathComponent("tags.u32"))
        #expect(rTags.count == 192 * 60 && tTags.count == 192 * 60 && pTags.count == 192 * 60)
        #expect(zip(rTags, tTags).filter { $0 != $1 }.count <= 10)
        #expect(zip(pTags, tTags).filter { $0 != $1 }.count <= 2)

        let step = try capture(
            root,
            "lighting-step",
            [
                "--scene", "ocean-drive", "--mode", "path-tracing", "--samples", "4",
                "--time-of-day", "00:00", "--day-at", "2", "--temporal", "bounded", "--sequence", "3",
            ])
        let beforeStep = try TemporalCapture(folder: URL(fileURLWithPath: step.path + "-0001")).events()
        let afterStep = try TemporalCapture(folder: URL(fileURLWithPath: step.path + "-0002")).events()
        #expect(beforeStep.contains(TemporalEvent(reason: 0, outcome: .accepted)))
        let allowedAfter: Set<TemporalEvent> = [
            TemporalEvent(reason: 11, outcome: nil),
            TemporalEvent(reason: 1, outcome: .rejected),
        ]
        #expect(afterStep.allSatisfy { allowedAfter.contains($0) })

        let rainCommon = [
            "--scene", "ocean-drive", "--require-assets", "--mode", "path-tracing", "--rain-mode", "on",
            "--time", "1.17", "--samples", "4",
        ]
        let dryOverlay = try capture(root, "hidden-rain", rainCommon)
        let legacyOverlay = try capture(root, "legacy-rain", rainCommon + ["--output-transform", "legacy"])
        for file in ["tags.u32", "raw-attributes.f32", "cells.rgba8"] {
            #expect(
                try Data(contentsOf: dryOverlay.appendingPathComponent(file))
                    == Data(contentsOf: legacyOverlay.appendingPathComponent(file)))
        }
        let wetOverlay = try capture(root, "visible-rain", rainCommon + ["--visible-rain"])
        let styledOverlay = try capture(
            root, "styled-rain", rainCommon + ["--visible-rain", "--glyph-style", "blocks"])
        for file in ["tags.u32", "effects.f32", "attributes.f32", "raw-attributes.f32"] {
            let dryData = try Data(contentsOf: dryOverlay.appendingPathComponent(file))
            let wetData = try Data(contentsOf: wetOverlay.appendingPathComponent(file))
            let styledData = try Data(contentsOf: styledOverlay.appendingPathComponent(file))
            #expect(dryData == wetData)
            #expect(styledData == wetData)
        }
        let dryCells = try Data(contentsOf: dryOverlay.appendingPathComponent("cells.rgba8"))
        let wetCells = try Data(contentsOf: wetOverlay.appendingPathComponent("cells.rgba8"))
        let rainTags = try RenderCLIHelper.readU32Words(wetOverlay.appendingPathComponent("tags.u32"))
        var changed: [Int] = []
        for i in 0..<rainTags.count {
            let start = i * 4
            if dryCells[start..<(start + 4)] != wetCells[start..<(start + 4)] {
                changed.append(i)
            }
        }
        #expect(
            changed.allSatisfy {
                let mat = rainTags[$0] & 255; return mat != 5 && mat != 6
            })
        let rainGlyphs: Set<UInt8> = [UInt8(ascii: "|") - 32, UInt8(ascii: "/") - 32, UInt8(ascii: "\\") - 32]
        #expect(
            changed.contains { i in
                let mat = rainTags[i] & 255
                return mat != 0 && mat != 2 && rainGlyphs.contains(wetCells[i * 4 + 3])
            })
        let splashGlyph = UInt8(ascii: "'") - 32
        let splashes = changed.filter { wetCells[$0 * 4 + 3] == splashGlyph }
        #expect(!splashes.isEmpty && splashes.allSatisfy { (rainTags[$0] & 255) == 2 })

        var expectedStyled = wetCells
        for i in changed {
            expectedStyled[i * 4 + 3] |= 128
        }
        #expect(try Data(contentsOf: styledOverlay.appendingPathComponent("cells.rgba8")) == expectedStyled)
        let wetRaw = try RenderCLIHelper.readFloats(wetOverlay.appendingPathComponent("raw-attributes.f32"))
        #expect(wetRaw.allSatisfy { $0.isFinite && $0 >= 0 })

        try checkStreetLamp(in: root)
        try checkProductionLighting(in: root)
        try checkProgressiveSequence(in: root)

        let soak = try RenderCLIHelper.run(
            [
                "raytrace", "--scene", "ocean-drive", "--require-assets", "--mode", "shadows",
                "--size", "320x200", "--time", "28", "--rain-mode", "on", "--soak", "16",
            ], environmentOverrides: ["ASCIINE_OCEAN_NO_TRAFFIC": "1"])
        try #require(soak.status == 0, "\(soak.stderr)")
        #expect(soak.stdout.contains("frame=16 instances=11 refits=16 rebuilds=0 mesh_refits=16"), "\(soak.stdout)")
    }

    private func checkStreetLamp(in root: URL) throws {
        for profile in ["35,typo,2,0", "35,,2,0", "35,2", "80,2,0", "35,2,-1"] {
            let rejected = try RenderCLIHelper.run([
                "raytrace", "--scene", "ocean-drive", "--mode", "path-tracing", "--street-lamp-emission", profile,
            ])
            #expect(rejected.status != 0)
        }
        let common = [
            "--scene", "ocean-drive", "--mode", "path-tracing", "--street-lamp-close",
            "--time-of-day", "00:00", "--time", "8.6", "--wetness", "0",
            "--denoise", "off", "--samples", "64", "--accumulate", "256",
        ]
        let off = try capture(root, "lamp-off", common)
        let explicitOff = try capture(root, "lamp-explicit-off", common + ["--street-lamp", "off"])
        for file in ["tags.u32", "raw-attributes.f32", "cells.rgba8"] {
            #expect(
                try Data(contentsOf: off.appendingPathComponent(file))
                    == Data(contentsOf: explicitOff.appendingPathComponent(file)))
        }
        let zero = try capture(root, "lamp-zero", common + ["--street-lamp", "area", "--street-lamp-intensity", "0"])
        let lit = try capture(root, "lamp-lit", common + ["--street-lamp", "area"])
        let asymmetric = try capture(
            root, "lamp-asymmetric",
            common + [
                "--street-lamp", "area", "--street-lamp-emission", "20,2,10",
            ])
        #expect(
            try Data(contentsOf: lit.appendingPathComponent("raw-attributes.f32"))
                == Data(contentsOf: asymmetric.appendingPathComponent("raw-attributes.f32")))
        let tags = try RenderCLIHelper.readU32Words(zero.appendingPathComponent("tags.u32"))
        #expect(try tags == RenderCLIHelper.readU32Words(lit.appendingPathComponent("tags.u32")))
        let offTags = try RenderCLIHelper.readU32Words(off.appendingPathComponent("tags.u32"))
        #expect(!offTags.contains { ($0 >> 8) == 60 })
        let darkPixels = try RenderCLIHelper.readFloats(zero.appendingPathComponent("raw-attributes.f32"))
        let litPixels = try RenderCLIHelper.readFloats(lit.appendingPathComponent("raw-attributes.f32"))
        try #require(darkPixels.count == tags.count * 4 && litPixels.count == darkPixels.count)
        let surfaces: [(UInt32, Float)] = [(0x102, 0.02), (0x3c0b, 10)]
        for (surface, threshold) in surfaces {
            #expect(
                tags.indices.contains { index in
                    let start = index * 4
                    let before = darkPixels[start] * darkPixels[start + 3]
                    let after = litPixels[start] * litPixels[start + 3]
                    return tags[index] == surface && after - before > threshold
                }, "Missing lamp radiance on surface \(String(surface, radix: 16))")
        }
        let invalid = try RenderCLIHelper.run([
            "raytrace", "--scene", "ocean-drive", "--mode", "raster", "--street-lamp", "area",
        ])
        #expect(invalid.status != 0 && invalid.stderr.contains("full Ocean Drive scene in path tracing"))
    }

    private func checkProductionLighting(in root: URL) throws {
        let common = [
            "--scene", "ocean-drive", "--mode", "path-tracing", "--production-lighting",
            "--time-of-day", "00:00", "--seed", "7", "--samples", "4",
        ]
        let fixed = common + ["--time", "7.25"]
        let baseline = try capture(root, "production-lighting", fixed)
        let alternate = try capture(root, "production-lighting-seed", fixed + ["--sample-seed", "17"])
        let tags = try RenderCLIHelper.readU32Words(baseline.appendingPathComponent("tags.u32"))
        let parkLamps: Set<UInt32> = [72, 74, 76, 78, 80]
        let hotelLamps: Set<UInt32> = [73, 75, 77, 79]
        let owners = Set(tags.map { $0 >> 8 })
        #expect(!parkLamps.isDisjoint(with: owners) && !hotelLamps.isDisjoint(with: owners))
        #expect(try tags == RenderCLIHelper.readU32Words(alternate.appendingPathComponent("tags.u32")))
        #expect(
            try Data(contentsOf: baseline.appendingPathComponent("raw-attributes.f32"))
                != Data(contentsOf: alternate.appendingPathComponent("raw-attributes.f32")))

        let series = try capture(
            root, "production-lighting-rain",
            common + ["--time", "1.17", "--rain-mode", "on", "--temporal", "bounded", "--sequence", "2"])
        let rain = URL(fileURLWithPath: series.path + "-0001")
        let events = try TemporalCapture(folder: rain).events()
        #expect(events.contains(TemporalEvent(reason: 0, outcome: .accepted)))
        let rainTags = try RenderCLIHelper.readU32Words(rain.appendingPathComponent("tags.u32"))
        let rainOwners = Set(rainTags.map { $0 >> 8 })
        #expect(!parkLamps.isDisjoint(with: rainOwners) && !hotelLamps.isDisjoint(with: rainOwners))
        #expect(rainOwners.contains { $0 >= 96 })
        let cells = try Data(contentsOf: rain.appendingPathComponent("cells.rgba8"))
        try #require(cells.count == rainTags.count * 4)
        #expect(
            rainTags.indices.contains { index in
                rainTags[index] & 255 == 2 && cells[index * 4 + 3] == UInt8(ascii: "'") - 32
            }, "Headlight splashes must remain visible with production area sampling")
    }

    private func checkProgressiveSequence(in root: URL) throws {
        let common = ["--mode", "path-tracing", "--samples", "4", "--sequence", "3", "--denoise", "off"]
        let fixed = try capture(root, "static", common)
        let fixedHistory = try capture(root, "static-history", common + ["--progressive"])
        let camera = try capture(root, "camera", common + ["--motion-stress", "camera"], freeze: false)
        let cameraHistory = try capture(
            root, "camera-history", common + ["--motion-stress", "camera", "--progressive"], freeze: false)

        func raw(_ folder: URL, _ frame: Int) throws -> Data {
            try Data(contentsOf: URL(fileURLWithPath: folder.path + String(format: "-%04d/raw-attributes.f32", frame)))
        }

        #expect(try raw(fixed, 0) == raw(fixedHistory, 0))
        #expect(try raw(fixed, 1) != raw(fixedHistory, 1), "A fixed scene should retain its history")
        for index in 0..<3 {
            #expect(
                try raw(camera, index) == raw(cameraHistory, index), "Camera motion must invalidate radiance history")
        }
    }

    private func capture(_ root: URL, _ name: String, _ options: [String], freeze: Bool = true) throws -> URL {
        let diagnostics = root.appendingPathComponent(name)
        var args = ["raytrace", "--size", "960x600"]
        if freeze { args.append("--freeze") }
        args +=
            [
                "--out", root.appendingPathComponent(name + ".png").path,
                "--diagnostics", diagnostics.path,
            ] + options
        if !options.contains("--time-of-day"), let scene = options.firstIndex(of: "--scene").map({ options[$0 + 1] }),
            ["aquarium", "ocean-drive"].contains(scene)
        {
            args += ["--time-of-day", scene == "aquarium" ? "12:00" : "00:00"]
        }
        let result = try RenderCLIHelper.run(args)
        try #require(result.status == 0, "\(result.stderr)")
        return diagnostics
    }
}
