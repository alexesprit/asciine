import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

package enum TemporalMontage {
    package static let usage = """
        Usage:
          asciine-render temporal montage CAPTURE_DIR NEW_OUTPUT_DIR [--exposure FLOAT] [--composite PATH]
        """

    private static let palette: [(Int, Int, Int)] = [
        (13, 13, 51), (26, 115, 217), (38, 204, 115), (242, 217, 38), (242, 38, 26),
    ]

    private static let gradient: String = palette.map {
        String(format: "#%02x%02x%02x", $0.0, $0.1, $0.2)
    }.joined(separator: ",")

    package static func heat(_ value: Double) -> (UInt8, UInt8, UInt8) {
        let pos = max(0.0, min(4.0, value * 4.0))
        let i = min(3, Int(pos))
        let frac = pos - Double(i)
        let a = palette[i]
        let b = palette[i + 1]
        func lerp(_ start: Int, _ end: Int) -> UInt8 {
            let v = (Double(start) + Double(end - start) * frac).rounded(.toNearestOrEven)
            return UInt8(max(0, min(255, Int(v))))
        }
        return (lerp(a.0, b.0), lerp(a.1, b.1), lerp(a.2, b.2))
    }

    package static func generate(
        captureFolder: URL,
        output: URL,
        exposure: Double = 1.0,
        composite: URL? = nil
    ) throws {
        guard exposure.isFinite && exposure > 0 else {
            throw DiagnosticError("exposure must be positive and finite")
        }
        let capture = try TemporalCapture(folder: captureFolder)
        let meta = capture.meta
        let layers = try capture.temporalLayers()
        let width = meta.cols
        let height = meta.rows
        let compositeURL = composite ?? URL(fileURLWithPath: meta.composite)
        let fileManager = FileManager.default
        var isDir = ObjCBool(false)
        guard fileManager.fileExists(atPath: compositeURL.path, isDirectory: &isDir), !isDir.boolValue else {
            throw DiagnosticError(
                "Missing composite \(compositeURL.path). Pass --composite to locate a moved capture.")
        }
        guard mkdir(output.path, 0o755) == 0 else {
            let reason = String(cString: strerror(errno))
            throw DiagnosticError("Could not create new directory \(output.path) (\(reason)).")
        }

        let covered = layers.events.map { $0.outcome != nil }
        let ageScale: (Double) -> Double = { log2(1.0 + $0) / log2(65.0) }
        let essScale: (Double) -> Double = { log2(1.0 + $0) / log2(129.0) }
        let varianceScale: (Double) -> Double = { log10(1.0 + 100.0 * $0) / 3.0 }

        func parseHex(_ hex: String) -> (UInt8, UInt8, UInt8) {
            let trimmed = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
            guard trimmed.count == 6, let value = UInt32(trimmed, radix: 16) else { return (0, 0, 0) }
            return (UInt8((value >> 16) & 0xFF), UInt8((value >> 8) & 0xFF), UInt8(value & 0xFF))
        }

        func tone(_ pixels: [Float4]) -> [(UInt8, UInt8, UInt8)] {
            func channel(_ c: Double) -> UInt8 {
                let v = max(0.0, c * exposure)
                let mapped = (255.0 * pow(v / (1.0 + v), 1.0 / 2.2)).rounded(.toNearestOrEven)
                return UInt8(max(0, min(255, Int(mapped))))
            }
            return pixels.map { (channel($0.x), channel($0.y), channel($0.z)) }
        }

        let exposureCaption = "<small>Exposure ×\(formatGeneral(exposure)) · HDR compressed with x/(1+x)</small>"
        let eventColors = Dictionary(
            uniqueKeysWithValues: TemporalPlanes.events.map { ($0.reason, parseHex($0.color)) })

        let panels: [(title: String, pixels: [(UInt8, UInt8, UInt8)], legend: String)] = [
            (
                "History age",
                layers.stats.map { heat(ageScale($0.age)) },
                axis(label: "Frames · log · clips at 64", ticks: [0, 2, 8, 24, 64], scale: ageScale)
            ),
            (
                "Nominal effective paths",
                layers.stats.map { heat(essScale($0.effectivePaths)) },
                axis(label: "Paths · log · clips at 128", ticks: [0, 3, 16, 48, 128], scale: essScale)
            ),
            (
                "History events",
                layers.events.map { eventColors[$0.reason] ?? (0, 0, 0) },
                "<small>Event and outcome key below</small>"
            ),
            (
                "Applied prior weight",
                layers.stats.map { heat($0.priorWeight) },
                axis(label: "Fraction of output", ticks: [0, 0.25, 0.5, 0.75, 1], scale: { $0 })
            ),
            (
                "Luminance variance estimate",
                layers.stats.map { heat(varianceScale($0.variance)) },
                axis(
                    label: "Linear luminance² · log · clips at 9.99", ticks: [0, 0.03, 0.2, 1.5, 9.99],
                    scale: varianceScale)
            ),
            (
                "Fresh samples per cell",
                Array(repeating: heat(Double(meta.samples) / 4.0), count: width * height),
                axis(label: "spp · clips at 4", ticks: [0, 1, 2, 3, 4], scale: { $0 / 4.0 })
            ),
            ("Fresh radiance", tone(layers.fresh), exposureCaption),
            ("Temporal radiance", tone(layers.radiance), exposureCaption),
        ]

        var sections: [String] = []
        for (index, panel) in panels.enumerated() {
            let name = "panel-\(index + 1).png"
            var masked: [(UInt8, UInt8, UInt8)] = []
            masked.reserveCapacity(panel.pixels.count)
            for (rgb, valid) in zip(panel.pixels, covered) {
                masked.append(valid ? rgb : (0, 0, 0))
            }
            try writeRGBPNG(pixels: masked, width: width, height: height, to: output.appendingPathComponent(name))
            sections.append(
                "<figure><figcaption>\(panel.title)</figcaption><img src=\"\(name)\" alt=\"\(panel.title)\">\(panel.legend)</figure>"
            )
        }

        let compositeDestination = output.appendingPathComponent("composite.png")
        try fileManager.copyItem(at: compositeURL, to: compositeDestination)
        sections.append(
            "<figure><figcaption>Final ASCII</figcaption><img src=\"composite.png\" alt=\"Final ASCII\"></figure>")

        let counts = TemporalPlanes.countEvents(layers.events)
        var legendItems = TemporalPlanes.events.map { descriptor in
            let breakdown = TemporalOutcome.allCases.map { outcome in
                String(counts[TemporalEvent(reason: descriptor.reason, outcome: outcome)] ?? 0)
            }.joined(separator: "/")
            return "<li><i style=\"background:\(descriptor.color)\"></i>\(descriptor.label) <b>\(breakdown)</b></li>"
        }
        let uncoveredCount = covered.reduce(0) { $0 + ($1 ? 0 : 1) }
        legendItems.append("<li><i style=\"background:black\"></i>No traced surface <b>\(uncoveredCount)</b></li>")
        let legend = legendItems.joined()

        var title = "\(meta.scene) · frame \(meta.frame) · seed \(meta.sceneSeed) · \(meta.samples) spp"
        if meta.freshOnly {
            title += " · fresh-only control (age, paths and events describe the maintained history)"
        }
        let escapedTitle = escapeHTML(title)
        let html = """
            <!doctype html><html lang="en"><meta charset="utf-8">
            <meta name="viewport" content="width=device-width,initial-scale=1">
            <title>\(escapedTitle)</title><style>
            body{margin:0;background:var(--background,#fff);color:var(--foreground,#171717);font:14px system-ui}
            h2{font-size:16px;margin:0 0 .6em}.grid{display:grid;grid-template-columns:repeat(3,minmax(0,1fr));gap:8px}
            figure{margin:0;background:var(--card,#eee);border:1px solid var(--border,#ccc);border-radius:6px;overflow:hidden}
            figcaption{padding:6px;font-size:clamp(9px,2vw,13px);font-weight:650}
            img{display:block;width:100%;aspect-ratio:\(meta.width)/\(meta.height);image-rendering:pixelated}
            small{display:block;padding:4px 6px;font-size:10px}
            .bar,.ticks{margin:5px 14px 0;height:6px;border-radius:2px}.bar{background:linear-gradient(90deg,\(gradient))}
            .ticks{position:relative;height:11px}.ticks span{position:absolute;transform:translateX(-50%);font-size:9px}
            ul{list-style:none;padding:0;display:flex;flex-wrap:wrap;gap:4px 12px;font-size:11px}
            li i{display:inline-block;width:9px;height:9px;margin-right:4px;border:1px solid var(--border,#aaa)}
            </style><h2>\(escapedTitle)</h2><div class="grid">\(sections.joined())</div>
            <p>Event counts show accepted / partially limited by lighting / fully rejected. Nominal effective paths describe weight
            concentration. Neighboring cells can share reprojected contributions.</p><ul>\(legend)</ul></html>

            """
        try Data(html.utf8).write(to: output.appendingPathComponent("index.html"))
    }

    package static func run(_ arguments: [String]) throws {
        if arguments.isEmpty || arguments.contains("--help") || arguments.contains("-h") {
            print(usage)
            return
        }
        var args = arguments[...]
        var positional: [String] = []
        var exposure = 1.0
        var composite: URL?
        while let arg = args.popFirst() {
            switch arg {
            case "--exposure":
                guard let raw = args.popFirst(), let value = Double(raw) else {
                    throw DiagnosticError("Expected a number for --exposure.")
                }
                exposure = value
            case "--composite":
                guard let raw = args.popFirst() else {
                    throw DiagnosticError("Expected a path for --composite.")
                }
                composite = URL(fileURLWithPath: raw)
            default:
                guard !arg.hasPrefix("-") else {
                    throw DiagnosticError("Unknown option \(arg).\n\(usage)")
                }
                positional.append(arg)
            }
        }
        guard positional.count == 2 else {
            throw DiagnosticError(usage)
        }
        try generate(
            captureFolder: URL(fileURLWithPath: positional[0]),
            output: URL(fileURLWithPath: positional[1]),
            exposure: exposure,
            composite: composite)
    }

    private static func axis(label: String, ticks: [Double], scale: (Double) -> Double) -> String {
        let markers = ticks.map { value in
            String(format: "<span style=\"left:%.2f%%\">%@</span>", scale(value) * 100.0, formatGeneral(value))
        }.joined()
        return "<div class=\"bar\"></div><div class=\"ticks\">\(markers)</div><small>\(label)</small>"
    }

    private static func formatGeneral(_ value: Double) -> String {
        String(format: "%g", value)
    }

    private static func escapeHTML(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    private static func writeRGBPNG(pixels: [(UInt8, UInt8, UInt8)], width: Int, height: Int, to url: URL) throws {
        var bytes = Data(capacity: width * height * 3)
        for (r, g, b) in pixels {
            bytes.append(r)
            bytes.append(g)
            bytes.append(b)
        }
        guard bytes.count == width * height * 3,
            let provider = CGDataProvider(data: bytes as CFData),
            let image = CGImage(
                width: width,
                height: height,
                bitsPerComponent: 8,
                bitsPerPixel: 24,
                bytesPerRow: width * 3,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                provider: provider,
                decode: nil,
                shouldInterpolate: false,
                intent: .defaultIntent
            ),
            let destination = CGImageDestinationCreateWithURL(
                url as CFURL, UTType.png.identifier as CFString, 1, nil)
        else {
            throw DiagnosticError("Could not create PNG at \(url.path).")
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw DiagnosticError("Could not write PNG at \(url.path).")
        }
    }
}
