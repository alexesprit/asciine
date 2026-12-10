import Foundation
import simd

struct Vtx {
    var s: V3  // projected coordinates for the CPU, world coordinates for Metal
    var lum: Float
    var p: V3  // material parameters, interpolated across the triangle
}

/// Which character continues a stroke running in the given grid direction.
@inline(__always) func strokeGlyph(_ dx: Float, _ dy: Float) -> UInt8 {
    let ax = abs(dx), ay = abs(dy)
    if ay < 0.42 * ax { return ch("-") }
    if ax < 0.42 * ay { return ch("|") }
    return dx * dy < 0 ? ch("/") : ch("\\")
}

/// The character grid everything is drawn into: a tiny depth-buffered
/// rasterizer whose pixels are text cells.
final class CellBuffer {
    let cols: Int
    let rows: Int
    let count: Int
    var submissionProfile: CPUFrameProfile?

    let depthEncoding: RasterDepth
    let range: RasterRange
    private let nearDepth, farDepth: Float
    private(set) var depth: [Float]
    var mat: [UInt8]
    var oid: [UInt16]
    var lum: [Float]
    var par: [V3]
    var glyph: [UInt8]  // ASCII with an optional high bit for intentional font glyphs
    var color: [V3]

    init(cols: Int, rows: Int, depth encoding: RasterDepth = .linear, range: RasterRange = RasterRange()) {
        self.depthEncoding = encoding
        self.range = range
        nearDepth = encoding.encode(range.near)
        farDepth = encoding.encode(range.far)
        self.cols = cols
        self.rows = rows
        count = cols * rows
        depth = [Float](repeating: farDepth, count: count)
        mat = [UInt8](repeating: 0, count: count)
        oid = [UInt16](repeating: 0, count: count)
        lum = [Float](repeating: 0, count: count)
        par = [V3](repeating: .zero, count: count)
        glyph = [UInt8](repeating: 0, count: count)
        color = [V3](repeating: .zero, count: count)
    }

    @inline(__always) func linearDepth(at index: Int) -> Float { depthEncoding.decode(depth[index]) }

    /// Clears visibility and presentation. Surface attributes are valid only under surface coverage.
    func clear() {
        for i in 0..<count {
            depth[i] = farDepth
            mat[i] = 0
            oid[i] = 0
            glyph[i] = 0
            color[i] = .zero
        }
    }

    /// One finished character with projected XY and encoded Z.
    @inline(__always) func plot(_ s: V3, _ g: UInt8, _ c: V3, mat material: UInt8, oid owner: UInt16) {
        guard s.x >= 0, s.y >= 0, s.x < Float(cols), s.y < Float(rows) else { return }
        let i = Int(s.y) * cols + Int(s.x)
        if s.z >= depth[i] { return }
        depth[i] = s.z
        mat[i] = material
        oid[i] = owner
        glyph[i] = g
        color[i] = c
    }

    private func strokeSamples(_ a: V3, dx: Float, dy: Float) -> (count: Int, visible: ClosedRange<Int>)? {
        guard dx.isFinite && dy.isFinite else { return nil }
        let span = max(abs(dx), abs(dy))
        // Beyond this span Float can no longer distinguish adjacent sample indices.
        guard span <= 16_777_216 else { return nil }
        let n = max(Int(span.rounded(.up)), 1)
        if span <= 4000 { return (n, 0...n) }

        // Limit work to the viewport while preserving the original sample phase.
        let horizontal = abs(dx) >= abs(dy)
        let origin = horizontal ? a.x : a.y
        let delta = horizontal ? dx : dy
        let limit = Float(horizontal ? cols : rows)
        let t0 = -origin / delta
        let t1 = (limit - origin) / delta
        let first = max(0, min(t0, t1)), last = min(1, max(t0, t1))
        guard first <= last else { return nil }
        let lower = max(0, Int((first * Float(n)).rounded(.down)) - 2)
        let upper = min(n, Int((last * Float(n)).rounded(.up)) + 2)
        return (n, lower...upper)
    }

