import Foundation
import Metal

#if SWIFT_PACKAGE
@testable import AsciineEngine
#endif

package func offscreenFailure(_ message: String) -> NSError {
    NSError(domain: "AsciineOffscreen", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
}

package func drawOffscreen(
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
    else { throw offscreenFailure("\(renderer.backend.title) submission failed.") }
    if let profile {
        let stages = profile.geometry + profile.preparation + profile.softwareRaster + profile.resolve + profile.glow
        guard stages <= threadCPUTime() - cpuStart - profile.previousWaitCPU else {
            throw offscreenFailure("\(renderer.backend.title) CPU stage times overlap.")
        }
    }
    return command
}

/// Reads mip 0, slice 0 of 2D validation textures through a completed blit.
/// Returns tightly packed row-major native bytes, preserving channel order and float bits.
/// Blit rows are padded to 256 bytes; that padding is omitted from the result.
/// Supports RGBA32Float, RGBA16Float, RGBA8Unorm, BGRA8Unorm, R32Uint,
/// Depth32Float, R8Uint and R8Unorm. Other formats throw before encoding.
/// Submission failures propagate after command completion; no color conversion occurs.
package func readOffscreen(_ textures: [MTLTexture], queue: MTLCommandQueue) throws -> [[UInt8]] {
    let copies = try textures.map { texture in
        let bytesPerPixel: Int
        switch texture.pixelFormat {
        case .rgba32Float: bytesPerPixel = 16
        case .rgba16Float: bytesPerPixel = 8
        case .rgba8Unorm, .bgra8Unorm, .r32Uint, .depth32Float: bytesPerPixel = 4
        case .r8Uint, .r8Unorm: bytesPerPixel = 1
        default: throw offscreenFailure("Unsupported readback pixel format: \(texture.pixelFormat.rawValue).")
        }
        let row = texture.width * bytesPerPixel
        let stride = (row + 255) & ~255
        guard let buffer = queue.device.makeBuffer(length: stride * texture.height, options: .storageModeShared)
        else { throw offscreenFailure("Could not allocate readback buffer.") }
        return (texture, buffer, row, stride)
    }
    guard let command = queue.makeCommandBuffer(), let blit = command.makeBlitCommandEncoder()
    else { throw offscreenFailure("Could not initialize readback.") }
    for (texture, buffer, _, stride) in copies {
        blit.copy(
            from: texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(),
            sourceSize: MTLSize(width: texture.width, height: texture.height, depth: 1),
            to: buffer, destinationOffset: 0, destinationBytesPerRow: stride, destinationBytesPerImage: 0)
    }
    blit.endEncoding()
    command.commit()
    command.waitUntilCompleted()
    guard command.status == .completed else { throw command.error ?? offscreenFailure("Readback failed.") }
    return copies.map { texture, buffer, row, stride in
        (0..<texture.height).flatMap { y in
            UnsafeRawBufferPointer(start: buffer.contents().advanced(by: y * stride), count: row)
        }
    }
}
