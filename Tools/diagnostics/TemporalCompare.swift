import CryptoKit
import Foundation

package enum TemporalCompare {
    package static let usage = """
        Usage:
          asciine-render temporal capture OUTPUT_DIR [--renderer PATH] [--fixtures NAME ...] [--seeds N ...] [--reference-seeds N ...] [--frames N]
          asciine-render temporal benchmark OUTPUT_DIR [--renderer PATH] [--fixtures NAME ...] [--seeds N ...] [--timing-frames N]
          asciine-render temporal score OUTPUT_DIR [--region LEFT TOP RIGHT BOTTOM] [--region-tag TAG ...]
          asciine-render temporal parity OUTPUT_DIR --baseline PATH [--renderer PATH] [--fixtures NAME ...]
          asciine-render temporal montage CAPTURE_DIR NEW_OUTPUT_DIR [--exposure FLOAT] [--composite PATH]
        """

    package static let fixtureOrder = [
        "frozen", "animated", "camera", "fast", "combined", "cut", "noon", "wet", "light-step", "wetting",
    ]

    package static let fixtures: [String: String] = [
        "frozen": "--scene spheres --freeze",
        "animated": "--scene spheres",
        "camera": "--scene spheres --motion-stress camera",
        "fast": "--scene spheres --motion-stress fast",
        "combined": "--scene spheres --motion-stress combined",
        "cut": "--scene spheres --motion-stress cut",
        "noon": "--scene ocean-drive --time-of-day 12:00 --require-assets",
        "wet": "--scene ocean-drive --time-of-day 23:00 --rain-mode on --wetness 1 --require-assets",
        "light-step": "--scene ocean-drive --time-of-day 23:00 --day-at 12 --require-assets",
        "wetting":
            "--scene ocean-drive --time-of-day 23:00 --rain-mode off --rain-at 8 --sequence-step 0.5 --require-assets",
    ]

    package static let commonArguments = [
        "--mode", "path-tracing", "--size", "720x450", "--denser", "--time", "7.25", "--bounces", "2",
    ]

    private static let historicalRendererArguments: [String] = {
        var arguments = commonArguments
        arguments[1] = "rt4"
        return arguments
    }()

    package static func rendererArguments(help: String) throws -> [String] {
        let words = help.split(whereSeparator: \.isWhitespace)
        if let mode = words.indices.first(where: { words[$0] == "[--mode" || words[$0] == "--mode" }),
            words.indices.contains(mode + 1)
        {
            let choices = words[mode + 1].split(whereSeparator: { $0 == "|" || $0 == "]" })
            if choices.contains("path-tracing") { return commonArguments }
            if choices.contains("rt4") { return historicalRendererArguments }
        }
        throw DiagnosticError("Renderer help advertises no supported path-tracing mode.")
    }

    package static let minFrames: [String: Int] = ["cut": 13, "light-step": 13, "wetting": 9]
    package static let stageDirectories: [String: String] = ["capture": "captures", "benchmark": "timing"]
    private static let configurations: [(name: String, mode: String, spp: UInt32)] =
        [1, 2, 4].flatMap { spp in ["off", "bounded"].map { ("\($0)-\(spp)", $0, UInt32(spp)) } }

    package struct StageRecord: Codable, Equatable {
        package var version: Int
        package var stage: String
        package var renderer: [String: String]
        package var host: [String]
        package var common: [String]
        package var fixtures: [String: String]
        package var seeds: [UInt32]
        package var referenceSeeds: [UInt32]
        package var frames: Int
        package var device: String?
        package var artifacts: String?

        enum CodingKeys: String, CodingKey {
            case version, stage, renderer, host, common, fixtures, seeds
            case referenceSeeds = "reference_seeds"
            case frames, device, artifacts
        }

        package init(
            version: Int = 1,
            stage: String,
            renderer: [String: String],
            host: [String],
            common: [String],
            fixtures: [String: String],
            seeds: [UInt32],
            referenceSeeds: [UInt32] = [],
            frames: Int = 0,
            device: String? = nil,
            artifacts: String? = nil
        ) {
            self.version = version
            self.stage = stage
            self.renderer = renderer
            self.host = host
            self.common = common
            self.fixtures = fixtures
            self.seeds = seeds
            self.referenceSeeds = referenceSeeds
            self.frames = frames
            self.device = device
            self.artifacts = artifacts
        }
    }

    package struct FrameSignature: Equatable {
        package let cols: Int
        package let rows: Int
        package let width: Int
        package let height: Int
        package let scene: String
        package let sceneSeed: UInt32
        package let frame: Int
        package let camera: [Double]
        package let device: String
        package let fixtureArguments: [String]
    }

    package struct TimingSummary: Equatable {
        package let gpuMS: Double
        package let gpuSD: Double
        package let fps: Double
        package let allocatedBytes: Int
        package let temporalMS: Double
        package var temporalSamples: Int?
        package var profiledFrames: Int?
        package var timingContract = "legacy-frame-wall"
    }

    package struct RegionFilter {
        package let left: Int
        package let top: Int
        package let right: Int
        package let bottom: Int
        package let tags: Set<UInt32>

        package func matches(x: Int, y: Int, tag: UInt32) -> Bool {
            x >= left && x < right && y >= top && y < bottom && (tags.isEmpty || tags.contains(tag))
        }
    }

    private struct Options {
        var stage: String
        var output: URL
        var renderer: URL
        var baseline: URL?
        var fixtures: [String]?
        var seeds: [UInt32] = [7, 23]
        var referenceSeeds: [UInt32] = [271_828, 314_159]
        var frames = 36
        var timingFrames = 156
        var region: (left: Int, top: Int, right: Int, bottom: Int)?
        var regionTags: [UInt32] = []
    }

    package static func sha256Hex(of file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk = try handle.read(upToCount: 1 << 20)
            guard let chunk, !chunk.isEmpty else { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    package static func fingerprint(binary: URL) throws -> [String: String] {
        let resolved = binary.standardizedFileURL.resolvingSymlinksInPath()
        let base = resolved.deletingLastPathComponent()
        var paths: [URL] = [resolved]
        let fileManager = FileManager.default
        let shadersDir = base.appendingPathComponent("Shaders")
        if let shaderItems = try? fileManager.contentsOfDirectory(
            at: shadersDir, includingPropertiesForKeys: nil, options: [])
        {
            paths.append(
                contentsOf: shaderItems.filter { $0.pathExtension == "metallib" }.sorted { $0.path < $1.path })
        }
        let oceanDir = base.appendingPathComponent("OceanDrive")
        if let enumerator = fileManager.enumerator(
            at: oceanDir, includingPropertiesForKeys: [.isRegularFileKey], options: [])
        {
            var jsonFiles: [URL] = []
            for case let fileURL as URL in enumerator where fileURL.pathExtension == "json" {
                jsonFiles.append(fileURL)
            }
            paths.append(contentsOf: jsonFiles.sorted { $0.path < $1.path })
        }
        var result: [String: String] = [:]
        for path in paths {
            let rel = relativePOSIXPath(of: path, from: base)
            result[rel] = try sha256Hex(of: path)
        }
        return result
    }

    package static func artifactDigest(folder: URL) throws -> String {
        let resolved = folder.standardizedFileURL.resolvingSymlinksInPath()
        let fileManager = FileManager.default
        guard
            let enumerator = fileManager.enumerator(
                at: resolved, includingPropertiesForKeys: [.isRegularFileKey], options: [])
        else {
            throw DiagnosticError("No artifacts in \(folder.path)")
        }
        var entries: [(rel: String, url: URL)] = []
        for case let fileURL as URL in enumerator {
            if try fileURL.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true {
                entries.append((relativePOSIXPath(of: fileURL, from: resolved), fileURL))
            }
        }
        guard !entries.isEmpty else {
            throw DiagnosticError("No artifacts in \(folder.path)")
        }
        entries.sort { $0.rel.split(separator: "/").lexicographicallyPrecedes($1.rel.split(separator: "/")) }
        let items = try entries.map { entry in
            "[\(encodeJSONString(entry.rel)), \(encodeJSONString(try sha256Hex(of: entry.url)))]"
        }
        let payload = "[\(items.joined(separator: ", "))]"
        return SHA256.hash(data: Data(payload.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    package static func stageRecord(output: URL, stage: String) throws -> StageRecord? {
        guard let dirName = stageDirectories[stage] else {
            throw DiagnosticError("Unknown stage \(stage)")
        }
        let folder = output.appendingPathComponent(dirName)
        let receipt = output.appendingPathComponent("\(stage)-provenance.json")
        let fileManager = FileManager.default
        var isDir = ObjCBool(false)
        let receiptExists = fileManager.fileExists(atPath: receipt.path, isDirectory: &isDir)
        let folderExists = fileManager.fileExists(atPath: folder.path)
        if !receiptExists && !folderExists {
            return nil
        }
        guard receiptExists && !isDir.boolValue else {
            throw DiagnosticError("Missing \(stage) provenance in \(output.path)")
        }
        let data = try Data(contentsOf: receipt)
        let record: StageRecord
        do {
            record = try JSONDecoder().decode(StageRecord.self, from: data)
        } catch {
            throw DiagnosticError("Incomplete or unsupported \(stage) provenance in \(output.path)")
        }
        guard record.version == 1, record.stage == stage,
            let artifacts = record.artifacts, !artifacts.isEmpty,
            let device = record.device, !device.isEmpty
        else {
            throw DiagnosticError("Incomplete or unsupported \(stage) provenance in \(output.path)")
        }
        return record
    }

    package static func verifyArtifacts(output: URL, stage: String, record: StageRecord) throws {
        guard let dirName = stageDirectories[stage] else {
            throw DiagnosticError("Unknown stage \(stage)")
        }
        let actual = try artifactDigest(folder: output.appendingPathComponent(dirName))
        guard actual == record.artifacts else {
            throw DiagnosticError("\(stage) artifacts differ from the completed run in \(output.path)")
        }
    }

    package static func checkStages(capture: StageRecord?, benchmark: StageRecord?) throws {
        guard let capture, let benchmark else { return }
        if capture.renderer != benchmark.renderer || capture.host != benchmark.host
            || capture.common != benchmark.common
        {
            throw DiagnosticError("Capture and benchmark used incompatible renderer builds or execution settings")
        }
        if let capDevice = capture.device, let benchDevice = benchmark.device, capDevice != benchDevice {
            throw DiagnosticError("Capture and benchmark ran on different Metal devices")
        }
        if !Set(benchmark.seeds).isSubset(of: Set(capture.seeds))
            || benchmark.fixtures.contains(where: { capture.fixtures[$0.key] != $0.value })
        {
            throw DiagnosticError("Benchmark fixtures and seed must match captured configurations")
        }
    }

    package static func frameSignature(of meta: TemporalCaptureMetadata) -> FrameSignature {
        let varying: Set<String> = [
            "--samples", "--temporal", "--reference-spp", "--trace-seed", "--diagnostics", "--out",
        ]
        var fixtureArgs: [String] = []
        var index = 2
        while index < meta.arguments.count {
            let option = meta.arguments[index]
            if varying.contains(option) {
                index += 2
            } else if option == "--fresh-only" {
                index += 1
            } else {
                fixtureArgs.append(option)
                index += 1
            }
        }
        return FrameSignature(
            cols: meta.cols,
            rows: meta.rows,
            width: meta.width,
            height: meta.height,
            scene: meta.scene,
            sceneSeed: meta.sceneSeed,
            frame: meta.frame,
            camera: meta.camera,
            device: meta.device,
            fixtureArguments: fixtureArgs
        )
    }

    package static func checkedCapture(
        series: URL,
        frame: Int,
        fixture: String,
        seed: UInt32,
        traceSeed: UInt32,
        samples: UInt32,
        mode: String,
        device: String,
        signature: FrameSignature? = nil
    ) throws -> TemporalCapture {
        let folder = series.appendingPathComponent(String(format: "grid-%04d", frame))
        let capture = try TemporalCapture(folder: folder)
        let meta = capture.meta
        let commandData = try Data(contentsOf: series.appendingPathComponent("command.json"))
        let recordedCommand = try JSONDecoder().decode([String].self, from: commandData)
        let expectedScene = fixtures[fixture]?.split(separator: " ").dropFirst().first.map(String.init)
        let signatureMatches = signature == nil || frameSignature(of: meta) == signature
        guard meta.device == device,
            meta.arguments == recordedCommand,
            meta.scene == expectedScene,
            meta.sceneSeed == seed,
            meta.traceSeed == traceSeed,
            meta.frame == frame,
            meta.samples == samples,
            meta.temporal == mode,
            !meta.freshOnly,
            signatureMatches
        else {
            throw DiagnosticError("Incompatible configuration or frame in \(folder.path)")
        }
        return capture
    }

    package static func timingSummary(log: URL, measuredFrames: Int, mode: String) throws -> TimingSummary {
        if !FileManager.default.fileExists(atPath: log.path) {
            return try structuredTimingSummary(
                folder: log.deletingLastPathComponent(), measuredFrames: measuredFrames)
        }
        let text = try String(contentsOf: log, encoding: .utf8)
        var trials: [String: [String: String]] = [:]
        var expectedKeys: Set<String> = []
        for flag in ["false", "true"] {
            for trial in 1...3 {
                expectedKeys.insert("\(flag)#\(trial)")
            }
        }
        for line in text.split(whereSeparator: \.isNewline) {
            guard line.hasPrefix("profile=") else { continue }
            var fields: [String: String] = [:]
            for token in line.split(whereSeparator: \.isWhitespace) {
                guard let eq = token.firstIndex(of: "=") else { continue }
                let key = String(token[..<eq])
                let value = String(token[token.index(after: eq)...])
                fields[key] = value
            }
            guard let profile = fields["profile"],
                let trialStr = fields["trial"], let trialNum = Int(trialStr),
                let nStr = fields["n"], let nVal = Int(nStr)
            else {
                throw DiagnosticError("Unexpected benchmark trial in \(log.path)")
            }
            let key = "\(profile)#\(trialNum)"
            guard expectedKeys.contains(key), trials[key] == nil, nVal == measuredFrames else {
                throw DiagnosticError("Unexpected benchmark trial in \(log.path)")
            }
            trials[key] = fields
        }
        guard Set(trials.keys) == expectedKeys else {
            throw DiagnosticError("Incomplete timing trials in \(log.path)")
        }

        func values(profile flag: String, key: String) throws -> [Double] {
            var result: [Double] = []
            for trial in 1...3 {
                guard let raw = trials["\(flag)#\(trial)"]?[key],
                    let number = Double(raw), number.isFinite, number >= 0
                else {
                    throw DiagnosticError("Invalid \(key) timing data in \(log.path)")
                }
                result.append(number)
            }
            return result
        }

        let gpu = try values(profile: "false", key: "gpu")
        let fps = try values(profile: "false", key: "fps")
        let alloc = try values(profile: "false", key: "alloc")
        let temporal: Double
        if mode == "off" {
            temporal = .nan
        } else {
            let hasAllTemporal = (1...3).allSatisfy { trials["true#\($0)"]?["temporal"] != nil }
            if hasAllTemporal {
                temporal = arithmeticMean(try values(profile: "true", key: "temporal"))
            } else {
                temporal = .nan
            }
        }
        return TimingSummary(
            gpuMS: arithmeticMean(gpu),
            gpuSD: sampleStdDev(gpu),
            fps: arithmeticMean(fps),
            allocatedBytes: Int(arithmeticMean(alloc).rounded(.toNearestOrEven)),
            temporalMS: temporal
        )
    }

    package static func run(_ arguments: [String], defaultRenderer: URL? = nil) throws {
        if arguments.isEmpty || arguments.contains("--help") || arguments.contains("-h") {
            print(usage)
            return
        }
        if arguments[0] == "montage" {
            try TemporalMontage.run(Array(arguments.dropFirst()))
            return
        }
        var options = try parseOptions(arguments, defaultRenderer: defaultRenderer)
        if options.stage == "capture" || options.stage == "benchmark" {
            try executeStage(&options)
        } else if options.stage == "score" {
            try score(options)
        } else {
            try parity(options)
        }
    }

    private static func parseOptions(_ arguments: [String], defaultRenderer: URL?) throws -> Options {
        let validStages: Set<String> = ["capture", "benchmark", "score", "parity"]
        guard arguments.count >= 2, validStages.contains(arguments[0]) else {
            throw DiagnosticError(usage)
        }
        let stage = arguments[0]
        let output = URL(fileURLWithPath: arguments[1])
        let fallbackRenderer =
            defaultRenderer ?? URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
        var opts = Options(stage: stage, output: output, renderer: fallbackRenderer)

        var index = 2
        func readUInt32List(option: String) throws -> [UInt32] {
            var values: [UInt32] = []
            while index < arguments.count, !arguments[index].hasPrefix("--") {
                guard let seed = UInt32(arguments[index]) else {
                    throw DiagnosticError("Seeds must fit in an unsigned 32-bit integer.")
                }
                values.append(seed)
                index += 1
            }
            guard !values.isEmpty else { throw DiagnosticError("Missing value for \(option).") }
            return values
        }
        while index < arguments.count {
            let arg = arguments[index]
            index += 1
            switch arg {
            case "--renderer":
                guard index < arguments.count else { throw DiagnosticError("Missing value for --renderer.") }
                opts.renderer = URL(fileURLWithPath: arguments[index])
                index += 1
            case "--baseline":
                guard index < arguments.count else { throw DiagnosticError("Missing value for --baseline.") }
                opts.baseline = URL(fileURLWithPath: arguments[index])
                index += 1
            case "--fixtures":
                var selected: [String] = []
                while index < arguments.count, !arguments[index].hasPrefix("--") {
                    let name = arguments[index]
                    guard fixtures[name] != nil else { throw DiagnosticError("Unknown fixture \(name).") }
                    selected.append(name)
                    index += 1
                }
                guard !selected.isEmpty else { throw DiagnosticError("Missing value for --fixtures.") }
                opts.fixtures = selected
            case "--seeds":
                opts.seeds = try readUInt32List(option: "--seeds")
            case "--reference-seeds":
                opts.referenceSeeds = try readUInt32List(option: "--reference-seeds")
            case "--frames":
                guard index < arguments.count, let value = Int(arguments[index]) else {
                    throw DiagnosticError("Expected an integer for --frames.")
                }
                opts.frames = value
                index += 1
            case "--timing-frames":
                guard index < arguments.count, let value = Int(arguments[index]) else {
                    throw DiagnosticError("Expected an integer for --timing-frames.")
                }
                opts.timingFrames = value
                index += 1
            case "--region":
                guard index + 3 < arguments.count,
                    let left = Int(arguments[index]),
                    let top = Int(arguments[index + 1]),
                    let right = Int(arguments[index + 2]),
                    let bottom = Int(arguments[index + 3])
                else {
                    throw DiagnosticError("Expected four integers for --region LEFT TOP RIGHT BOTTOM.")
                }
                opts.region = (left, top, right, bottom)
                index += 4
            case "--region-tag":
                guard index < arguments.count, let tag = parseAutoRadixUInt32(arguments[index]) else {
                    throw DiagnosticError("Invalid integer for --region-tag.")
                }
                opts.regionTags.append(tag)
                index += 1
            default:
                throw DiagnosticError("Unknown option \(arg).\n\(usage)")
            }
        }

        if let selected = opts.fixtures, Set(selected).count != selected.count {
            throw DiagnosticError("Choose each fixture at most once.")
        }
        if opts.stage == "capture" {
            let selected = opts.fixtures ?? fixtureOrder
            opts.fixtures = selected
            let minimum = selected.map { minFrames[$0] ?? 2 }.max() ?? 2
            guard (minimum...120).contains(opts.frames) else {
                throw DiagnosticError("Use \(minimum)–120 frames for the selected fixtures.")
            }
            if Set(opts.seeds).count != opts.seeds.count
                || Set(opts.referenceSeeds).count != opts.referenceSeeds.count
                || !Set(opts.referenceSeeds).isDisjoint(with: Set(opts.seeds))
            {
                throw DiagnosticError("Use unique candidate seeds and independent reference seeds.")
            }
        }
        if opts.stage == "benchmark" {
            let selected = opts.fixtures ?? ["animated", "camera", "noon", "wet"]
            opts.fixtures = selected
            opts.seeds = Array(opts.seeds.prefix(1))
            if selected.contains(where: { minFrames[$0] != nil }) {
                throw DiagnosticError("Cut, clock and rain transitions require the capture stage.")
            }
            guard (1...10_000).contains(opts.timingFrames) else {
                throw DiagnosticError("Use 1–10,000 benchmark frames.")
            }
        }
        if opts.stage == "parity", (opts.fixtures ?? []).contains(where: { minFrames[$0] != nil }) {
            throw DiagnosticError("Cut, clock and rain transitions require the capture stage.")
        }
        if let region = opts.region {
            guard region.left >= 0, region.left < region.right, region.top >= 0, region.top < region.bottom else {
                throw DiagnosticError("Use a nonempty region with nonnegative grid coordinates.")
            }
        }
        if opts.stage != "score" {
            if opts.region != nil || !opts.regionTags.isEmpty {
                throw DiagnosticError("Region filters apply to the score stage.")
            }
            opts.output = opts.output.standardizedFileURL
            try FileManager.default.createDirectory(at: opts.output, withIntermediateDirectories: true)
        }
        return opts
    }

    private static func buildCommand(
        binary: URL, common: [String], fixture: String, spp: Int, seed: UInt32, denoise: String = "off"
    ) -> [String] {
        let resolved = binary.standardizedFileURL.resolvingSymlinksInPath().path
        let fixtureArgs = (fixtures[fixture] ?? "").split(separator: " ").map(String.init)
        return [resolved, "raytrace"] + common + [
            "--denoise", denoise, "--samples", String(spp), "--seed", String(seed),
        ] + fixtureArgs
    }

    private static func runSubprocess(folder: URL, command: [String], announce: Bool = true) throws {
        let fileManager = FileManager.default
        guard !fileManager.fileExists(atPath: folder.path) else {
            throw DiagnosticError("Output directory already exists: \(folder.path)")
        }
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        let cmdJSON = try encodePrettyJSON(command)
        try cmdJSON.write(to: folder.appendingPathComponent("command.json"))

        let logURL = folder.appendingPathComponent("run.log")
        fileManager.createFile(atPath: logURL.path, contents: nil)
        let logHandle = try FileHandle(forWritingTo: logURL)
        defer { try? logHandle.close() }

        var env = ProcessInfo.processInfo.environment
        env["LC_ALL"] = "C"
        env.removeValue(forKey: "ASCIINE_OCEAN_NO_TRAFFIC")

        let process = Process()
        process.executableURL = URL(fileURLWithPath: command[0])
        process.arguments = Array(command.dropFirst())
        process.environment = env
        process.standardOutput = logHandle
        process.standardError = logHandle
        try process.run()
        process.waitUntilExit()
        if process.terminationStatus != 0 {
            let logText = (try? String(contentsOf: logURL, encoding: .utf8)) ?? "Command failed"
            throw DiagnosticError(logText)
        }
        if announce {
            print(folder.path)
            fflush(stdout)
        }
    }

    private static func captureSeries(folder: URL, command: [String], frames: Int) throws {
        let args =
            command + [
                "--sequence", String(frames),
                "--diagnostics", folder.appendingPathComponent("grid").path,
                "--out", folder.appendingPathComponent("scene.png").path,
            ]
        try runSubprocess(folder: folder, command: args)
    }

    private static func rendererHelp(binary: URL, folder: URL? = nil) throws -> String {
        let output = folder ?? FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {
            if folder == nil { try? FileManager.default.removeItem(at: output) }
        }
        try runSubprocess(folder: output, command: [binary.path, "raytrace", "--help"], announce: folder != nil)
        return try String(contentsOf: output.appendingPathComponent("run.log"), encoding: .utf8)
    }

    private static func executeStage(_ options: inout Options) throws {
        let stage = options.stage
        let output = options.output
        let other = stage == "capture" ? "benchmark" : "capture"
        let selectedFixtures = options.fixtures ?? []
        var fixtureMap: [String: String] = [:]
        for name in selectedFixtures {
            fixtureMap[name] = fixtures[name]
        }
        let artifactsDir = output.appendingPathComponent(stageDirectories[stage]!)
        if FileManager.default.fileExists(atPath: artifactsDir.path) {
            throw DiagnosticError("\(stage) output already exists in \(output.path)")
        }
        let receipt = output.appendingPathComponent("\(stage)-provenance.json")
        guard !FileManager.default.fileExists(atPath: receipt.path) else {
            throw DiagnosticError("\(stage) provenance already exists in \(output.path)")
        }
        let peer = try stageRecord(output: output, stage: other)
        let renderer = try fingerprint(binary: options.renderer)
        let common: [String]
        if peer?.renderer == renderer && peer?.common == historicalRendererArguments {
            // Replay the exact arguments of a successful peer stage with the same renderer build.
            common = historicalRendererArguments
        } else {
            common = try rendererArguments(help: rendererHelp(binary: options.renderer))
        }
        var record = StageRecord(
            version: 1,
            stage: stage,
            renderer: renderer,
            host: [ProcessInfo.processInfo.hostName, ProcessInfo.processInfo.operatingSystemVersionString],
            common: common,
            fixtures: fixtureMap,
            seeds: options.seeds,
            referenceSeeds: options.referenceSeeds,
            frames: stage == "capture" ? options.frames : options.timingFrames
        )

        let pair = stagePair(stage: stage, current: record, peer: peer)
        try checkStages(capture: pair.capture, benchmark: pair.benchmark)
        if let peer {
            try verifyArtifacts(output: output, stage: other, record: peer)
        }

        try encodePrettyJSON(record).write(to: receipt)

        if stage == "capture" {
            try captureMatrix(options, common: common)
        } else {
            try runBenchmarkMatrix(options, common: common)
        }

        if try fingerprint(binary: options.renderer) != record.renderer {
            throw DiagnosticError("Renderer changed during \(stage)")
        }

        var devices: Set<String> = []
        if let enumerator = FileManager.default.enumerator(
            at: artifactsDir, includingPropertiesForKeys: nil, options: [])
        {
            for case let fileURL as URL in enumerator where fileURL.lastPathComponent == "run.log" {
                let text = try String(contentsOf: fileURL, encoding: .utf8)
                guard let device = extractMetalDevice(from: text) else {
                    throw DiagnosticError("Missing Metal device in \(fileURL.path)")
                }
                devices.insert(device)
            }
        }
        guard devices.count == 1, let singleDevice = devices.first else {
            throw DiagnosticError("Expected one Metal device for \(stage)")
        }
        record.device = singleDevice
        let updatedPair = stagePair(stage: stage, current: record, peer: peer)
        try checkStages(capture: updatedPair.capture, benchmark: updatedPair.benchmark)
        record.artifacts = try artifactDigest(folder: artifactsDir)

        let temporary = receipt.deletingPathExtension().appendingPathExtension("tmp")
        try encodePrettyJSON(record).write(to: temporary)
        _ = try FileManager.default.replaceItemAt(receipt, withItemAt: temporary)
    }

    private static func captureMatrix(_ options: Options, common: [String]) throws {
        for fixture in options.fixtures ?? [] {
            for seed in options.seeds {
                let caseDir = options.output
                    .appendingPathComponent("captures")
                    .appendingPathComponent(fixture)
                    .appendingPathComponent(String(seed))
                let base = buildCommand(binary: options.renderer, common: common, fixture: fixture, spp: 64, seed: seed)
                for referenceSeed in options.referenceSeeds {
                    try captureSeries(
                        folder: caseDir.appendingPathComponent("reference-\(referenceSeed)"),
                        command: base + ["--reference-spp", "512", "--trace-seed", String(referenceSeed)],
                        frames: options.frames)
                }
                for config in configurations {
                    try captureSeries(
                        folder: caseDir.appendingPathComponent(config.name),
                        command: buildCommand(
                            binary: options.renderer, common: common, fixture: fixture, spp: Int(config.spp), seed: seed
                        )
                            + ["--temporal", config.mode],
                        frames: options.frames)
                }
            }
        }
    }

    /// Summarize independent canonical trials; stage omissions remain unavailable.
    package static func structuredTimingSummary(folder: URL, measuredFrames: Int) throws -> TimingSummary {
        var gpu: [Double] = [], rates: [Double] = [], allocations: [Double] = []
        var stages = RaytraceStageSummary()
        for profile in [false, true] {
            for trial in 1...3 {
                let log = folder.appendingPathComponent("\(profile)-\(trial)/run.log")
                let data = try Data(contentsOf: log)
                guard let result = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                    result["schemaVersion"] as? Int == 2, result["measurementVersion"] as? Int == 1,
                    result["status"] as? String == "completed",
                    result["completedFrames"] as? Int == measuredFrames,
                    let plan = result["plan"] as? [String: Any], plan["profile"] as? Bool == profile,
                    plan["measuredFrames"] as? Int == measuredFrames,
                    let warmup = plan["warmupFrames"] as? Int, warmup >= 0,
                    plan["firstWarmupFrame"] as? Int == 0,
                    plan["firstMeasuredFrame"] as? Int == warmup,
                    let frames = result["samples"] as? [[String: Double]], frames.count == measuredFrames,
                    let durations = result["durationsMS"] as? [String: Double],
                    let measurement = durations["measurement"], measurement.isFinite, measurement > 0,
                    let timings = result["timings"] as? [String: Double],
                    let gpuMS = timings["gpuMSPerFrame"], gpuMS.isFinite, gpuMS >= 0,
                    let rate = timings["completionsPerSecond"], rate.isFinite, rate > 0,
                    let allocation = result["allocations"] as? [String: Any],
                    let bytes = allocation["endBytes"] as? Int, bytes >= 0
                else { throw DiagnosticError("Invalid structured timing trial in \(log.path)") }
                // Recompute consumed aggregates from raw observations, independently of the
                // renderer. GPU execution may overlap preparation, but fits in frame latency.
                var gpuTotal = 0.0, latencyTotal = 0.0
                for frame in frames {
                    guard let gpu = frame["gpuMS"], gpu.isFinite, gpu > 0,
                        let latency = frame["latencyMS"], latency.isFinite, latency > 0,
                        let preparation = frame["preparationMS"], preparation.isFinite, preparation >= 0,
                        gpu <= latency + 0.001, preparation <= latency + 0.001
                    else { throw DiagnosticError("Invalid raw timing sample in \(log.path)") }
                    gpuTotal += gpu
                    latencyTotal += latency
                }
                let expectedGPU = gpuTotal / Double(measuredFrames)
                let expectedRate = 1000 * Double(measuredFrames) / measurement
                guard abs(gpuMS - expectedGPU) <= max(1e-9, abs(expectedGPU) * 1e-9),
                    abs(rate - expectedRate) <= max(1e-9, abs(expectedRate) * 1e-9),
                    latencyTotal <= measurement + max(1e-9, measurement * 1e-9)
                else { throw DiagnosticError("Inconsistent structured timing aggregate in \(log.path)") }
                if profile {
                    guard let frames = result["stageSamplesMS"] as? [[String: Double]],
                        frames.count == measuredFrames,
                        frames.allSatisfy({ $0.values.allSatisfy { $0.isFinite && $0 >= 0 } })
                    else { throw DiagnosticError("Invalid structured stage samples in \(log.path)") }
                    for frame in frames { stages.record(frame) }
                } else {
                    gpu.append(gpuMS)
                    rates.append(rate)
                    allocations.append(Double(bytes))
                }
            }
        }
        return TimingSummary(
            gpuMS: arithmeticMean(gpu), gpuSD: sampleStdDev(gpu),
            fps: arithmeticMean(rates), allocatedBytes: Int(arithmeticMean(allocations).rounded()),
            temporalMS: stages.mean("temporal") ?? .nan,
            temporalSamples: stages.count("temporal"), profiledFrames: 3 * measuredFrames,
            timingContract: "structured-v1")
    }

    private static func runBenchmarkMatrix(_ options: Options, common: [String]) throws {
        let seed = options.seeds[0]
        for fixture in options.fixtures ?? [] {
            for spp in [1, 2, 4] {
                let order = spp != 2 ? ["off", "bounded"] : ["bounded", "off"]
                for mode in order {
                    let folder = options.output
                        .appendingPathComponent("timing")
                        .appendingPathComponent(fixture)
                        .appendingPathComponent("\(mode)-\(spp)")
                    for profile in [false, true] {
                        for trial in 1...3 {
                            let cmd =
                                buildCommand(
                                    binary: options.renderer, common: common, fixture: fixture, spp: spp, seed: seed)
                                + [
                                    "--temporal", mode, "--benchmark-trial",
                                    "--benchmark-frames", String(options.timingFrames),
                                ]
                                + (profile ? ["--benchmark-profile"] : [])
                            try runSubprocess(
                                folder: folder.appendingPathComponent("\(profile)-\(trial)"), command: cmd)
                        }
                    }
                }
            }
        }
    }

    private static func parity(_ options: Options) throws {
        guard let baseline = options.baseline else {
            throw DiagnosticError("Pass the renderer built from the merge target via --baseline.")
        }
        let binaries: [(String, URL)] = [("baseline", baseline), ("current", options.renderer)]
        var builds: [String: [String: String]] = [:]
        for (name, binary) in binaries {
            builds[name] = try fingerprint(binary: binary)
        }
        let baselineAssets = (builds["baseline"] ?? [:]).filter { $0.key.hasPrefix("OceanDrive/") }
        let currentAssets = (builds["current"] ?? [:]).filter { $0.key.hasPrefix("OceanDrive/") }
        guard !baselineAssets.isEmpty && baselineAssets == currentAssets else {
            throw DiagnosticError("Parity requires matching bundled Ocean Drive assets.")
        }
        let renderers = try binaries.map { name, binary in
            let help = try rendererHelp(binary: binary, folder: options.output.appendingPathComponent("\(name)-help"))
            return (
                name, binary, try rendererArguments(help: help),
                !help.contains("--time-of-day") && help.contains("--ocean-time")
            )
        }
        let fields = ["tags.u32", "normal-depth.f32", "cells.rgba8", "attributes.f32", "raw-attributes.f32"]
        for fixture in options.fixtures ?? ["frozen", "noon", "wet"] {
            for denoise in ["off", "adaptive"] {
                for spp in [1, 2, 4] {
                    let base = options.output
                        .appendingPathComponent("parity")
                        .appendingPathComponent(fixture)
                        .appendingPathComponent(denoise)
                        .appendingPathComponent(String(spp))
                    for (name, binary, common, usesLegacyClock) in renderers {
                        var command = buildCommand(
                            binary: binary, common: common, fixture: fixture, spp: spp, seed: 7, denoise: denoise)
                        if usesLegacyClock, let clock = command.firstIndex(of: "--time-of-day") {
                            command[clock] = "--ocean-time"
                        }
                        try captureSeries(
                            folder: base.appendingPathComponent(name),
                            command: command, frames: 3)
                    }
                    for i in 0..<3 {
                        let frameDir = String(format: "grid-%04d", i)
                        for field in fields {
                            let left = try Data(
                                contentsOf: base.appendingPathComponent("baseline").appendingPathComponent(frameDir)
                                    .appendingPathComponent(field))
                            let right = try Data(
                                contentsOf: base.appendingPathComponent("current").appendingPathComponent(frameDir)
                                    .appendingPathComponent(field))
                            if left != right {
                                throw DiagnosticError("Parity difference in \(base.path)/\(frameDir)/\(field)")
                            }
                        }
                    }
                }
            }
        }
        for (name, binary) in binaries where try fingerprint(binary: binary) != builds[name] {
            throw DiagnosticError("Renderer changed during parity verification")
        }
        try encodePrettyJSON(builds).write(to: options.output.appendingPathComponent("parity-provenance.json"))
        print("Bitwise temporal-off parity passed.")
        fflush(stdout)
    }

    private static func score(_ options: Options) throws {
        var qualityRows: [[String]] = []
        var frameRows: [[String]] = []
        var timingRows: [[String]] = []

        let captured = try stageRecord(output: options.output, stage: "capture")
        let benchmarked = try stageRecord(output: options.output, stage: "benchmark")
        try checkStages(capture: captured, benchmark: benchmarked)
        guard captured != nil || benchmarked != nil else {
            throw DiagnosticError("No completed comparison in \(options.output.path)")
        }

        let regionFilter: RegionFilter?
        if options.region != nil || !options.regionTags.isEmpty {
            let bounds = options.region ?? (0, 0, Int.max, Int.max)
            regionFilter = RegionFilter(
                left: bounds.left,
                top: bounds.top,
                right: bounds.right,
                bottom: bounds.bottom,
                tags: Set(options.regionTags))
        } else {
            regionFilter = nil
        }

        if let captured {
            try verifyArtifacts(output: options.output, stage: "capture", record: captured)
            for fixture in orderedFixtures(from: captured.fixtures) {
                for seed in captured.seeds {
                    let caseDir = options.output
                        .appendingPathComponent("captures")
                        .appendingPathComponent(fixture)
                        .appendingPathComponent(String(seed))
                    try scoreCase(
                        caseDir: caseDir,
                        fixture: fixture,
                        seed: seed,
                        record: captured,
                        region: regionFilter,
                        qualityRows: &qualityRows,
                        frameRows: &frameRows)
                }
            }
        }

        if let benchmarked {
            try verifyArtifacts(output: options.output, stage: "benchmark", record: benchmarked)
            for fixture in orderedFixtures(from: benchmarked.fixtures) {
                for config in configurations {
                    let log = options.output
                        .appendingPathComponent("timing")
                        .appendingPathComponent(fixture)
                        .appendingPathComponent(config.name)
                        .appendingPathComponent("run.log")
                    let summary = try timingSummary(
                        log: log, measuredFrames: benchmarked.frames, mode: config.mode)
                    timingRows.append([
                        fixture,
                        config.name,
                        formatCSVNumber(summary.gpuMS),
                        formatCSVNumber(summary.gpuSD),
                        formatCSVNumber(summary.fps),
                        String(summary.allocatedBytes),
                        formatCSVNumber(summary.temporalMS),
                        summary.temporalSamples.map(String.init) ?? "",
                        summary.profiledFrames.map(String.init) ?? "",
                        summary.timingContract,
                    ])
                }
            }
        }

        let qualityHeader = [
            "fixture", "seed", "mode", "frames", "rmse", "signed_luminance", "extra_glyph_flips",
            "tag_change_rmse", "tag_change_cells", "residual_step_rms", "signed_lag", "region_rmse",
            "region_cells", "partial_fraction", "rejected_fraction",
        ]
        let framesHeader =
            ["fixture", "seed", "mode", "frame", "covered", "rmse", "partially_limited", "fully_rejected"]
            + TemporalPlanes.events.map { "event_\($0.reason)" }
        let timingHeader = [
            "fixture", "mode", "gpu_ms", "gpu_sd", "completions_per_second", "allocated_bytes", "temporal_ms",
            "temporal_samples", "profiled_frames", "timing_contract",
        ]

        try writeCSV(
            path: options.output.appendingPathComponent("quality.csv"), header: qualityHeader, rows: qualityRows)
        try writeCSV(
            path: options.output.appendingPathComponent("frames.csv"), header: framesHeader, rows: frameRows)
        try writeCSV(
            path: options.output.appendingPathComponent("timing.csv"), header: timingHeader, rows: timingRows)
    }

    private static func scoreCase(
        caseDir: URL,
        fixture: String,
        seed: UInt32,
        record: StageRecord,
        region: RegionFilter?,
        qualityRows: inout [[String]],
        frameRows: inout [[String]]
    ) throws {
        var totals: [String: TemporalMeasurement] = Dictionary(
            uniqueKeysWithValues: configurations.map { ($0.name, TemporalMeasurement()) })
        var history: [String: [TemporalOutcome: Int]] = Dictionary(
            uniqueKeysWithValues: configurations.map {
                ($0.name, [.accepted: 0, .partial: 0, .rejected: 0])
            })
        var previous: [String: TemporalFrame] = [:]
        var priorRef: TemporalFrame?
        let nframes = record.frames
        guard let device = record.device else {
            throw DiagnosticError("Missing device in capture provenance")
        }

        for frame in 0..<nframes {
            var signature: FrameSignature?
            var references: [TemporalFrame] = []
            for traceSeed in record.referenceSeeds {
                let capture = try checkedCapture(
                    series: caseDir.appendingPathComponent("reference-\(traceSeed)"),
                    frame: frame,
                    fixture: fixture,
                    seed: seed,
                    traceSeed: traceSeed,
                    samples: 512,
                    mode: "off",
                    device: device,
                    signature: signature)
                signature = frameSignature(of: capture.meta)
                references.append(try capture.frame())
            }
            guard let first = references.first else {
                throw DiagnosticError("Missing reference seeds")
            }
            for other in references.dropFirst() where other.tags != first.tags {
                throw DiagnosticError("Reference coverage differs in \(caseDir.path) frame \(frame)")
            }
            let cellCount = first.luminance.count
            var meanLum = [Double](repeating: 0, count: cellCount)
            let refCount = Double(references.count)
            for i in 0..<cellCount {
                var sum = 0.0
                for ref in references { sum += ref.luminance[i] }
                meanLum[i] = sum / refCount
            }
            let reference = TemporalFrame(tags: first.tags, glyphs: first.glyphs, luminance: meanLum)

            for config in configurations {
                let capture = try checkedCapture(
                    series: caseDir.appendingPathComponent(config.name),
                    frame: frame,
                    fixture: fixture,
                    seed: seed,
                    traceSeed: seed,
                    samples: config.spp,
                    mode: config.mode,
                    device: device,
                    signature: signature)
                let current = try capture.frame()
                let cols = capture.meta.cols
                let predicate: ((Int, UInt32) -> Bool)? = region.map { filter in
                    { index, tag in filter.matches(x: index % cols, y: index / cols, tag: tag) }
                }
                let values = try measureTemporal(
                    current: current,
                    reference: reference,
                    previous: previous[config.name],
                    priorReference: priorRef,
                    region: predicate)
                totals[config.name]?.add(values)
                previous[config.name] = current

                let counts =
                    config.mode == "bounded" ? TemporalPlanes.countEvents(try capture.temporalLayers().events) : [:]
                var outcomes: [TemporalOutcome: Int] = [.accepted: 0, .partial: 0, .rejected: 0]
                for (event, count) in counts {
                    if let outcome = event.outcome {
                        outcomes[outcome, default: 0] += count
                    }
                }
                for outcome in TemporalOutcome.allCases {
                    history[config.name]?[outcome, default: 0] += outcomes[outcome, default: 0]
                }

                var row: [String] = [
                    fixture,
                    String(seed),
                    config.name,
                    String(frame),
                    String(values.covered),
                    formatCSVNumber(rmse(values.squaredError, values.covered)),
                    String(outcomes[.partial, default: 0]),
                    String(outcomes[.rejected, default: 0]),
                ]
                for descriptor in TemporalPlanes.events {
                    let eventTotal = TemporalOutcome.allCases.reduce(0) { sum, outcome in
                        sum + (counts[TemporalEvent(reason: descriptor.reason, outcome: outcome)] ?? 0)
                    }
                    row.append(String(eventTotal))
                }
                frameRows.append(row)
            }
            priorRef = reference
        }

        for config in configurations {
            let values = totals[config.name] ?? TemporalMeasurement()
            let outcomes = history[config.name] ?? [:]
            let traced = TemporalOutcome.allCases.reduce(0) { $0 + (outcomes[$1] ?? 0) }
            qualityRows.append([
                fixture,
                String(seed),
                config.name,
                String(nframes),
                formatCSVNumber(rmse(values.squaredError, values.covered)),
                formatCSVNumber(ratio(values.signedError, values.covered)),
                formatCSVNumber(ratio(Double(values.extraGlyphFlips), values.stableGlyphs)),
                formatCSVNumber(rmse(values.tagChangeSquared, values.tagChanges)),
                String(values.tagChanges),
                formatCSVNumber(rmse(values.residualStepSquared, values.stableTags)),
                formatCSVNumber(ratio(values.signedLag, values.changedLighting)),
                formatCSVNumber(rmse(values.regionSquared, values.regionCells)),
                String(values.regionCells),
                formatCSVNumber(ratio(Double(outcomes[.partial] ?? 0), traced)),
                formatCSVNumber(ratio(Double(outcomes[.rejected] ?? 0), traced)),
            ])
        }
    }

    private static func writeCSV(path: URL, header: [String], rows: [[String]]) throws {
        guard !rows.isEmpty || FileManager.default.fileExists(atPath: path.path) else { return }
        if rows.isEmpty {
            try Data().write(to: path)
            return
        }
        var lines = [header.joined(separator: ",")]
        for row in rows {
            lines.append(row.map(escapeCSVField).joined(separator: ","))
        }
        let text = lines.joined(separator: "\n") + "\n"
        try Data(text.utf8).write(to: path)
    }

    private static func escapeCSVField(_ field: String) -> String {
        if field.contains(",") || field.contains("\"") || field.contains("\n") || field.contains("\r") {
            return "\"" + field.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        return field
    }

    private static func formatCSVNumber(_ value: Double) -> String {
        if value.isNaN { return "nan" }
        return String(value)
    }

    private static func ratio(_ total: Double, _ count: Int) -> Double {
        count > 0 ? total / Double(count) : .nan
    }

    private static func rmse(_ squared: Double, _ count: Int) -> Double {
        sqrt(ratio(squared, count))
    }

    private static func arithmeticMean(_ values: [Double]) -> Double {
        values.reduce(0, +) / Double(values.count)
    }

    private static func sampleStdDev(_ values: [Double]) -> Double {
        guard values.count > 1 else { return 0 }
        let avg = arithmeticMean(values)
        let variance =
            values.reduce(0) { sum, x in
                let diff = x - avg
                return sum + diff * diff
            } / Double(values.count - 1)
        return sqrt(variance)
    }

    private static func extractMetalDevice(from log: String) -> String? {
        if let data = log.data(using: .utf8),
            let result = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let environment = result["environment"] as? [String: Any],
            let device = environment["device"] as? String
        {
            return device
        }
        for line in log.split(whereSeparator: \.isNewline) {
            if let range = line.range(of: " RT=") {
                let device = String(line[..<range.lowerBound])
                if !device.isEmpty { return device }
            }
        }
        return nil
    }

    private static func relativePOSIXPath(of file: URL, from base: URL) -> String {
        let basePath = base.standardizedFileURL.resolvingSymlinksInPath().path
        let filePath = file.standardizedFileURL.resolvingSymlinksInPath().path
        let prefix = basePath.hasSuffix("/") ? basePath : basePath + "/"
        if filePath.hasPrefix(prefix) {
            return String(filePath.dropFirst(prefix.count))
        }
        return file.lastPathComponent
    }

    private static func encodeJSONString(_ value: String) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        let data = (try? encoder.encode(value)) ?? Data("\"\(value)\"".utf8)
        return String(decoding: data, as: UTF8.self)
    }

    private static func encodePrettyJSON<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(value) + Data([10])
    }

    private static func stagePair(stage: String, current: StageRecord, peer: StageRecord?) -> (
        capture: StageRecord?, benchmark: StageRecord?
    ) {
        stage == "capture" ? (current, peer) : (peer, current)
    }

    private static func orderedFixtures(from map: [String: String]) -> [String] {
        fixtureOrder.filter { map[$0] != nil } + map.keys.filter { !fixtureOrder.contains($0) }.sorted()
    }

    private static func parseAutoRadixUInt32(_ text: String) -> UInt32? {
        if text.hasPrefix("0x") || text.hasPrefix("0X") {
            return UInt32(text.dropFirst(2), radix: 16)
        }
        if text.hasPrefix("0o") || text.hasPrefix("0O") {
            return UInt32(text.dropFirst(2), radix: 8)
        }
        if text.hasPrefix("0b") || text.hasPrefix("0B") {
            return UInt32(text.dropFirst(2), radix: 2)
        }
        return UInt32(text, radix: 10)
    }
}
