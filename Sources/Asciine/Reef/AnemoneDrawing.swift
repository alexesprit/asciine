import Foundation
import simd

extension Anemone {
    func draw<G: ReefGeometry>(_ buf: G, _ cam: Camera) {
        let n = Anemone.nodes
        let K = 8
        var ring = [Vtx](repeating: Vtx(s: .zero, lum: 0, p: .zero), count: (n + 1) * K + 1)
        var sc = [V3](repeating: .zero, count: n)
        var cl = [Float](repeating: 0, count: n)

        for a in 0..<arms.count {
            let arm = arms[a]
            let id = UInt16(100 + a)
            let spine = buf.measureSubmission { buf.spine(arm.pos) }
            if !G.usesWorldSpace {
                for k in 0..<n { sc[k] = cam.project(arm.pos[k]) }
            }

            var tipDir = V3(0, 1, 0)
            var tipAxis = V3(0, 0, 0)
            for k in 0..<n {
                let u = Float(k) / Float(n - 1)
                let ka = max(k - 1, 0), kb = min(k + 1, n - 1)
                let T = norm(arm.pos[kb] - arm.pos[ka])
                let view = norm(cam.pos - arm.pos[k])
                let e1 = norm(simd_cross(T, view), V3(1, 0, 0))
                let e2 = simd_cross(e1, T)
                // which way the arm runs on the grid, for its outline
                let axis: V3
                if G.usesWorldSpace {
                    axis = V3(u, Float(spine + ka), Float(spine + kb))
                } else {
                    let ax = sc[kb].x - sc[ka].x, ay = sc[kb].y - sc[ka].y
                    let al = max((ax * ax + ay * ay).squareRoot(), 1e-4)
                    axis = V3(u, ax / al, ay / al)
                }

                let bulb = 0.2 * exp(-pow((u - 0.9) / 0.09, 2))
                let r = arm.rad * (1 - 0.28 * u + bulb)
                let along = 0.08 + 0.92 * smooth(0.02, 0.72, u)
                let f = armFog(buf.eyeDepth(arm.pos[k], sc[k], cam))
                cl[k] = along * arm.bright * f * 0.9
                for j in 0..<K {
                    let ang = Float(j) / Float(K) * TAU
                    let nrm = e1 * cos(ang) + e2 * sin(ang)
                    let shade = 0.5 + 0.62 * max(0, simd_dot(nrm, sideLight))
                    ring[k * K + j] = Vtx(
                        s: buf.position(arm.pos[k] + nrm * r, cam),
                        lum: min(along * shade * arm.bright * f, 1),
                        p: axis)
                }
                if k == n - 1 {
                    tipDir = T
                    tipAxis = axis
                    // one more, smaller ring to round the tip off
                    for j in 0..<K {
                        let ang = Float(j) / Float(K) * TAU
                        let nrm = e1 * cos(ang) + e2 * sin(ang)
                        ring[n * K + j] = Vtx(
                            s: buf.position(arm.pos[k] + T * (r * 0.7) + nrm * (r * 0.72), cam),
                            lum: arm.bright * f * 0.9,
                            p: axis)
                    }
                }
            }

            let rTip = arm.rad * 0.92
            let tip = arm.pos[n - 1] + tipDir * (rTip * 1.15)
            let apex = buf.position(tip, cam)
            let apexIndex = (n + 1) * K
            ring[apexIndex] = Vtx(s: apex, lum: arm.bright * armFog(buf.eyeDepth(tip, apex, cam)), p: tipAxis)
            buf.measureSubmission {
                let base = buf.mesh(ring, mat: Mat.arm, oid: id)
                for k in 0..<n {
                    for j in 0..<K {
                        let jb = (j + 1) % K
                        let v0 = k * K + j, v1 = (k + 1) * K + j
                        let v2 = k * K + jb, v3 = (k + 1) * K + jb
                        buf.face(v0, v1, v2, in: ring, base: base, mat: Mat.arm, oid: id)
                        buf.face(v2, v1, v3, in: ring, base: base, mat: Mat.arm, oid: id)
                    }
                }
                for j in 0..<K {
                    buf.face(n * K + j, apexIndex, n * K + (j + 1) % K, in: ring, base: base, mat: Mat.arm, oid: id)
                }
            }

            // the centre line, a hair behind the surface
            for k in 0..<(n - 1) {
                var par = V3(Float(k) / Float(n - 1), 0, 0)
                if !G.usesWorldSpace {
                    let ax = sc[k + 1].x - sc[k].x, ay = sc[k + 1].y - sc[k].y
                    let al = max((ax * ax + ay * ay).squareRoot(), 1e-4)
                    par.y = ax / al
                    par.z = ay / al
                }
                let p0 = G.usesWorldSpace ? arm.pos[k] : sc[k]
                let p1 = G.usesWorldSpace ? arm.pos[k + 1] : sc[k + 1]
                let lumA = cl[k], lumB = cl[k + 1]
                buf.measureSubmission { buf.filament(p0, p1, oid: id, lumA: lumA, lumB: lumB, par: par) }
            }
        }
    }
}
