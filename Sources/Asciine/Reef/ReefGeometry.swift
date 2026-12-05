import simd

enum Mat {
    static let empty: UInt8 = 0
    static let direct: UInt8 = 1  // glyph and colour already final
    static let body: UInt8 = 2  // fish skin, shaded later from local coordinates
    static let arm: UInt8 = 3  // anemone tentacle
}

// Geometry submission used by the CPU reference renderer.
protocol ReefGeometry {
    static var usesWorldSpace: Bool { get }
    var submissionProfile: CPUFrameProfile? { get }
    func spine(_: [V3]) -> Int
    func mesh(_: [Vtx], mat _: UInt8, oid _: UInt16) -> Int
    func face(_ a: Int, _ b: Int, _ c: Int, in vertices: [Vtx], base _: Int, mat: UInt8, oid: UInt16)
    func mark(_ p: V3, _ g: UInt8, _ c: V3, bias: Float)
    func line(_ a: V3, _ b: V3, _ c: V3)
    func filament(_ a: V3, _ b: V3, oid: UInt16, lumA: Float, lumB: Float, par: V3)
}

extension ReefGeometry {
    @inline(__always) func measureSubmission<T>(_ submit: () -> T) -> T {
        guard let profile = submissionProfile else { return submit() }
        let start = threadCPUTime()
        let result = submit()
        let duration = threadCPUTime() - start
        if Self.usesWorldSpace { profile.preparation += duration } else { profile.softwareRaster += duration }
        return result
    }

    @inline(__always) func position(_ p: V3, _ cam: Camera) -> V3 {
        Self.usesWorldSpace ? p : cam.project(p)
    }

    @inline(__always) func eyeDepth(_ p: V3, _ position: V3, _ cam: Camera) -> Float {
        Self.usesWorldSpace ? max(simd_dot(p - cam.pos, cam.fwd), 0.05) : position.z
    }
}

extension CellBuffer: ReefGeometry {
    static var usesWorldSpace: Bool { false }

    @inline(__always) func spine(_: [V3]) -> Int { 0 }

    @inline(__always) func mesh(_: [Vtx], mat _: UInt8, oid _: UInt16) -> Int { 0 }

    @inline(__always) func face(
        _ a: Int, _ b: Int, _ c: Int, in vertices: [Vtx], base _: Int,
        mat: UInt8, oid: UInt16
    ) {
        tri(vertices[a], vertices[b], vertices[c], mat: mat, oid: oid)
    }

    @inline(__always) func mark(_ p: V3, _ g: UInt8, _ c: V3, bias: Float) {
        plot(V3(p.x, p.y, p.z + bias), g, c, mat: Mat.direct, oid: 0)
    }

    @inline(__always) func line(_ a: V3, _ b: V3, _ c: V3) { stroke(a, b, c, mat: Mat.direct, oid: 0) }

    @inline(__always) func filament(_ a: V3, _ b: V3, oid: UInt16, lumA: Float, lumB: Float, par: V3) {
        thread(
            V3(a.x, a.y, a.z + 0.01), V3(b.x, b.y, b.z + 0.01),
            mat: Mat.arm, oid: oid, lumA: lumA, lumB: lumB, par: par)
    }
}

/// Things further from the eye sink into the dark water.
@inline(__always) func fog(_ z: Float) -> Float { clampf(1 - (z - 4.7) * 0.3, 0.3, 1) }
@inline(__always) func armFog(_ z: Float) -> Float { clampf(1.04 - (z - 4.9) * 0.36, 0.36, 1) }

let lightDir: V3 = norm(V3(-0.3, 0.9, 0.35))
/// The light the anemone's arms are shaded with comes more from the side,
/// so that each arm is round rather than flat.
let sideLight: V3 = norm(V3(-0.75, 0.5, 0.45))
