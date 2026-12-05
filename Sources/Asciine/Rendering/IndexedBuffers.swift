import Metal
import simd

struct IndexedBuffers {
    let vertices, indices: MTLBuffer
    let count: Int

    init?<Vertex: BitwiseCopyable>(device: MTLDevice, vertices source: [Vertex], indices elements: [UInt32]) {
        guard
            let vertices = device.makeBuffer(
                bytes: source, length: source.count * MemoryLayout<Vertex>.stride),
            let indices = device.makeBuffer(
                bytes: elements, length: elements.count * MemoryLayout<UInt32>.stride)
        else { return nil }
        self.vertices = vertices
        self.indices = indices
        count = elements.count
    }

    func draw(on encoder: MTLRenderCommandEncoder) {
        encoder.setVertexBuffer(vertices, offset: 0, index: 1)
        draw(0..<count, on: encoder)
    }

    /// Submit a range after the caller binds the vertex buffer.
    func draw(_ range: Range<Int>, on encoder: MTLRenderCommandEncoder) {
        precondition(range.lowerBound >= 0 && range.upperBound <= count)
        encoder.drawTriangles(indices: indices, range: range)
    }
}

extension MTLRenderCommandEncoder {
    func drawTriangles(indices: MTLBuffer, range: Range<Int>) {
        drawIndexedPrimitives(
            type: .triangle, indexCount: range.count, indexType: .uint32, indexBuffer: indices,
            indexBufferOffset: range.lowerBound * MemoryLayout<UInt32>.stride)
    }
}

func gridProjection(_ cam: Camera, cols: Int, rows: Int) -> simd_float4x4 {
    func row(_ direction: V3) -> SIMD4<Float> {
        SIMD4(direction, -simd_dot(direction, cam.pos))
    }
    let x = row(cam.right * (2 * cam.focal * cam.aspect / Float(cols)))
    let y = row(cam.up * (2 * cam.focal / Float(rows)))
    let depth = row(cam.fwd)
    let w = cam.orthographic ? SIMD4<Float>(0, 0, 0, 1) : depth
    // The raster vertex function maps forward distance to the grid depth range.
    return simd_float4x4(rows: [
        x + w * (2 * cam.cx / Float(cols) - 1), y + w * (1 - 2 * cam.cy / Float(rows)), depth, w,
    ])
}
