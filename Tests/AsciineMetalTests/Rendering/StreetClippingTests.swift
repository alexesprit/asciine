import Metal
import Testing

@testable import AsciineEngine

extension MetalTests {
    @Test func streetRasterClipsAgainstItsNativeNearPlane() throws {
        let library = try ShaderLibrary.load(GridProgram(libraryName: "OceanDrive").libraryName, device: device)
        let frame = try StreetClippingFixture(device: device, library: library)
        let grid = try GPURenderer(device: device, width: 8, height: 8, library: library)
        let queue = try #require(device.makeCommandQueue())
        let command = try #require(queue.makeCommandBuffer())
        try #require(
            grid.encode(
                frame, layout: HUDLayout(), compactGlow: true, command: command, timings: nil,
                cpuProfile: nil))
        command.commit()
        try complete(command)
        let layers = try readOffscreen([grid.tags, grid.depth], queue: queue)
        let tags = words(layers[0])
        // Homogeneous clipping intersects the triangle at y = 4.
        #expect(tags[2 * 8 + 3] == 0)
        #expect(tags[5 * 8 + 3] == 0x123402)
        #expect(!tags.contains(0x234502))
        let depth = Float(bitPattern: words(layers[1])[5 * 8 + 3])
        // At row center 5.5, reciprocal distance is 40 - 30 * (5.5 / 6).
        let expected = Float(1 / (64 * (40 - 30 * (5.5 / 6))))
        #expect(depth.isFinite && abs(depth - expected) < 0.0000001, "depth \(depth), expected \(expected)")
    }
}

private final class StreetClippingFixture: GridFrame {
    private struct Vertex {
        let position: V3
        let attributes = SIMD4<Float>(0.25, 0.5, 0.75, 1)
        let tag: UInt32
    }

    private struct Face {
        let normal = V3(0, 1, 0)
        let part: Int32 = -1
        let twoSided: UInt32 = 0
    }

    private struct Instance {
        let pose = VehiclePose.identity
        let owner: UInt32 = 0
        let tailIntensity: Float = 0
    }

    let resolve: MTLComputePipelineState
    private let raster: MTLRenderPipelineState
    private let mesh: IndexedBuffers
    private let unused: MTLBuffer

    init(device: MTLDevice, library: MTLLibrary) throws {
        resolve = try library.computePipeline("oceanDrive_resolve")
        raster = try gridPipeline("oceanDrive", device: device, library: library)
        // Screen positions (4,0), (0,6), (8,6) with focal length four.
        let crossing = [V3(0, 0.025, -0.025), V3(-0.1, -0.05, -0.1), V3(0.1, -0.05, -0.1), .zero]
        let hidden = [V3(0, 0.025, -0.025), V3(-0.025, -0.0125, -0.025), V3(0.025, -0.0125, -0.025), .zero]
        let vertices =
            crossing.map { Vertex(position: $0, tag: 0x123402) }
            + hidden.map { Vertex(position: $0, tag: 0x234502) }
        mesh = try #require(IndexedBuffers(device: device, vertices: vertices, indices: [0, 1, 2, 4, 5, 6]))
        unused = try #require(device.makeBuffer(length: 48))
    }

    func draw(on encoder: MTLRenderCommandEncoder) {
        let camera = Camera(pos: .zero, focal: 4, aspect: 1, cx: 4, cy: 4)
        var matrix = gridProjection(camera, cols: 8, rows: 8)
        var zeros = SIMD4<Float>.zero
        var tint = SIMD4<Float>(1, 1, 1, 0)
        let faces = [Face(), Face()]
        var car = Instance()
        encoder.setRenderPipelineState(raster)
        encoder.setVertexBytes(&matrix, length: MemoryLayout.size(ofValue: matrix), index: 0)
        encoder.setVertexBytes(&zeros, length: 16, index: 2)
        faces.withUnsafeBytes { encoder.setVertexBytes($0.baseAddress!, length: $0.count, index: 3) }
        encoder.setVertexBuffer(unused, offset: 0, index: 4)
        withUnsafeBytes(of: &car) {
            encoder.setVertexBytes($0.baseAddress!, length: MemoryLayout<Instance>.stride, index: 5)
        }
        encoder.setVertexBytes(&zeros, length: 16, index: 6)
        encoder.setVertexBytes(&tint, length: 16, index: 7)
        encoder.setVertexBytes(&zeros, length: 16, index: 8)
        mesh.draw(on: encoder)
    }

    func bindResolve(_ encoder: MTLComputeCommandEncoder) {
        var weather = SIMD4<UInt32>(0, 1, 1, 0)
        var zero: UInt32 = 0
        encoder.setBytes(&weather, length: 16, index: 0)
        encoder.setBuffer(unused, offset: 0, index: 1)
        encoder.setBytes(&zero, length: 4, index: 2)
        encoder.setBytes(&zero, length: 4, index: 3)
        encoder.setBuffer(unused, offset: 0, index: 4)
    }
}
