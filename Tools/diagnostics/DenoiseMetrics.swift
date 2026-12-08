import Foundation

package enum DenoiseMetrics {
    package static let usage = """
        Usage:
          asciine-render raytrace denoise-metrics DIRECTORY [--extra DIRECTORY]
        """

    package struct FrameData: Equatable {
        package let tags: [UInt32]
        package let blockers: [Int]
        package let radiance: [SIMD3<Double>]
        package let glyphs: [UInt8]
    }

    private struct RunningMean {
        var sum = 0.0
        var samples = 0

        mutating func add(_ value: Double) {
            sum += value
            samples += 1
        }

        var formatted: String {
            samples == 0 ? "nan" : String(format: "%.4f", sum / Double(samples))
        }
    }

    private static let gridCols = 192
    private static let gridRows = 60
    private static let expectedCells = gridCols * gridRows
    private static let roadTag: UInt32 = 0x102

    package static func loadFrame(from folder: URL) throws -> FrameData {
        let tagsData = try Data(contentsOf: folder.appendingPathComponent("tags.u32"))
        let effectsData = try Data(contentsOf: folder.appendingPathComponent("effects.f32"))
        let attributesData = try Data(contentsOf: folder.appendingPathComponent("attributes.f32"))
        let cellsData = try Data(contentsOf: folder.appendingPathComponent("cells.rgba8"))

        guard tagsData.count == expectedCells * 4,
            effectsData.count == expectedCells * 16,
            attributesData.count == expectedCells * 16,
            cellsData.count == expectedCells * 4
        else {
            throw DiagnosticError("Expected 192x60 (11520 cell) denoise capture planes in \(folder.path).")
        }

        let tags = TemporalCapture.unpackU32(tagsData, count: expectedCells)
        let blockers = TemporalCapture.unpackFloat4(effectsData, count: expectedCells).map { Int($0.x) }
        let radiance = try TemporalCapture.unpackFloat4(attributesData, count: expectedCells).map {
            attr -> SIMD3<Double> in
            let rgb = SIMD3(attr.x * attr.w, attr.y * attr.w, attr.z * attr.w)
            guard rgb.x.isFinite, rgb.x >= 0, rgb.y.isFinite, rgb.y >= 0, rgb.z.isFinite, rgb.z >= 0 else {
                throw DiagnosticError("Nonfinite or negative radiance in \(folder.path).")
            }
            return rgb
        }
        let glyphs = TemporalCapture.unpackGlyphs(cellsData, count: expectedCells)
        return FrameData(tags: tags, blockers: blockers, radiance: radiance, glyphs: glyphs)
    }

    package static func measure(sequence: [FrameData], references: [FrameData]) throws -> String {
        guard sequence.count <= references.count else {
            throw DiagnosticError("Not enough reference frames for denoise sequence.")
        }
        var errors = RunningMean()
        var glyphs = RunningMean()
        var edge = RunningMean()
        var shadow = RunningMean()
        var road = RunningMean()
        var changes = RunningMean()
        var color = RunningMean()
        var held = RunningMean()
        var follows = RunningMean()

        for (index, frame) in sequence.enumerated() {
            let ref = references[index]
            guard frame.tags == ref.tags else {
                throw DiagnosticError("The tested and reference geometry revisions differ")
            }
            for (i, tag) in frame.tags.enumerated() where tag != 0 {
                let diff = rgbMAE(frame.radiance[i], ref.radiance[i])
                errors.add(diff)
                glyphs.add(frame.glyphs[i] != ref.glyphs[i] ? 1.0 : 0.0)

                let hasRight = i % gridCols < gridCols - 1
                let hasDown = i < gridCols * (gridRows - 1)
                let isEdge = (hasRight && frame.tags[i + 1] != tag) || (hasDown && frame.tags[i + gridCols] != tag)
                if isEdge { edge.add(diff) }

                let isShadow =
                    (hasRight && frame.tags[i + 1] == tag && frame.blockers[i + 1] != frame.blockers[i])
                    || (hasDown && frame.tags[i + gridCols] == tag && frame.blockers[i + gridCols] != frame.blockers[i])
                if isShadow { shadow.add(diff) }

                if tag == roadTag { road.add(diff) }

                if index > 0 && sequence[index - 1].tags[i] == tag {
                    let prior = sequence[index - 1]
                    let refPrior = references[index - 1]
                    changes.add(frame.glyphs[i] != prior.glyphs[i] ? 1.0 : 0.0)
                    color.add(rgbMAE(frame.radiance[i], prior.radiance[i]))
                    if tag == roadTag && refPrior.tags[i] == tag
                        && rgbMAE(ref.radiance[i], refPrior.radiance[i]) > 0.06
                    {
                        if ref.glyphs[i] != refPrior.glyphs[i] {
                            held.add(frame.glyphs[i] == prior.glyphs[i] ? 1.0 : 0.0)
                        }
                        let candDelta = frame.radiance[i].max() - prior.radiance[i].max()
                        let refDelta = ref.radiance[i].max() - refPrior.radiance[i].max()
                        follows.add((candDelta * refDelta) > 0 ? 1.0 : 0.0)
                    }
                }
            }
        }

        let summary = [errors, glyphs, edge, shadow, road, changes, color, held, follows]
            .map(\.formatted).joined(separator: " ")
        return "\(summary) n_road_response=\(follows.samples)"
    }

    package static func summarize(directory: URL, extra: URL? = nil) throws -> [String] {
        let frozen = try loadFrame(from: directory.appendingPathComponent("ref-grid"))
        let moving = try readSequence(in: directory, prefix: "moving-64-off-grid-")
        var lines = [
            "configuration  rgb_mae glyph_error edge_mae shadow_mae road_mae glyph_change color_change held follows"
        ]
        for currentDir in [directory] + (extra.map { [$0] } ?? []) {
            for samples in [1, 2, 4, 8, 16, 64] {
                for (kind, ref) in [("static", Array(repeating: frozen, count: 8)), ("moving", moving)] {
                    for denoise in ["off", "spatial", "stable", "adaptive"] {
                        let label = "\(kind)-\(samples)-\(denoise)"
                        let sequence = try readSequence(in: currentDir, prefix: "\(label)-grid-")
                        if !sequence.isEmpty {
                            let summary = try measure(sequence: sequence, references: ref)
                            lines.append("\(currentDir.lastPathComponent) \(label) \(summary)")
                        }
                    }
                }
            }
        }
        return lines
    }

    package static func run(_ arguments: [String]) throws {
        if arguments.isEmpty || arguments.contains("--help") || arguments.contains("-h") {
            print(usage)
            return
        }
        var args = arguments[...]
        var directory: URL?
        var extra: URL?
        while let arg = args.popFirst() {
            if arg == "--extra" {
                guard extra == nil, let value = args.popFirst() else {
                    throw DiagnosticError("Expected one path after --extra.")
                }
                extra = URL(fileURLWithPath: value)
            } else {
                guard !arg.hasPrefix("-"), directory == nil else {
                    throw DiagnosticError("Unexpected argument \(arg).\n\(usage)")
                }
                directory = URL(fileURLWithPath: arg)
            }
        }
        guard let directory else { throw DiagnosticError(usage) }
        for line in try summarize(directory: directory, extra: extra) {
            print(line)
        }
    }

    private static func readSequence(in root: URL, prefix: String) throws -> [FrameData] {
        let entries = try FileManager.default.contentsOfDirectory(
            at: root, includingPropertiesForKeys: nil, options: [])
        return try entries.filter { $0.lastPathComponent.hasPrefix(prefix) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .map(loadFrame)
    }

    private static func rgbMAE(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> Double {
        (abs(a.x - b.x) + abs(a.y - b.y) + abs(a.z - b.z)) / 3.0
    }
}
