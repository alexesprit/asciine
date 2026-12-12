import AppKit
import AsciineRenderToolSupport
import Metal
@testable import AsciineEngine

/// Composites actual per-view renders at one pixel per desktop point.
func captureLayout(_ arguments: [String]) throws {
    guard arguments.count >= 2 else { throw CocoaError(.fileReadInvalidFileName) }
    let layout = try DisplayLayout(file: URL(fileURLWithPath: arguments[0]))
    let directory = URL(fileURLWithPath: arguments[1], isDirectory: true)
    var args = arguments.dropFirst(2)
    var backend = RenderBackend.cpu
    var glyphStyle = GlyphStyle.classic
    var tick = 0
    var boundaries = false
    var diagnostics = false
    while let option = args.popFirst() {
        switch option {
        case "--backend":
            guard let raw = args.popFirst(), let value = RenderBackend(rawValue: raw) else { throw GridSetupError() }
            backend = value
        case "--glyph-style":
            guard let raw = args.popFirst(), let style = GlyphStyle(rawValue: raw) else {
                throw offscreenFailure("Expected --glyph-style \(GlyphStyle.arguments).")
            }
            glyphStyle = style
        case "--tick":
            guard let raw = args.popFirst(), let value = Int(raw), value >= 0 else { throw GridSetupError() }
            tick = value
        case "--boundaries": boundaries = true
        case "--diagnostics": diagnostics = true
        default: throw GridSetupError()
        }
    }
    let bounds = layout.bounds.integral
    guard bounds.width * bounds.height <= 32_000_000 else { throw GridSetupError() }
    let device = try requireOffscreenMetalDevice()
    let queue = try requireOffscreenMetalQueue(device)
    guard
        let world = SceneChoice.spheres.makeWorld(layout: layout),
        let combined = CGContext(
            data: nil, width: Int(bounds.width), height: Int(bounds.height),
            bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
    else { throw GridSetupError() }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    world.seek(to: tick)
    for (index, display) in layout.displays.enumerated() {
        guard let renderer = SceneRenderer(device: device, pixelFormat: .bgra8Unorm)
        else { throw GridSetupError() }
        renderer.layout(pixels: display.pixels, scale: display.scale)
        renderer.selectBackend(backend)
        if let reason = renderer.selectGlyphStyle(glyphStyle) { throw offscreenFailure(reason) }
        renderer.hud = RenderHUD(showStatus: false, performance: diagnostics ? ["\(display.id)  tick \(tick)"] : [])
        let scene = world.makeView(display: display, metrics: renderer.metrics)
        let width = Int(display.pixels.width), height = Int(display.pixels.height)
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        desc.usage = .renderTarget
        guard let target = device.makeTexture(descriptor: desc) else { throw GridSetupError() }
        let command = try drawOffscreen(renderer, scene, into: target)
        command.waitUntilCompleted()
        guard command.status == .completed else { throw command.error ?? GridSetupError() }
        let pixels = try readOffscreen([target], queue: queue)[0]
        let url = directory.appendingPathComponent("display-\(index + 1).png")
        let image = try offscreenImage(pixels, width: width, height: height)
        try writeOffscreenPNG(image, to: url)
        let area = display.frame.offsetBy(dx: -bounds.minX, dy: -bounds.minY)
        combined.draw(image, in: area)
        if boundaries {
            combined.setStrokeColor(CGColor(gray: 0.7, alpha: 1))
            combined.stroke(area.insetBy(dx: 0.5, dy: 0.5))
        }
    }
    guard let image = combined.makeImage(),
        let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    else { throw GridSetupError() }
    try png.write(to: directory.appendingPathComponent("combined.png"))
}
