import Foundation

let snapshotInspectUsage =
    "asciine-render snapshot inspect DIRECTORY --backend cpu|gpu --tick N --owner ID [--preset NAME] [--out NEW_DIRECTORY]"

func inspectSnapshot(_ args: [String]) throws {
    guard let directory = args.first, args.count % 2 == 1 else { throw snapshotError(snapshotInspectUsage) }
    var options: [String: String] = [:]
    for i in stride(from: 1, to: args.count, by: 2) {
        let key = args[i]
        guard ["--backend", "--tick", "--owner", "--preset", "--out"].contains(key), options[key] == nil else {
            throw snapshotError("Unknown or repeated option \(key).\n\(snapshotInspectUsage)")
        }
        options[key] = args[i + 1]
    }
    guard let backend = options["--backend"], ["cpu", "gpu"].contains(backend),
        let tick = options["--tick"].flatMap(Int.init), tick >= 0,
        let owner = options["--owner"].flatMap(UInt16.init)
    else { throw snapshotError(snapshotInspectUsage) }

    let source = URL(fileURLWithPath: directory, isDirectory: true).standardizedFileURL
    let manifest = try readSnapshotManifest(source)
    let frames = manifest.frames.map(\.input).filter {
        $0.backend == backend && $0.tick == tick && (options["--preset"] == nil || $0.preset == options["--preset"])
    }
    guard let input = frames.first else { throw snapshotError("No matching frame in \(source.path).") }
    guard frames.count == 1 else {
        throw snapshotError("Choose --preset from \(frames.map(\.preset).joined(separator: ", ")).")
    }
    guard input.cellWidth > 0, input.cellHeight > 0,
        input.cols == (input.width - 1) / input.cellWidth + 1, input.rows == (input.height - 1) / input.cellHeight + 1,
        input.cellWidth <= 8192, input.cellHeight <= 8192
    else { throw snapshotError("Invalid cell layout for \(input.name).") }

    var ranges: [SnapshotStage: Range<Int>] = [:]
    var size = 0
    for stage in SnapshotStage.allCases {
        let (width, height) = stage.dimensions(input)
        let end = size + width * height * stage.bytesPerSample
        ranges[stage] = size..<end
        size = end
    }
    let data = try readSnapshotStages(source, input.name, expected: size)
    let owners = data[ranges[.owners]!], colors = data[ranges[.cellColor]!], glyphs = data[ranges[.glyphs]!]
    let count = input.rows * input.cols
    var mask = [Bool](repeating: false, count: count)
    var lights: [Float] = []
    var rgb = SIMD3<Int>.zero
    var colorCounts: [Int: Int] = [:]
    var histogram: [String: Int] = [:]
    var visible = 0
    try data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
        for i in 0..<count {
            let index = owners.startIndex + i * 3
            let material = owners[index]
            let id = UInt16(owners[index + 1]) | UInt16(owners[index + 2]) << 8
            guard material != 0, id == owner else { continue }
            mask[i] = true
            visible += 1
            let glyph = glyphs[glyphs.startIndex + i]
            guard glyph <= 94 else { throw snapshotError("Invalid ASCII glyph index at cell \(i).") }
            let label = glyph == 0 ? "space" : String(UnicodeScalar(glyph + 32))
            histogram[label, default: 0] += 1
            let c = colors.startIndex + i * 3
            rgb &+= SIMD3(Int(colors[c]), Int(colors[c + 1]), Int(colors[c + 2]))
            let packed = Int(colors[c]) << 16 | Int(colors[c + 1]) << 8 | Int(colors[c + 2])
            colorCounts[packed, default: 0] += 1
            if material != 1 {
                let value = bytes.loadUnaligned(fromByteOffset: ranges[.lighting]!.lowerBound + i * 4, as: Float.self)
                guard value.isFinite else { throw snapshotError("Non-finite lighting at cell \(i).") }
                lights.append(value)
            }
        }
    }

    var lines = ["\(input.name) · owner \(owner)", "Visible cells: \(visible) of \(count)"]
    if visible > 0 {
        let means = [rgb.x, rgb.y, rgb.z].map { String(format: "%.1f", Double($0) / Double(visible)) }
        lines.append("Mean resolved RGB (0–255): " + means.joined(separator: ", "))
        let topColors = colorCounts.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }.prefix(5)
        lines.append(
            "Most frequent RGB: "
                + topColors.map { String(format: "#%06X (%d)", $0.key, $0.value) }.joined(separator: ", "))
        let glyphCounts = histogram.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
        lines.append("Glyph counts: " + glyphCounts.map { "\($0.key) \($0.value)" }.joined(separator: ", "))
        lights.sort()
        if let first = lights.first, let last = lights.last {
            let mid = (Double(lights[(lights.count - 1) / 2]) + Double(lights[lights.count / 2])) / 2
            lines.append(
                String(
                    format: "Lighting min / median / max (%d shaded cells): %.3f / %.3f / %.3f",
                    lights.count, first, mid, last))
        } else {
            lines.append("Lighting: no shaded cells")
        }
    }

    if options["--out"] == nil {
        try FileManager.default.createDirectory(atPath: "build", withIntermediateDirectories: true)
    }
    let report = try newSnapshotDirectory(options["--out"] ?? "build/\(input.name)-owner-\(owner)")
    let image = report.appendingPathComponent("inspection.png")
    try writeInspectionImage(input: input, composite: data[ranges[.composite]!], mask: mask, to: image)
    let summary = lines.joined(separator: "\n")
    try (summary + "\n").write(to: report.appendingPathComponent("summary.txt"), atomically: true, encoding: .utf8)
    print(summary)
    print(image.path)
}

private func writeInspectionImage(input: SnapshotFrame.Input, composite: Data, mask: [Bool], to url: URL) throws {
    let rowBytes = input.width * 4
    // The presenter centers its integer-pixel grid, including partially clipped edge cells.
    let xInset = Int((Double(input.cols * input.cellWidth - input.width) / 2).rounded())
    let yInset = Int((Double(input.rows * input.cellHeight - input.height) / 2).rounded())
    var pixels = [UInt8]()
    pixels.reserveCapacity(rowBytes * input.height * 2)
    for y in 0..<input.height {
        let start = composite.startIndex + y * rowBytes
        pixels.append(contentsOf: composite[start..<start + rowBytes])
        let row = (y + yInset) / input.cellHeight
        for x in 0..<input.width {
            let value: UInt8 = mask[row * input.cols + (x + xInset) / input.cellWidth] ? 255 : 0
            pixels.append(value)
            pixels.append(value)
            pixels.append(value)
            pixels.append(255)
        }
    }
    try writeOffscreenPNG(
        pixels, width: input.width * 2, height: input.height, to: url)
}
