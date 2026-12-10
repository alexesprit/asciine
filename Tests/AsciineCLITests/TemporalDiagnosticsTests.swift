import Foundation
import Testing

@testable import AsciineDiagnostics

struct TemporalDiagnosticsTests {
    private static func makeFixture() throws -> (root: URL, folder: URL, meta: [String: Any]) {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent("asciine-temporal-\(UUID().uuidString)")
        let folder = root.appendingPathComponent("grid-0000")
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        let planes = TemporalPlanes.base.merging(TemporalPlanes.temporal) { _, rhs in rhs }
        let meta: [String: Any] = [
            "version": 1, "cols": 3, "rows": 1, "width": 30, "height": 10, "frame": 0, "samples": 2,
            "temporal": "bounded", "freshOnly": false, "scene": "spheres", "sceneSeed": 7, "traceSeed": 7,
            "device": "Fixture", "arguments": ["render", "raytrace"], "planes": Array(planes.keys),
            "composite": root.appendingPathComponent("scene.png").path, "camera": Array(repeating: 0.0, count: 17),
        ]
        try writeManifest(meta, to: folder)
        for (name, stride) in planes {
            try Data(repeating: 0, count: 3 * stride).write(to: folder.appendingPathComponent(name))
        }
        try writeU32([0x102, 0x302, 0], to: folder.appendingPathComponent("tags.u32"))
        try Data([0, 0, 0, 17, 0, 0, 0, 22, 0, 0, 0, 0]).write(to: folder.appendingPathComponent("cells.rgba8"))
        try writeFloat4(
            [(2, 2, 2, 0.5), (2, 2, 2, 1), (0, 0, 0, 0)], to: folder.appendingPathComponent("raw-attributes.f32"))
        for name in ["fresh-radiance.f32", "temporal-radiance.f32"] {
            try writeFloat4([(1, 1, 1, 1), (2, 2, 2, 1), (0, 0, 0, 0)], to: folder.appendingPathComponent(name))
        }
        try writeFloat4(
            [(3, 4, 0.2, 0.75), (1, 2, 0.1, 0), (0, 0, 0, 0)], to: folder.appendingPathComponent("temporal-stats.f32"))
        try writeU32([8 | (1 << 8), 11 | (2 << 8), 11], to: folder.appendingPathComponent("temporal-events.u32"))
        let cmdData = try JSONSerialization.data(withJSONObject: ["render", "raytrace"])
        try cmdData.write(to: root.appendingPathComponent("command.json"))
        return (root, folder, meta)
    }

    private static func writeManifest(_ meta: [String: Any], to folder: URL) throws {
        let data = try JSONSerialization.data(withJSONObject: meta)
        try data.write(to: folder.appendingPathComponent("capture.json"))
    }

    private static func writeU32(_ values: [UInt32], to url: URL) throws {
        var data = Data(capacity: values.count * 4)
        for value in values {
            var le = value.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }
        try data.write(to: url)
    }

    private static func writeFloat4(_ values: [(Float, Float, Float, Float)], to url: URL) throws {
        var data = Data(capacity: values.count * 16)
        for (a, b, c, d) in values {
            for component in [a, b, c, d] {
                var bits = component.bitPattern.littleEndian
                withUnsafeBytes(of: &bits) { data.append(contentsOf: $0) }
            }
        }
        try data.write(to: url)
    }

    @Test func captureAndHistory() throws {
        let (root, folder, _) = try Self.makeFixture()
        defer { try? FileManager.default.removeItem(at: root) }

        let capture = try TemporalCapture(folder: folder)
        let frame = try capture.frame()
        #expect(frame.tags == [0x102, 0x302, 0])
        #expect(frame.glyphs == [17, 22, 0])
        for (actual, expected) in zip(frame.luminance, [1.0, 2.0, 0.0]) {
            #expect(abs(actual - expected) < 1e-6)
        }
        let layers = try capture.temporalLayers()
        #expect(layers.stats[0].priorWeight == 0.75)
        let counts = TemporalPlanes.countEvents([try TemporalPlanes.decodeEvent(0)] + layers.events)
        #expect(
            counts == [
                TemporalEvent(reason: 0, outcome: .accepted): 1,
                TemporalEvent(reason: 8, outcome: .partial): 1,
                TemporalEvent(reason: 11, outcome: .rejected): 1,
            ])
        #expect(layers.events.last?.outcome == nil)

