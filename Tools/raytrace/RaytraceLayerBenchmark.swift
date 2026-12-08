import AppKit
import AsciineRenderToolSupport
import CoreVideo
import IOSurface
import Metal

final class RaytraceLayerBenchmark {
    private let window: NSWindow
    private let layer = CALayer()
    private let slots: [(IOSurface, MTLTexture)]
    private var index = 0

    init(device: MTLDevice, width: Int, height: Int) throws {
        let alignment = max(device.minimumLinearTextureAlignment(for: .bgra8Unorm), 64)
        let row = (width * 4 + alignment - 1) / alignment * alignment
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        descriptor.usage = .renderTarget
        descriptor.storageMode = .shared
        slots = try (0..<2).map { _ in
            guard
                let surface = IOSurface(properties: [
                    .width: width, .height: height, .bytesPerElement: 4, .bytesPerRow: row,
                    .pixelFormat: kCVPixelFormatType_32BGRA,
                ])
            else { throw offscreenFailure("Could not allocate the layer benchmark surface.") }
            let reference = unsafeBitCast(surface, to: IOSurfaceRef.self)
            guard let texture = device.makeTexture(descriptor: descriptor, iosurface: reference, plane: 0)
            else { throw offscreenFailure("Could not bind the layer benchmark texture.") }
            return (surface, texture)
        }
        NSApplication.shared.setActivationPolicy(.accessory)
        window = NSWindow(
            contentRect: NSRect(x: 32, y: 32, width: width, height: height),
            styleMask: .borderless, backing: .buffered, defer: false)
        window.ignoresMouseEvents = true
        let view = NSView(frame: NSRect(origin: .zero, size: window.frame.size))
        view.layer = layer
        view.wantsLayer = true
        window.contentView = view
        window.orderBack(nil)
    }

    deinit { window.orderOut(nil) }

    var target: MTLTexture { slots[index].1 }

    func publish() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.contents = slots[index].0
        CATransaction.commit()
        CATransaction.flush()
        index = 1 - index
    }
}
