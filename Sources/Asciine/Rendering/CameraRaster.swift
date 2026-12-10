import simd

/// Project and submit CPU primitives with affine screen-space surface attributes.
struct CameraRaster {
    let buffer: CellBuffer
    let camera: Camera

    private var range: RasterRange { buffer.range }

    @inline(__always) func project(_ point: V3) -> V3 {
        camera.projectView(camera.viewPosition(point), near: range.near)
    }

    private func view(_ vertex: Vtx) -> Vtx {
        Vtx(s: camera.viewFromProjected(vertex.s, near: range.near), lum: vertex.lum, p: vertex.p)
    }

    private func screen(_ vertex: Vtx) -> Vtx {
        Vtx(s: camera.projectView(vertex.s, near: range.near), lum: vertex.lum, p: vertex.p)
    }

    private func intersection(_ a: Vtx, _ b: Vtx, fraction: Float, plane: Float, affine: Bool) -> Vtx {
        var position = lerp(a.s, b.s, fraction)
        position.z = plane
        // Normalizing the projected edge gives the second endpoint weight t * wB / wCut.
        // This preserves the screen-affine attribute across clipping. Detail endpoints follow the 3D edge.
        let attributeFraction = affine && !camera.orthographic ? fraction * b.s.z / plane : fraction
        return Vtx(s: position, lum: lerp(a.lum, b.lum, attributeFraction), p: lerp(a.p, b.p, attributeFraction))
    }

    @inline(__always) private func encoded(_ vertex: Vtx) -> Vtx {
        var vertex = vertex
        vertex.s.z = buffer.depthEncoding.encode(vertex.s.z)
        return vertex
    }

    /// Clips vertices whose x/y are grid coordinates and whose z is forward depth.
    /// Encodes depth after clipping. The submitted luminance and parameters remain screen-affine.
    func tri(_ a: Vtx, _ b: Vtx, _ c: Vtx, mat: UInt8, oid: UInt16) {
        let first = min(a.s.z, b.s.z, c.s.z), last = max(a.s.z, b.s.z, c.s.z)
        guard last >= range.near && first < range.far else { return }
        if first >= range.near && last < range.far {
            buffer.tri(encoded(a), encoded(b), encoded(c), mat: mat, oid: oid)
            return
        }

        var polygon = [view(a), view(b), view(c)]
        if first < range.near {
            polygon = clipped(polygon, to: RasterPlane(z: range.near))
        }
        if last >= range.far {
            polygon = clipped(polygon, to: RasterPlane(z: range.far, isNear: false))
        }
        guard polygon.count >= 3 else { return }
        let vertices = polygon.map { encoded(screen($0)) }
        for index in 2..<vertices.count {
            buffer.tri(vertices[0], vertices[index - 1], vertices[index], mat: mat, oid: oid)
        }
    }

    private func clipped(_ polygon: [Vtx], to plane: RasterPlane) -> [Vtx] {
        plane.clip(polygon, depth: { $0.s.z }) { a, b, t in
            intersection(a, b, fraction: t, plane: plane.z, affine: true)
        }
    }

    /// Clips a detail segment in view space and returns grid x/y with unencoded forward z.
    func segment(_ a: Vtx, _ b: Vtx) -> (Vtx, Vtx)? {
        if range.contains(a.s.z) && range.contains(b.s.z) { return (a, b) }
        guard max(a.s.z, b.s.z) >= range.near && min(a.s.z, b.s.z) < range.far else { return nil }
        var av = view(a), bv = view(b)
        for plane in [RasterPlane(z: range.near), RasterPlane(z: range.far, isNear: false)] {
            let insideA = plane.contains(av.s.z), insideB = plane.contains(bv.s.z)
            guard insideA || insideB else { return nil }
            if insideA != insideB {
                let t = plane.fraction(from: av.s.z, to: bv.s.z)
                let cut = intersection(av, bv, fraction: t, plane: plane.z, affine: false)
                if insideA { bv = cut } else { av = cut }
            }
        }
        return (screen(av), screen(bv))
    }

    func stroke(
        _ a: V3, _ b: V3, _ color: V3, mat: UInt8, oid: UInt16,
        explicitDirection: Bool = false
    ) {
        guard let (a, b) = segment(Vtx(s: a, lum: 0, p: .zero), Vtx(s: b, lum: 0, p: .zero)) else { return }
        let glyph = explicitDirection ? strokeGlyph(b.s.x - a.s.x, b.s.y - a.s.y) | explicitGlyphBit : 0
        buffer.stroke(a.s, b.s, color, mat: mat, oid: oid, glyph: glyph)
    }

    func plot(_ point: V3, _ glyph: UInt8, _ color: V3, mat: UInt8, oid: UInt16, bias: Float = 0) {
        guard range.contains(point.z) else { return }
        let z = buffer.depthEncoding.biased(buffer.depthEncoding.encode(point.z), by: bias, in: range)
        buffer.plot(V3(point.x, point.y, z), glyph, color, mat: mat, oid: oid)
    }
}
