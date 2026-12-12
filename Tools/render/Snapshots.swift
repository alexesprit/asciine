import AsciineRenderToolSupport
import CryptoKit
import Foundation
import Metal
@testable import AsciineEngine

struct SnapshotManifest: Codable {
    let format: Int
    let revision: String
    let system: String
    let device: String
    let frames: [SnapshotFrame]
    // Absent in older format-1 captures. Provenance is diagnostic, not a comparison input.
    let buildProvenance: [SnapshotArtifactProvenance]?
}

/// Build receipts follow the benchmark convention: their first token is the artifact's SHA-256.
/// A missing or stale receipt never borrows versions from the capture-time toolchain.
struct SnapshotArtifactProvenance: Codable {
    let artifact: String
    let sha256: String?
    let status: String
    let buildReceipt: String?

    static func read(_ url: URL, artifact: String) -> Self {
        guard let data = try? Data(contentsOf: url) else {
            return Self(artifact: artifact, sha256: nil, status: "artifact-unavailable", buildReceipt: nil)
        }
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard let receipt = try? String(contentsOfFile: url.path + ".build.txt", encoding: .utf8) else {
            return Self(artifact: artifact, sha256: digest, status: "receipt-unavailable", buildReceipt: nil)
        }
        guard receipt.split(whereSeparator: \.isWhitespace).first == Substring(digest) else {
            return Self(artifact: artifact, sha256: digest, status: "receipt-mismatch", buildReceipt: nil)
        }
        return Self(artifact: artifact, sha256: digest, status: "recorded", buildReceipt: receipt)
    }
}

struct SnapshotFrame: Codable {
    struct Input: Codable, Equatable {
        let backend, preset: String
        let seed: UInt64
        let tick, ticksPerSecond, width, height, cols, rows, cellWidth, cellHeight: Int
        let scale, lowest: Float  // Format 1 records the historical minimum swim height.
        let denser: Bool
        let timeOfDay: String?
        let trafficEnabled: Bool?

        var name: String { "\(backend)-\(preset)-\(tick)" }
    }

    let input: Input
    // Position, right, up, forward, focal length, aspect, and optical center.
    let camera: [Float]
}

func snapshotError(_ message: String) -> NSError {
    NSError(domain: "AsciineSnapshots", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
}

func newSnapshotDirectory(_ path: String) throws -> URL {
    let url = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
    // Exclusive creation also protects reference directories when paths alias through symlinks.
    guard mkdir(url.path, 0o755) == 0 else {
        let reason = String(cString: strerror(errno))
        throw snapshotError("Could not create new directory \(url.path) (\(reason)).")
    }
    return url
}

func writeSnapshotJSON<T: Encodable>(_ value: T, to url: URL) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    try encoder.encode(value).write(to: url, options: .atomic)
}

func readSnapshotManifest(_ directory: URL) throws -> SnapshotManifest {
    let path = directory.appendingPathComponent("manifest.json")
    let value: SnapshotManifest
    do {
        value = try JSONDecoder().decode(SnapshotManifest.self, from: Data(contentsOf: path))
    } catch {
        throw snapshotError(
            "Cannot read snapshot manifest at \(path.path): \(error.localizedDescription) "
                + "Supply a complete capture directory; see docs/visual-regression.md.")
    }
    guard value.format == 1 else {
        throw snapshotError(
            "Unsupported snapshot format \(value.format) at \(path.path); this tool reads format 1. "
                + "Use a compatible tool to inspect it. Do not overwrite an approved reference.")
    }
    let inputs = value.frames.map(\.input)
    guard !inputs.isEmpty, Set(inputs.map(\.name)).count == inputs.count,
        inputs.allSatisfy({ input in
            [input.width, input.height, input.cols, input.rows].allSatisfy { (1...8192).contains($0) }
                && input.name.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }
        }), value.frames.allSatisfy({ $0.camera.count == 16 })
    else {
        throw snapshotError("Invalid snapshot manifest at \(directory.path).")
    }
    return value
}

func readSnapshotStages(_ directory: URL, _ name: String, expected: Int) throws -> Data {
    let url = directory.appendingPathComponent(name + ".stages.zlib")
    let raw = try (Data(contentsOf: url) as NSData).decompressed(using: .zlib)
    guard raw.count == expected else { throw snapshotError("Unexpected stage data size at \(url.path).") }
    return raw as Data
}

