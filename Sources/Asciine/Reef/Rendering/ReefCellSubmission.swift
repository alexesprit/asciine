import simd

enum Mat {
    static let empty: UInt8 = 0
    static let direct: UInt8 = 1  // glyph and colour already final
    static let body: UInt8 = 2  // fish skin, shaded later from local coordinates
    static let arm: UInt8 = 3  // anemone tentacle
    static let crevice: UInt8 = 4
}

extension CellBuffer {
    @inline(__always) func measureSubmission(_ submit: () -> Void) {
        guard let profile = submissionProfile else { return submit() }
        let start = threadCPUTime()
        submit()
        profile.softwareRaster += threadCPUTime() - start
    }
}

extension CameraRaster {
    @inline(__always) func measureSubmission(_ submit: () -> Void) { buffer.measureSubmission(submit) }

    @inline(__always) func mark(_ p: V3, _ g: UInt8, _ c: V3, bias: Float) {
        plot(p, g, c, mat: Mat.direct, oid: 0, bias: bias)
    }

    @inline(__always) func line(_ a: V3, _ b: V3, _ c: V3) { stroke(a, b, c, mat: Mat.direct, oid: 0) }

    @inline(__always) func filament(_ a: V3, _ b: V3, oid: UInt16, lumA: Float, lumB: Float, par: V3) {
        guard let (start, end) = segment(Vtx(s: a, lum: lumA, p: par), Vtx(s: b, lum: lumB, p: par)) else { return }
        let delta = SIMD2(end.s.x - start.s.x, end.s.y - start.s.y)
        let direction = delta / max(simd_length(delta), 1e-4)
        let parameters = V3(par.x, direction.x, direction.y)
        buffer.thread(
            start.s, end.s, mat: Mat.arm, oid: oid, lumA: start.lum, lumB: end.lum, par: parameters, bias: 0.01)
    }
}
