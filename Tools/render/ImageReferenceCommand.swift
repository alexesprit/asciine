import AppKit
import AsciineRenderToolSupport
import Metal

@testable import AsciineEngine

private struct ImageReferenceOptions {
    static let usage = """
        Usage: asciine-render image-reference INPUT.png|INPUT.jpg --out OUTPUT.png
                 [--size WxH] [--scale N] [--cell-scale 1|0.75|0.5|0.25]
                 [--glyph-style \(GlyphStyle.arguments)] [--sampling center|area]
                 [--comparison COMPARISON.png]
        Defaults: source dimensions, scale 1, normal cells, classic glyphs, center sampling.
        Aspect-fit with black letterboxing. Comparison columns: source | center | area.
        Experimental SDR reference preview; embedded profiles and EXIF orientation are honored.
        """
    var input: URL
    var output: URL?
    var comparison: URL?
    var size: CGSize?
    var scale: CGFloat = 1
    var cellScale = CellScale.normal
    var glyphStyle = GlyphStyle.classic
    var sampling = ReferenceSampling.center

    init(_ arguments: [String]) throws {
        guard let path = arguments.first, !path.hasPrefix("--") else { throw offscreenFailure(Self.usage) }
        input = URL(fileURLWithPath: path)
        var args = arguments.dropFirst()
        var seen = Set<String>()
        while let option = args.popFirst() {
            guard seen.insert(option).inserted, let value = args.popFirst() else {
                throw offscreenFailure("Missing value or repeated option: \(option).")
            }
            switch option {
            case "--out": output = URL(fileURLWithPath: value)
            case "--comparison": comparison = URL(fileURLWithPath: value)
            case "--size":
                let parts = value.split(separator: "x", omittingEmptySubsequences: false)
                guard parts.count == 2, let w = Int(parts[0]), let h = Int(parts[1]),
                    (16...16384).contains(w), (16...16384).contains(h)
                else { throw offscreenFailure("Expected --size WxH, each dimension in 16...16384.") }
                size = CGSize(width: w, height: h)
            case "--scale":
                guard let number = Double(value), number.isFinite, number > 0, number <= 4 else {
                    throw offscreenFailure("Expected --scale in (0, 4].")
                }
                scale = number
            case "--cell-scale": cellScale = try CellScale.commandLine(value, density: nil) ?? .normal
            case "--glyph-style":
                guard let style = GlyphStyle(rawValue: value) else {
                    throw offscreenFailure("Expected --glyph-style \(GlyphStyle.arguments).")
                }
                glyphStyle = style
            case "--sampling":
                guard let method = ReferenceSampling(rawValue: value) else {
                    throw offscreenFailure("Expected --sampling center|area.")
                }
                sampling = method
            default: throw offscreenFailure("Unknown image-reference option: \(option).")
            }
        }
        guard let output, output.pathExtension.lowercased() == "png",
            comparison == nil || comparison?.pathExtension.lowercased() == "png"
        else { throw offscreenFailure("Specify --out OUTPUT.png and a PNG path for --comparison.") }
        let paths = [input, output] + (comparison.map { [$0] } ?? [])
        guard Set(paths.map { $0.resolvingSymlinksInPath().standardizedFileURL.path }).count == paths.count else {
            throw offscreenFailure("Input, output and comparison paths must differ.")
        }
    }
}

func runImageReference(_ arguments: [String]) throws {
    if arguments == ["--help"] || arguments == ["-h"] { print(ImageReferenceOptions.usage); return }
    let options = try ImageReferenceOptions(arguments)
    let source = try ReferenceImage(url: options.input)
    let points = options.size ?? CGSize(width: source.width, height: source.height)
    let width = Int(points.width * options.scale), height = Int(points.height * options.scale)
    guard width >= 16, height >= 16, width <= 16384, height <= 16384, width * height <= 16_000_000 else {
        throw offscreenFailure("Scaled output must be at least 16x16, at most 16384 per side and 16 million pixels.")
    }
    guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
        throw offscreenFailure("No Metal device or command queue.")
    }
    let size = CGSize(width: width, height: height)
    let metrics = GridMetrics(
        pixels: size, cellWidth: GridMetrics.cellWidth(pixels: size, scale: options.scale, cellScale: options.cellScale)
    )
    let presenter = try ASCIIPresenter(device: device, pixelFormat: .bgra8Unorm)
    presenter.resizeAtlas(cw: metrics.cellW, ch: metrics.cellH)
    guard let atlas = presenter.atlas, presenter.selectGlyphStyle(options.glyphStyle) else {
        throw offscreenFailure("Could not create the production glyph atlas.")
    }
    let glyphs = ReferenceGlyphs(atlas: atlas, metrics: metrics)
    let methods = options.comparison == nil ? [options.sampling] : ReferenceSampling.allCases
    var results: [ReferenceSampling: CGImage] = [:]
    for method in methods {
        results[method] = try presentReference(
            source, method: method, metrics: metrics, glyphs: glyphs, presenter: presenter, queue: queue)
    }
    try writeOffscreenPNG(results[options.sampling]!, to: options.output!)
    if let comparison = options.comparison {
        guard
            let context = CGContext(
                data: nil, width: width * 3, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { throw offscreenFailure("Could not allocate comparison image.") }
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width * 3, height: height))
        // CGContext coordinates run upward; the fit is symmetric about the center.
        context.draw(source.image, in: source.fittedRect(in: size))
        for (index, method) in ReferenceSampling.allCases.enumerated() {
            context.draw(results[method]!, in: CGRect(x: (index + 1) * width, y: 0, width: width, height: height))
        }
        guard let image = context.makeImage() else { throw offscreenFailure("Could not compose comparison.") }
        try writeOffscreenPNG(image, to: comparison)
    }
    print(
        "\(metrics.cols)x\(metrics.rows) cells, \(metrics.cellW)x\(metrics.cellH) px; \(options.sampling.rawValue); \(options.glyphStyle.rawValue)"
    )
}