func runSnapshots(_ args: [String]) throws -> Int32 {
    if args.first == "inspect" {
        try inspectSnapshot(Array(args.dropFirst()))
        return 0
    }
    if args.first == "capture", args.count >= 3 {
        var choice = SceneChoice.aquarium
        var clock: SceneClock?
        var flags = args.dropFirst(3)
        while let key = flags.popFirst() {
            guard let value = flags.popFirst() else { throw snapshotError("Missing value for \(key).") }
            switch key {
            case "--scene":
                guard let scene = SceneChoice(rawValue: value) else {
                    throw snapshotError("Expected --scene aquarium|spheres|ocean-drive.")
                }
                choice = scene
            case "--time-of-day":
                guard let selected = SceneClock(argument: value), selected != .local else {
                    throw snapshotError("Expected --time-of-day HH:MM or cycle for deterministic snapshots.")
                }
                clock = selected
            default:
                throw snapshotError("Unknown snapshot option \(key).")
            }
        }
        guard clock == nil || choice.supportsTimeOfDay else {
            throw snapshotError("--time-of-day requires an Aquarium or Ocean Drive snapshot.")
        }
        let options = SceneOptions(clock: clock ?? .fixed(choice == .aquarium ? 43_200 : 0))
        let device = try requireOffscreenMetalDevice()
        let queue = try requireOffscreenMetalQueue(device)
        let directory = try newSnapshotDirectory(args[1])
        try captureSnapshots(in: directory, revision: args[2], choice: choice, options: options, queue: queue)
        return 0
    }
    if args.count == 4, args[0] == "compare" {
        let reference = URL(fileURLWithPath: args[1], isDirectory: true)
        let candidate = URL(fileURLWithPath: args[2], isDirectory: true)
        let report = try newSnapshotDirectory(args[3])
        do {
            return try compareSnapshots(reference: reference, candidate: candidate, report: report) ? 0 : 1
        } catch {
            struct ComparisonError: Encodable {
                let passed = false
                let error: String
            }
            try writeSnapshotJSON(
                ComparisonError(error: error.localizedDescription),
                to: report.appendingPathComponent("report.json"))
            throw error
        }
    }
    throw snapshotError(
        """
        Usage
          asciine-render snapshot capture NEW_DIRECTORY REVISION [--scene aquarium|spheres|ocean-drive] [--time-of-day HH:MM|cycle]
          asciine-render snapshot compare REFERENCE CANDIDATE NEW_REPORT_DIRECTORY
          \(snapshotInspectUsage)
        """)
}

private func captureSnapshots(
    in directory: URL, revision: String, choice: SceneChoice, options: SceneOptions, queue: MTLCommandQueue
) throws {
    let device = queue.device
    let seed: UInt64 = 2_770_075_649
    let width = 960, height = 600, cols = 192, rows = 60
    let scale: Float = 1
    let ticksPerSecond = 60
    // Existing Ocean Drive fixtures without a clock use midnight.
    let timeOfDay =
        choice == .aquarium || (choice == .oceanDrive && options.clock != .fixed(0)) ? options.clock.argument : nil
    var frames: [SnapshotFrame] = []
    var shaderNames: Set<String> = ["ASCII"]

    for backend in choice.supportedBackends {
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: width,
            height: height, mipmapped: false)
        desc.usage = .renderTarget
        desc.storageMode = .private
        guard let target = device.makeTexture(descriptor: desc),
            let renderer = SceneRenderer(device: device, pixelFormat: .bgra8Unorm)
        else { throw snapshotError("Could not initialize the \(backend.rawValue) fixture.") }
        renderer.selectBackend(backend)
        renderer.layout(pixels: CGSize(width: width, height: height), scale: CGFloat(scale))
        guard renderer.cols == cols, renderer.rows == rows else {
            throw snapshotError(
                "Fixture expected grid \(cols)x\(rows), got \(renderer.cols)x\(renderer.rows).")
        }
        let scene = try choice.make(
            cols: cols, rows: rows, cellAspect: renderer.cellAspect, seed: seed, options: options)
        if let libraryName = scene.gpuBackend?.program.libraryName { shaderNames.insert(libraryName) }
        renderer.hud.showStatus = false
        var previousTick = 0
        for tick in [90, 435, 900] {
            for _ in previousTick..<tick { scene.advance(1 / Float(ticksPerSecond)) }
            previousTick = tick
            let input = SnapshotFrame.Input(
                backend: backend.rawValue, preset: choice == .aquarium ? "blue" : choice.rawValue,
                seed: seed, tick: tick, ticksPerSecond: ticksPerSecond,
                width: width, height: height, cols: cols, rows: rows,
                cellWidth: renderer.cellW, cellHeight: renderer.cellH,
                scale: scale, lowest: 0, denser: false, timeOfDay: timeOfDay,
                trafficEnabled: choice == .oceanDrive ? options.trafficEnabled : nil)
            let camera = scene.cam, time = scene.time
            let command = try drawOffscreen(renderer, scene, into: target)
            command.waitUntilCompleted()
            guard command.status == .completed else {
                throw command.error ?? snapshotError("Render failed for \(input.name).")
            }
            guard scene.cam == camera, scene.time == time else { throw snapshotError("Draw changed scene revision") }
            let values =
                [camera.pos, camera.right, camera.up, camera.fwd].flatMap { [$0.x, $0.y, $0.z] }
                + [camera.focal, camera.aspect, camera.cx, camera.cy]
            let layers = try snapshotLayers(renderer, scene, target: target, queue: queue)
            let packed = Data(SnapshotStage.allCases.flatMap { layers[$0]! })
            let compressed = try (packed as NSData).compressed(using: .zlib)
            try compressed.write(
                to: directory.appendingPathComponent(input.name + ".stages.zlib"), options: .atomic)
            try writeOffscreenPNG(
                layers[.composite]!, width: width, height: height,
                to: directory.appendingPathComponent(input.name + ".png"))
            frames.append(SnapshotFrame(input: input, camera: values))
        }
    }
    let executable =
        Bundle.main.executableURL
        ?? URL(fileURLWithPath: ProcessInfo.processInfo.arguments[0]).standardizedFileURL
    let provenance =
        [SnapshotArtifactProvenance.read(executable, artifact: "asciine-render")]
        + (try shaderNames.sorted().map { name in
            SnapshotArtifactProvenance.read(try ShaderLibrary.url(name), artifact: "Shaders/\(name).metallib")
        })
    let manifest = SnapshotManifest(
        format: 1, revision: revision,
        system: ProcessInfo.processInfo.operatingSystemVersionString,
        device: device.name, frames: frames, buildProvenance: provenance)
    try writeSnapshotJSON(manifest, to: directory.appendingPathComponent("manifest.json"))
    print("Captured \(frames.count) frames in \(directory.path)")
}