    /// A stroke between two projected points, drawn with the character that
    /// follows its direction.
    func stroke(
        _ a: V3, _ b: V3, _ c: V3, mat material: UInt8, oid owner: UInt16, glyph g: UInt8 = 0
    ) {
        let dx = b.x - a.x, dy = b.y - a.y
        guard let (n, visible) = strokeSamples(a, dx: dx, dy: dy) else { return }
        let gl = g != 0 ? g : strokeGlyph(dx, dy)
        let za = depthEncoding.encode(a.z), zb = depthEncoding.encode(b.z)
        for k in visible {
            let t = Float(k) / Float(n)
            plot(
                V3(a.x + dx * t, a.y + dy * t, max(nearDepth, za + (zb - za) * t)), gl, c, mat: material,
                oid: owner)
        }
    }

    /// A thin line that belongs to a shaded object (keeps tentacles that are
    /// narrower than one cell from breaking up).
    func thread(
        _ a: V3, _ b: V3, mat m: UInt8, oid id: UInt16, lumA: Float, lumB: Float, par p: V3, bias: Float
    ) {
        let dx = b.x - a.x, dy = b.y - a.y
        guard let (n, visible) = strokeSamples(a, dx: dx, dy: dy) else { return }
        let za = depthEncoding.encode(a.z), zb = depthEncoding.encode(b.z)
        for k in visible {
            let t = Float(k) / Float(n)
            let x = a.x + dx * t, y = a.y + dy * t
            guard x >= 0, y >= 0, x < Float(cols), y < Float(rows) else { continue }
            let i = Int(y) * cols + Int(x)
            let z = depthEncoding.biased(za + (zb - za) * t, by: bias, in: range)
            if z >= depth[i] { continue }
            depth[i] = z
            mat[i] = m
            oid[i] = id
            lum[i] = lumA + (lumB - lumA) * t
            par[i] = p
        }
    }

    /// Samples a filled triangle at cell centers using screen-affine barycentric weights.
    /// Each vertex carries grid x/y and encoded z. Luminance and scene parameters are
    /// interpolated as submitted, including any weights applied by the scene before rasterization.
    func tri(_ a: Vtx, _ b: Vtx, _ c: Vtx, mat m: UInt8, oid id: UInt16) {
        let x0 = a.s.x, y0 = a.s.y, x1 = b.s.x, y1 = b.s.y, x2 = c.s.x, y2 = c.s.y
        let area = (x1 - x0) * (y2 - y0) - (x2 - x0) * (y1 - y0)
        if !(abs(area) > 1e-5) || !area.isFinite { return }
        let minX = min(x0, min(x1, x2)), maxX = max(x0, max(x1, x2))
        let minY = min(y0, min(y1, y2)), maxY = max(y0, max(y1, y2))
        if maxX < 0 || maxY < 0 || minX > Float(cols) || minY > Float(rows) { return }
        let c0 = max(0, Int((max(minX, -1) - 0.5).rounded(.up)))
        let c1 = min(cols - 1, Int((min(maxX, Float(cols) + 1) - 0.5).rounded(.down)))
        let r0 = max(0, Int((max(minY, -1) - 0.5).rounded(.up)))
        let r1 = min(rows - 1, Int((min(maxY, Float(rows) + 1) - 0.5).rounded(.down)))
        if c0 > c1 || r0 > r1 { return }
        let za = a.s.z, zb = b.s.z, zc = c.s.z
        let inv = 1 / area
        let e: Float = -1e-4
        for r in r0...r1 {
            let py = Float(r) + 0.5
            for cc in c0...c1 {
                let px = Float(cc) + 0.5
                let w0 = ((x1 - px) * (y2 - py) - (x2 - px) * (y1 - py)) * inv
                let w1 = ((x2 - px) * (y0 - py) - (x0 - px) * (y2 - py)) * inv
                let w2 = 1 - w0 - w1
                if w0 < e || w1 < e || w2 < e { continue }
                // Coverage permits small negative edge weights. Keep tested depth inside the near plane.
                let z = max(nearDepth, w0 * za + w1 * zb + w2 * zc)
                let i = r * cols + cc
                if z >= depth[i] { continue }
                depth[i] = z
                mat[i] = m
                oid[i] = id
                lum[i] = w0 * a.lum + w1 * b.lum + w2 * c.lum
                par[i] = a.p * w0 + b.p * w1 + c.p * w2
            }
        }
    }
}