private func presentReference(
    _ source: ReferenceImage, method: ReferenceSampling, metrics: GridMetrics,
    glyphs: ReferenceGlyphs, presenter: ASCIIPresenter, queue: MTLCommandQueue
) throws -> CGImage {
    let fit = source.fittedRect(in: metrics.targetSize)
    let factor = fit.width / CGFloat(source.width)
    var packed = [SIMD4<Float16>]()
    packed.reserveCapacity(metrics.cols * metrics.rows)
    for row in 0..<metrics.rows {
        for col in 0..<metrics.cols {
            let footprint = CGRect(
                x: (CGFloat(metrics.originX) + CGFloat(col * metrics.cellW) - fit.minX) / factor,
                y: (CGFloat(metrics.originY) + CGFloat(row * metrics.cellH) - fit.minY) / factor,
                width: CGFloat(metrics.cellW) / factor, height: CGFloat(metrics.cellH) / factor)
            let color = source.sample(footprint, method: method)
            packed.append(
                SIMD4(
                    Float16(color.x), Float16(color.y), Float16(color.z), Float16(Float(glyphs.index(for: color)) / 255)
                ))
        }
    }
    func texture(_ format: MTLPixelFormat, width: Int, height: Int, usage: MTLTextureUsage) throws -> MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: format, width: width, height: height, mipmapped: false)
        descriptor.storageMode = .shared
        descriptor.usage = usage
        guard let texture = queue.device.makeTexture(descriptor: descriptor) else {
            throw offscreenFailure("Could not allocate reference texture.")
        }
        return texture
    }
    let cells = try texture(.rgba16Float, width: metrics.cols, height: metrics.rows, usage: .shaderRead)
    packed.withUnsafeBytes {
        cells.replace(
            region: MTLRegionMake2D(0, 0, metrics.cols, metrics.rows), mipmapLevel: 0,
            withBytes: $0.baseAddress!, bytesPerRow: metrics.cols * 8)
    }
    let glow = try texture(.rgba16Float, width: 1, height: 1, usage: .shaderRead)
    let zero = [UInt16](repeating: 0, count: 4)
    zero.withUnsafeBytes {
        glow.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: 8)
    }
    let target = try texture(
        .bgra8Unorm, width: Int(metrics.targetSize.width), height: Int(metrics.targetSize.height), usage: .renderTarget)
    let pass = MTLRenderPassDescriptor()
    pass.colorAttachments[0].texture = target
    pass.colorAttachments[0].loadAction = .clear
    pass.colorAttachments[0].storeAction = .store
    // Ordinary images supply color only. No inferred geometry, glow, coverage or scene backdrop.
    var style = ASCIICompositeStyle(top: .zero, bottom: .zero, glowStrength: 0)
    style.linearLight = true
    guard let command = queue.makeCommandBuffer(),
        presenter.encode(
            ASCIIGridTextures(cells: cells, glow: glow), style: style, coverage: nil,
            origin: SIMD2(metrics.originX, metrics.originY), cellSize: SIMD2(metrics.cellW, metrics.cellH),
            targetSize: metrics.targetSize, command: command, pass: pass, timings: nil)
    else { throw offscreenFailure("Could not encode image reference presentation.") }
    command.commit()
    command.waitUntilCompleted()
    guard command.status == .completed else { throw command.error ?? offscreenFailure("Presentation failed.") }
    let bytes = try readOffscreen([target], queue: queue)[0]
    return try offscreenImage(bytes, width: target.width, height: target.height)
}
