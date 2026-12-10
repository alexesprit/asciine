import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers

@Suite(
    .serialized,
    .enabled(
        if: ProcessInfo.processInfo.environment["ASCIINE_RENDER_BIN"] != nil,
        "Set ASCIINE_RENDER_BIN to run image reference integration checks"))
struct ImageReferenceCLITests {
    private func run(_ args: [String]) throws -> (Int32, String) {
        let process = Process()
        process.executableURL = URL(
            fileURLWithPath: try #require(ProcessInfo.processInfo.environment["ASCIINE_RENDER_BIN"]))
        process.arguments = ["image-reference"] + args
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let output = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: output, as: UTF8.self))
    }

    private func fixture(
        _ url: URL, width: Int = 320, height: Int = 192,
        space: CFString = CGColorSpace.sRGB, orientation: Int = 1,
        pixel: (Int, Int) -> [UInt8]
    ) throws {
        let bytes = (0..<height).flatMap { y in (0..<width).flatMap { pixel($0, y) } }
        let provider = try #require(CGDataProvider(data: Data(bytes) as CFData))
        let image = try #require(
            CGImage(
                width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                space: CGColorSpace(name: space)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        let type = url.pathExtension == "jpg" ? UTType.jpeg : UTType.png
        let destination = try #require(
            CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, [kCGImagePropertyOrientation: orientation] as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
    }

    private func pixels(_ url: URL) throws -> (Int, Int, [UInt8]) {
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        try bytes.withUnsafeMutableBytes { raw in
            let context = try #require(
                CGContext(
                    data: raw.baseAddress, width: image.width, height: image.height,
                    bitsPerComponent: 8, bytesPerRow: image.width * 4,
                    space: CGColorSpace(name: CGColorSpace.sRGB)!,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        return (image.width, image.height, bytes)
    }

    @Test func samplingColorOrientationAndDensities() throws {
        let files = FileManager.default
        let root =
            ProcessInfo.processInfo.environment["ASCIINE_REFERENCE_ARTIFACTS"].map { URL(fileURLWithPath: $0) }
            ?? files.temporaryDirectory.appendingPathComponent("asciine-image-\(UUID().uuidString)")
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        defer {
            if ProcessInfo.processInfo.environment["ASCIINE_REFERENCE_ARTIFACTS"] == nil {
                try? files.removeItem(at: root)
            }
        }
        func url(_ name: String) -> URL { root.appendingPathComponent(name) }
        func render(_ name: String, _ args: [String] = []) throws -> (Int, Int, [UInt8]) {
            let output = url(name + "-out.png")
            let result = try run([url(name).path, "--out", output.path, "--glyph-style", "blocks"] + args)
            try #require(result.0 == 0, "\(result.1)")
            return try pixels(output)
        }
        // Asymmetric saturated corners make flips and EXIF rotation observable.
        let colors: [[UInt8]] = [[255, 0, 0, 255], [0, 255, 0, 255], [0, 0, 255, 255], [255, 255, 255, 255]]
        for name in ["corners.png", "rotated.jpg"] {
            try fixture(url(name), orientation: name == "rotated.jpg" ? 6 : 1) { x, y in
                colors[(y < 96 ? 0 : 2) + (x < 160 ? 0 : 1)]
            }
        }
        for (name, order, dimensions) in [
            ("corners.png", [0, 1, 2, 3], [320, 192]), ("rotated.jpg", [2, 0, 3, 1], [192, 320]),
        ] {
            let (w, h, bytes) = try render(name)
            #expect([w, h] == dimensions)
            for q in 0..<4 {
                var peak = [UInt8](repeating: 0, count: 3)
                for y in ((q / 2) * h / 2 + 8)..<((q / 2 + 1) * h / 2 - 8) {
                    for x in ((q % 2) * w / 2 + 8)..<((q % 2 + 1) * w / 2 - 8) {
                        for c in 0..<3 { peak[c] = max(peak[c], bytes[(y * w + x) * 4 + c]) }
                    }
                }
                for c in 0..<3 { #expect(abs(Int(peak[c]) - Int(colors[order[q]][c])) < 12) }
            }
        }
        // Transfer functions: equal encoded values with different profiles must differ.
        for (name, space, expected) in [
            ("gray.png", CGColorSpace.sRGB, 128), ("linear.png", CGColorSpace.linearSRGB, 188),
        ] {
            try fixture(url(name), space: space) { _, _ in [128, 128, 128, 255] }
            let (_, _, bytes) = try render(name, ["--resize-filter", "box"])
            #expect(abs(Int(bytes.enumerated().filter { $0.offset % 4 == 0 }.map(\.element).max()!) - expected) <= 2)
        }
        // Alpha must be flattened in linear light in both the source comparison
        // and the glyph payload, rather than composited again in encoded sRGB.
        try fixture(url("alpha.png")) { _, _ in [255, 255, 255, 128] }
        let (_, _, alpha) = try render("alpha.png", ["--comparison", url("alpha-comparison.png").path])
        #expect(abs(Int(alpha.enumerated().filter { $0.offset % 4 == 0 }.map(\.element).max()!) - 188) <= 2)
        let (aw, ah, comparison) = try pixels(url("alpha-comparison.png"))
        for column in 0..<4 {
            var peak: UInt8 = 0
            // Exclude Lanczos's intentional ringing at the black image boundary.
            for y in 32..<(ah - 32) {
                for x in (column * aw / 4 + 16)..<((column + 1) * aw / 4 - 16) {
                    peak = max(peak, comparison[(y * aw + x) * 4])
                }
            }
            #expect(abs(Int(peak) - 188) <= 2)
        }
        // One-pixel alternating stripes: nearest sees a single pixel; box average
        // must retain half the linear energy (sRGB 188, rather than encoded 128).
        try fixture(url("stripes.png")) { x, _ in x % 2 == 0 ? [255, 255, 255, 255] : [0, 0, 0, 255] }
        let (_, _, box) = try render("stripes.png", ["--resize-filter", "box"])
        #expect(abs(Int(box.enumerated().filter { $0.offset % 4 == 0 }.map(\.element).max()!) - 188) <= 2)
        let (_, _, nearest) = try render("stripes.png")
        #expect(nearest != box)
        let (_, _, repeated) = try render("stripes.png", ["--resize-filter", "box"])
        #expect(repeated == box)
        // A sub-cell line missed by nearest survives box filtering.
        try fixture(url("line.png")) { x, _ in x == 1 ? [255, 255, 255, 255] : [0, 0, 0, 255] }
        let (_, _, missed) = try render("line.png")
        let (_, _, retained) = try render("line.png", ["--resize-filter", "box"])
        #expect(missed.enumerated().allSatisfy { $0.offset % 4 == 3 || $0.element == 0 })
        #expect(retained.enumerated().contains { $0.offset % 4 == 0 && $0.element > 0 })
        // A non-divisible output uses the production padded origin (-1,-3),
        // so cell zero samples source (1,1) and spans output columns 0...2.
        try fixture(url("padded.png"), width: 322, height: 194) { x, _ in
            x == 1 ? [255, 255, 255, 255] : [0, 0, 0, 255]
        }
        let (pw, ph, padded) = try render("padded.png")
        #expect(pw == 322 && ph == 194)
        #expect(padded[0] == 255 && padded[2 * 4] == 255 && padded[3 * 4] == 0)
        // Non-square input in a square target must retain a black top/bottom margin.
        let (w, _, fitted) = try render("corners.png", ["--size", "320x320"])
        #expect(fitted.prefix(w * 32 * 4).enumerated().allSatisfy { $0.offset % 4 == 3 || $0.element == 0 })
        // Include gradients, sharp boundaries, saturated bands and one-pixel lines.
        try fixture(url("synthetic.png"), width: 960, height: 600) { x, y in
            if y < 200 { let v = UInt8(x * 255 / 959); return [v, v, v, 255] }
            if y < 400 { return colors[min(3, x / 240)] }
            return x % 17 == 1 || y == 501 ? [255, 255, 255, 255] : [0, 0, 0, 255]
        }
        for density in ["1", "0.75", "0.5", "0.25"] {
            for style in ["classic", "blocks", "eighths", "dots", "lines"] {
                let result = try run([
                    url("synthetic.png").path, "--out", url("synthetic-\(density)-\(style).png").path,
                    "--cell-scale", density, "--glyph-style", style,
                    "--comparison", url("comparison-\(density)-\(style).png").path,
                ])
                #expect(result.0 == 0, "\(result.1)")
            }
        }
        let (cw, ch, _) = try pixels(url("comparison-1-classic.png"))
        #expect(cw == 3840 && ch == 600)
        // Retained filters must use the same framing in standalone and comparison
        // outputs, including non-divisible targets and rectangular partial cells.
        for density in ["1", "0.75", "0.5", "0.25"] {
            let common = ["--size", "327x205", "--cell-scale", density]
            let (_, _, defaultGrid) = try render("synthetic.png", common)
            let comparisonURL = url("padded-comparison-\(density).png")
            let (_, _, selectedBox) = try render(
                "synthetic.png", common + ["--resize-filter", "box", "--comparison", comparisonURL.path])
            let (width, height, comparisonBytes) = try pixels(comparisonURL)
            #expect(width == 327 * 4 && height == 205)
            for (index, filter) in ["nearest", "box", "lanczos"].enumerated() {
                let args = common + ["--resize-filter", filter]
                let (_, _, standalone) = try render("synthetic.png", args)
                let column = (0..<height).flatMap { row -> [UInt8] in
                    let start = (row * width + (index + 1) * 327) * 4
                    return Array(comparisonBytes[start..<(start + 327 * 4)])
                }
                #expect(column == standalone, "Comparison column for \(filter) must match standalone output")
                let (_, _, repeated) = try render("synthetic.png", args)
                #expect(repeated == standalone)
                if filter == "nearest" { #expect(defaultGrid == standalone) }
                if filter == "box" { #expect(selectedBox == standalone) }
            }
        }
        // The widened Lanczos kernel also rejects alternating one-pixel stripes.
        // Away from black boundaries, half linear energy encodes as sRGB 188.
        let (lw, lh, lanczos) = try render("stripes.png", ["--resize-filter", "lanczos"])
        var interiorPeak: UInt8 = 0
        for y in 32..<(lh - 32) {
            for x in 16..<(lw - 16) { interiorPeak = max(interiorPeak, lanczos[(y * lw + x) * 4]) }
        }
        #expect(abs(Int(interiorPeak) - 188) <= 2)
        #expect(lanczos != nearest && lanczos != box)
        let (_, _, lanczosAgain) = try render("stripes.png", ["--resize-filter", "lanczos"])
        #expect(lanczosAgain == lanczos)
        let (sw, sh, _) = try render("gray.png", ["--size", "161x103", "--scale", "2"])
        #expect(sw == 322 && sh == 206)
        let help = try run(["--help"])
        #expect(help.0 == 0 && help.1.contains("--resize-filter nearest|box|lanczos"))
        #expect(!help.1.contains("--mode") && !help.1.contains("--sampling"))
        for removed in [["--mode", "grid"], ["--sampling", "area"]] {
            let result = try run([url("gray.png").path, "--out", url("bad.png").path] + removed)
            #expect(result.0 != 0 && result.1.contains("Unknown image-reference option: \(removed[0])"))
        }
        for args in [
            ["--size", "0x200"], ["--scale", "nan"], ["--resize-filter", "invalid"],
            ["--cell-scale", "0.3"], ["--glyph-style", "invalid"], ["--unknown", "1"],
            ["--resize-filter", "nearest", "--resize-filter", "box"],
            ["--scale", "1", "--scale", "2"], ["--out", url("gray.png").path],
        ] {
            let result = try run([url("gray.png").path, "--out", url("bad.png").path] + args)
            #expect(result.0 != 0)
        }
    }
}
