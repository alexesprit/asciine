import Foundation
import ImageIO
import Metal
import UniformTypeIdentifiers

private func failure(_ message: String) -> NSError {
    NSError(domain: "AsciineOffscreen", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
}

func drawOffscreen(
    _ renderer: SceneRenderer, _ scene: RenderScene, into texture: MTLTexture,
    profile: CPUFrameProfile? = nil
) throws -> MTLCommandBuffer {
    let cpuStart = profile != nil ? threadCPUTime() : 0
    if renderer.backend == .cpu { renderer.renderCPU(scene, profile: profile) }
    let pass = MTLRenderPassDescriptor()
    pass.colorAttachments[0].texture = texture
    pass.colorAttachments[0].loadAction = .clear
    pass.colorAttachments[0].storeAction = .store
    guard
        let command = renderer.draw(
            scene: scene, pass: pass, present: nil,
            profileStages: profile != nil, cpuProfile: profile)
    else { throw failure("\(renderer.backend.title) submission failed.") }
    if let profile {
        let stages = profile.geometry + profile.preparation + profile.softwareRaster + profile.resolve + profile.glow
        guard stages <= threadCPUTime() - cpuStart - profile.previousWaitCPU else {
            throw failure("\(renderer.backend.title) CPU stage times overlap.")
        }
    }
    return command
}

// Validation only: keep all render textures private and read them through a blit.
func readOffscreen(_ textures: [MTLTexture], queue: MTLCommandQueue) throws -> [[UInt8]] {
    guard let command = queue.makeCommandBuffer(), let blit = command.makeBlitCommandEncoder()
    else { throw failure("Could not initialize readback.") }
    let copies = try textures.map { texture in
        let row = texture.width * (texture.pixelFormat == .rgba32Float ? 16 : 4)
        let stride = (row + 255) & ~255
        guard let buffer = queue.device.makeBuffer(length: stride * texture.height, options: .storageModeShared)
        else { throw failure("Could not allocate readback buffer.") }
        blit.copy(
            from: texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(),
            sourceSize: MTLSize(width: texture.width, height: texture.height, depth: 1),
            to: buffer, destinationOffset: 0, destinationBytesPerRow: stride, destinationBytesPerImage: 0)
        return (texture, buffer, row, stride)
    }
    blit.endEncoding()
    command.commit()
    command.waitUntilCompleted()
    guard command.status == .completed else { throw command.error ?? failure("Readback failed.") }
    return copies.map { texture, buffer, row, stride in
        (0..<texture.height).flatMap { y in
            UnsafeRawBufferPointer(start: buffer.contents().advanced(by: y * stride), count: row)
        }
    }
}

func offscreenImage(_ pixels: [UInt8], width: Int, height: Int) throws -> CGImage {
    let info = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue
    var bitmap = pixels
    let image = bitmap.withUnsafeMutableBytes { raw in
        CGContext(
            data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: info)?.makeImage()
    }
    guard let image else { throw failure("Invalid pixel buffer.") }
    return image
}

func writeOffscreenPNG(_ pixels: [UInt8], width: Int, height: Int, to url: URL) throws {
    try writeOffscreenPNG(offscreenImage(pixels, width: width, height: height), to: url)
}

func writeOffscreenPNG(_ image: CGImage, to url: URL) throws {
    guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
    else { throw failure("Could not create PNG at \(url.path).") }
    CGImageDestinationAddImage(dest, image, nil)
    guard CGImageDestinationFinalize(dest) else { throw failure("Could not write PNG at \(url.path).") }
}
