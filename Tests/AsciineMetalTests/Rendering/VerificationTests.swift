import AsciineRenderToolSupport
import Foundation
import Metal
import Testing

struct ParityValidationTests {
    @Test func rasterNumericsRejectCorruptionAndPreserveBackground() throws {
        try validateRasterSample(material: 2, rawDepth: 0.5, depth: 2, lighting: 0.7)
        #expect(try parityDelta(2, 2) == 0)
        #expect(try parityDelta(2, 2.1) > 0.015)
        #expect(try parityDelta(0.7, 0.71) > 0.0001)
        for invalid in [Float.nan, .infinity, -.infinity] {
            #expect(throws: (any Error).self) {
                try validateRasterSample(material: 2, rawDepth: invalid, depth: 2, lighting: 0.7)
            }
            #expect(throws: (any Error).self) {
                try validateRasterSample(material: 2, rawDepth: 0.5, depth: invalid, lighting: 0.7)
            }
            #expect(throws: (any Error).self) {
                try validateRasterSample(material: 2, rawDepth: 0.5, depth: 2, lighting: invalid)
            }
            #expect(throws: (any Error).self) { try parityDelta(invalid, 2) }
            #expect(throws: (any Error).self) { try parityDelta(2, invalid) }
        }
        // Empty cells may contain far-depth infinity and stale attributes; direct color has no lighting.
        try validateRasterSample(material: 0, rawDepth: .infinity, depth: .infinity, lighting: .nan)
        try validateRasterSample(material: 1, rawDepth: 0.5, depth: 2, lighting: .nan)
    }

    @Test func spheresComparisonsObserveTheHighOwnerByte() {
        let cpu = [UInt16](repeating: 0x1234, count: 9)
        // Literal R32Uint bytes: material 2, owner 0x1234 / 0x5634, unused byte 0.
        let valid = Array(repeating: [UInt8](arrayLiteral: 2, 0x34, 0x12, 0), count: 9).flatMap { $0 }
        let changed = Array(repeating: [UInt8](arrayLiteral: 2, 0x34, 0x56, 0), count: 9).flatMap { $0 }
        #expect(rasterOwner(valid, cell: 0) == 0x1234)
        #expect(rasterOwner(changed, cell: 0) == 0x5634)
        #expect(spheresOwnerChanges(cpu, tags: valid) == 0)
        #expect(spheresOwnerChanges(cpu, tags: changed) > 3)
        #expect(spanningOwnerTouchesEdge(cpu, tags: valid, cell: 4, cols: 3, rows: 3))
        #expect(!spanningOwnerTouchesEdge(cpu, tags: changed, cell: 4, cols: 3, rows: 3))
    }
}

@Suite(
    .serialized, .enabled(if: ProcessInfo.processInfo.environment["ASCIINE_RUN_METAL"] == "1", "Run make test-metal"))
struct MetalReadbackTests {
    @Test func nativeBytesSurvivePaddedMultipleRows() throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let queue = try #require(device.makeCommandQueue())
        // Independently specified IEEE encodings: half (1, -2, 0.5, 0), float (1, -2, 0.5, 0).
        let formats: [(MTLPixelFormat, [UInt8], Int)] = [
            (.rgba8Unorm, [13, 27, 193, 241], 65), (.bgra8Unorm, [19, 37, 211, 251], 3),
            (.r32Uint, [0x12, 0x34, 0x56, 0x78], 3), (.depth32Float, [0, 0, 0, 0x3F], 3),
            (.rgba16Float, [0, 0x3C, 0, 0xC0, 0, 0x38, 0, 0], 3),
            (.rgba32Float, [0, 0, 0x80, 0x3F, 0, 0, 0, 0xC0, 0, 0, 0, 0x3F, 0, 0, 0, 0], 3),
            (.r8Uint, [17], 257), (.r8Unorm, [39], 3),
        ]
        for (format, pixel, width) in formats {
            let height = 3, row = width * pixel.count
            let stride = (row + 255) & ~255
            var source = [UInt8](repeating: 0xEE, count: stride * height)
            var expected: [UInt8] = []
            for y in 0..<height {
                for x in 0..<width {
                    var value = pixel
                    // Change neighboring pixels and rows while retaining valid finite float encodings.
                    value[0] = UInt8((Int(pixel[0]) + x + y * 11) % 256)
                    source.replaceSubrange(
                        (y * stride + x * pixel.count)..<(y * stride + (x + 1) * pixel.count), with: value)
                    expected += value
                }
            }
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: format, width: width, height: height, mipmapped: false)
            descriptor.storageMode = .private
            let texture = try #require(device.makeTexture(descriptor: descriptor))
            let buffer = try #require(
                device.makeBuffer(bytes: source, length: source.count, options: .storageModeShared))
            let command = try #require(queue.makeCommandBuffer())
            let blit = try #require(command.makeBlitCommandEncoder())
            blit.copy(
                from: buffer, sourceOffset: 0, sourceBytesPerRow: stride, sourceBytesPerImage: stride * height,
                sourceSize: MTLSize(width: width, height: height, depth: 1), to: texture,
                destinationSlice: 0, destinationLevel: 0, destinationOrigin: MTLOrigin())
            blit.endEncoding()
            command.commit()
            command.waitUntilCompleted()
            try #require(command.status == .completed, "\(String(describing: command.error))")
            #expect(try readOffscreen([texture], queue: queue) == [expected], "Format \(format.rawValue)")
        }
        let unsupported = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rg8Unorm, width: 3, height: 2, mipmapped: false)
        let texture = try #require(device.makeTexture(descriptor: unsupported))
        #expect(throws: (any Error).self) { try readOffscreen([texture], queue: queue) }
    }
}