private func snapshotLayers(
    _ renderer: SceneRenderer, _ scene: RenderScene, target: MTLTexture,
    queue: MTLCommandQueue
) throws -> [SnapshotStage: [UInt8]] {
    guard let grid = renderer.gridTextures else { throw snapshotError("Missing grid textures.") }
    var textures = [grid.cells, grid.glow, target]
    let raster = renderer.rasterTextures
    if renderer.backend == .gpu {
        guard let raster else { throw snapshotError("Missing GPU raster textures.") }
        textures += [raster.tags, raster.depth, raster.attributes]
    }
    let bytes = try readOffscreen(textures, queue: queue)
    let buf = renderer.cpu?.output.buf
    guard renderer.backend != .cpu || buf != nil else { throw snapshotError("Missing CPU raster buffer.") }
    var coverage: [UInt8] = [], owner: [UInt8] = [], glyph: [UInt8] = [], cellColor: [UInt8] = []
    var depth: [Float] = [], lighting: [Float] = [], material: [Float] = []

    func gpuFloat(_ texture: Int, _ offset: Int) -> Float {
        bytes[texture].withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: Float.self) }
    }
    for i in 0..<(scene.rows * scene.cols) {
        let offset = i * 4
        let tag = buf?.mat[i] ?? bytes[3][offset]
        let covered = tag != 0
        let shaded = covered && tag != 1
        coverage.append(covered ? 1 : 0)
        owner.append(tag)
        if let buf {
            owner.append(UInt8(truncatingIfNeeded: buf.oid[i]))
            owner.append(UInt8(truncatingIfNeeded: buf.oid[i] >> 8))
            depth.append(covered ? buf.linearDepth(at: i) : 0)
            lighting.append(shaded ? buf.lum[i] : 0)
            let v = shaded ? buf.par[i] : covered ? buf.color[i] : .zero
            material += [v.x, v.y, v.z]
        } else {
            owner += bytes[3][offset + 1..<offset + 3]
            guard let raster else { throw snapshotError("Missing raster depth mapping.") }
            depth.append(covered ? raster.mapping.linearDepth(gpuFloat(4, offset)) : 0)
            lighting.append(shaded ? gpuFloat(5, i * 16 + 12) : 0)
            for j in 0..<3 {
                material.append(covered ? gpuFloat(5, i * 16 + j * 4) : 0)
            }
        }
        cellColor += bytes[0][offset..<offset + 3]
        glyph.append(bytes[0][offset + 3])
    }
    return [
        .coverage: coverage, .owners: owner, .depth: depth.withUnsafeBytes(Array.init),
        .lighting: lighting.withUnsafeBytes(Array.init), .material: material.withUnsafeBytes(Array.init),
        .glyphs: glyph, .cellColor: cellColor, .glow: bytes[1], .composite: bytes[2],
    ]
}
