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