        try Self.writeU32([8 | (1 << 8), 11, 11], to: folder.appendingPathComponent("temporal-events.u32"))
        #expect {
            _ = try TemporalCapture(folder: folder).temporalLayers()
        } throws: { error in
            error.localizedDescription.contains("Invalid temporal diagnostics")
        }
        #expect {
            _ = try TemporalPlanes.decodeEvent(11 | (1 << 8))
        } throws: { error in
            error.localizedDescription.contains("Unrecognized temporal event")
        }
    }

    @Test func invalidManifestAndPlane() throws {
        let (root, folder, meta) = try Self.makeFixture()
        defer { try? FileManager.default.removeItem(at: root) }

        var badVersion = meta
        badVersion["version"] = 2
        try Self.writeManifest(badVersion, to: folder)
        #expect {
            _ = try TemporalCapture(folder: folder)
        } throws: { error in
            error.localizedDescription.contains("version")
        }

        var badPlanes = meta
        badPlanes["planes"] = Array(TemporalPlanes.base.keys)
        try Self.writeManifest(badPlanes, to: folder)
        #expect {
            _ = try TemporalCapture(folder: folder)
        } throws: { error in
            error.localizedDescription.contains("plane list")
        }

        try Self.writeManifest(meta, to: folder)
        try Data(repeating: 0, count: 13).write(to: folder.appendingPathComponent("cells.rgba8"))
        #expect {
            _ = try TemporalCapture(folder: folder)
        } throws: { error in
            error.localizedDescription.contains("Incorrect size")
        }
    }

    @Test func incompatibleCapture() throws {
        let (root, folder, meta) = try Self.makeFixture()
        defer { try? FileManager.default.removeItem(at: root) }

        _ = try TemporalCompare.checkedCapture(
            series: root, frame: 0, fixture: "camera", seed: 7, traceSeed: 7, samples: 2, mode: "bounded",
            device: "Fixture")
        #expect {
            _ = try TemporalCompare.checkedCapture(
                series: root, frame: 0, fixture: "camera", seed: 7, traceSeed: 7, samples: 4, mode: "bounded",
                device: "Fixture")
        } throws: { error in
            error.localizedDescription.contains("Incompatible configuration")
        }

        var movedCamera = meta
        movedCamera["camera"] = Array(repeating: 1.0, count: 17)
        try Self.writeManifest(movedCamera, to: folder)
        let mismatchSig = TemporalCompare.FrameSignature(
            cols: 0, rows: 0, width: 0, height: 0, scene: "", sceneSeed: 0, frame: 0, camera: [], device: "",
            fixtureArguments: [])
        #expect {
            _ = try TemporalCompare.checkedCapture(
                series: root, frame: 0, fixture: "camera", seed: 7, traceSeed: 7, samples: 2, mode: "bounded",
                device: "Fixture", signature: mismatchSig)
        } throws: { error in
            error.localizedDescription.contains("Incompatible configuration")
        }
    }

    @Test func metrics() throws {
        let previous = TemporalFrame(tags: [1, 0, 0], glyphs: [1, 0, 0], luminance: [1, 0, 0])
        let priorRef = TemporalFrame(tags: [1, 0, 0], glyphs: [1, 0, 0], luminance: [1, 0, 0])
        let reference = TemporalFrame(tags: [1, 2, 0], glyphs: [1, 3, 0], luminance: [3, 1, 0])
        let current = TemporalFrame(tags: [1, 2, 0], glyphs: [2, 3, 0], luminance: [2, 3, 100])
        let result = try measureTemporal(
            current: current, reference: reference, previous: previous, priorReference: priorRef
        ) { index, tag in
            index == 1 && tag == 2
        }
        #expect(
            result
                == TemporalMeasurement(
                    covered: 2, squaredError: 5, signedError: 1, stableTags: 1,
                    stableGlyphs: 1, extraGlyphFlips: 1, residualStepSquared: 1,
                    changedLighting: 1, signedLag: 1, tagChanges: 1, tagChangeSquared: 4,
                    regionCells: 1, regionSquared: 4))
        var combined = TemporalMeasurement()
        combined.add(result)
        #expect(combined == result)
        #expect {
            _ = try measureTemporal(current: current, reference: priorRef)
        } throws: { error in
            error.localizedDescription.contains("coverage differ")
        }
    }

    @Test func rendererModeComesFromAdvertisedChoices() throws {
        let current = "asciine-render raytrace [--mode visibility|shadows|mirror|path-tracing]"
        let historical = "asciine-render raytrace [--mode rt1|rt2|rt3|rt4]"
        let transitional = "asciine-render raytrace [--mode path-tracing|rt4]"
        #expect(try TemporalCompare.rendererArguments(help: current) == TemporalCompare.commonArguments)
        #expect(try TemporalCompare.rendererArguments(help: transitional) == TemporalCompare.commonArguments)
        var historicalArguments = TemporalCompare.commonArguments
        historicalArguments[1] = "rt4"
        #expect(try TemporalCompare.rendererArguments(help: historical) == historicalArguments)
        #expect(throws: DiagnosticError.self) {
            try TemporalCompare.rendererArguments(help: "Old results: rt4")
        }
    }

    @Test func stageProvenanceAndArtifacts() throws {
        let (root, folder, _) = try Self.makeFixture()
        defer { try? FileManager.default.removeItem(at: root) }

        let captured = TemporalCompare.StageRecord(
            stage: "capture",
            renderer: ["render": "a"],
            host: ["test"],
            common: ["--mode", "path-tracing"],
            fixtures: ["camera": "camera", "cut": "cut"],
            seeds: [7, 23],
            device: "Fixture")
        let benchmarked = TemporalCompare.StageRecord(
            stage: "benchmark",
            renderer: ["render": "a"],
            host: ["test"],
            common: ["--mode", "path-tracing"],
            fixtures: ["camera": "camera"],
            seeds: [7],
            device: "Fixture")
        try TemporalCompare.checkStages(capture: captured, benchmark: benchmarked)

        let mismatched: [TemporalCompare.StageRecord] = [
            TemporalCompare.StageRecord(
                stage: "benchmark", renderer: ["render": "b"], host: ["test"], common: ["--mode", "path-tracing"],
                fixtures: ["camera": "camera"], seeds: [7], device: "Fixture"),
            TemporalCompare.StageRecord(
                stage: "benchmark", renderer: ["render": "a"], host: ["test"], common: ["--mode", "visibility"],
                fixtures: ["camera": "camera"], seeds: [7], device: "Fixture"),
            TemporalCompare.StageRecord(
                stage: "benchmark", renderer: ["render": "a"], host: ["test"], common: ["--mode", "path-tracing"],
                fixtures: ["camera": "camera"], seeds: [7], device: "Other"),
            TemporalCompare.StageRecord(
                stage: "benchmark", renderer: ["render": "a"], host: ["test"], common: ["--mode", "path-tracing"],
                fixtures: ["camera": "camera"], seeds: [8], device: "Fixture"),
            TemporalCompare.StageRecord(
                stage: "benchmark", renderer: ["render": "a"], host: ["test"], common: ["--mode", "path-tracing"],
                fixtures: ["camera": "combined"], seeds: [7], device: "Fixture"),
        ]
        for bad in mismatched {
            #expect(throws: DiagnosticError.self) {
                try TemporalCompare.checkStages(capture: captured, benchmark: bad)
            }
        }

        let capturesDir = root.appendingPathComponent("captures")
        try FileManager.default.moveItem(at: folder, to: capturesDir)
        let digest = try TemporalCompare.artifactDigest(folder: capturesDir)
        var record = captured
        record.artifacts = digest
        try TemporalCompare.verifyArtifacts(output: root, stage: "capture", record: record)
        try Data(repeating: 0, count: 12).write(to: capturesDir.appendingPathComponent("tags.u32"))
        #expect {
            try TemporalCompare.verifyArtifacts(output: root, stage: "capture", record: record)
        } throws: { error in
            error.localizedDescription.contains("artifacts differ")
        }
    }

    @Test func timingTrials() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("asciine-timing-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let log = root.appendingPathComponent("run.log")
        var lines: [String] = []
        for profile in ["false", "true"] {
            for trial in 1...3 {
                lines.append("profile=\(profile) trial=\(trial) n=4 gpu=\(trial) fps=20 alloc=80")
            }
        }
        try lines.joined(separator: "\n").write(to: log, atomically: true, encoding: .utf8)
        let offSummary = try TemporalCompare.timingSummary(log: log, measuredFrames: 4, mode: "off")
        #expect(offSummary.gpuMS == 2.0)
        let boundedSummary = try TemporalCompare.timingSummary(log: log, measuredFrames: 4, mode: "bounded")
        #expect(boundedSummary.temporalMS.isNaN)

        #expect {
            _ = try TemporalCompare.timingSummary(log: log, measuredFrames: 6, mode: "off")
        } throws: { error in
            error.localizedDescription.contains("Unexpected benchmark trial")
        }
        try (lines + [lines[0]]).joined(separator: "\n").write(to: log, atomically: true, encoding: .utf8)
        #expect {
            _ = try TemporalCompare.timingSummary(log: log, measuredFrames: 4, mode: "off")
        } throws: { error in
            error.localizedDescription.contains("Unexpected benchmark trial")
        }
    }

    @Test func montageGeneratesHtmlAndNineImages() throws {
        let (root, folder, _) = try Self.makeFixture()
        defer { try? FileManager.default.removeItem(at: root) }

        let composite = root.appendingPathComponent("scene.png")
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: composite)
        let outDir = root.appendingPathComponent("montage")
        try TemporalMontage.generate(captureFolder: folder, output: outDir)
        let html = try String(contentsOf: outDir.appendingPathComponent("index.html"), encoding: .utf8)
        #expect(html.contains("spheres · frame 0 · seed 7 · 2 spp"))
        let pngs = try FileManager.default.contentsOfDirectory(at: outDir, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "png" }
        #expect(pngs.count == 9)
    }

    @Test func denoiseMetricsSummarizesFrames() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("asciine-denoise-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let cells = 192 * 60
        func writeFrame(_ folder: URL, tag: UInt32, radiance: Float, glyph: UInt8) throws {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Self.writeU32(Array(repeating: tag, count: cells), to: folder.appendingPathComponent("tags.u32"))
            try Self.writeFloat4(
                Array(repeating: (1, 0, 0, 0), count: cells), to: folder.appendingPathComponent("effects.f32"))
            try Self.writeFloat4(
                Array(repeating: (radiance, radiance, radiance, 1), count: cells),
                to: folder.appendingPathComponent("attributes.f32"))
            var rgba = Data(capacity: cells * 4)
            for _ in 0..<cells { rgba.append(contentsOf: [0, 0, 0, glyph]) }
            try rgba.write(to: folder.appendingPathComponent("cells.rgba8"))
        }

        try writeFrame(root.appendingPathComponent("ref-grid"), tag: 0x102, radiance: 0.5, glyph: 10)
        try writeFrame(root.appendingPathComponent("static-1-off-grid-0000"), tag: 0x102, radiance: 0.75, glyph: 11)
        let lines = try DenoiseMetrics.summarize(directory: root)
        #expect(lines.count == 2)
        #expect(lines[0].hasPrefix("configuration  rgb_mae"))
        #expect(lines[1].contains("static-1-off 0.2500 1.0000"))
        #expect(lines[1].hasSuffix("n_road_response=0"))
    }
}
