import Foundation
import simd

extension Anemone {
    func draw(_ buf: CameraRaster, _ cam: Camera, light: V3, rockTint: V3) {
        let vertices = base.vertices.map { vertex in
            let projected = buf.project(vertex.position)
            return Vtx(
                s: projected,
                lum: AnemoneBase.light(normal: vertex.normal, direction: light, depth: projected.z),
                p: .zero)
        }
        buf.measureSubmission {
            for i in stride(from: 0, to: base.indices.count, by: 3) {
                buf.tri(
                    vertices[Int(base.indices[i])], vertices[Int(base.indices[i + 1])],
                    vertices[Int(base.indices[i + 2])], mat: Mat.arm, oid: 99)
            }
        }
        let rocks = crevice.map { vertex in
            let projected = buf.project(vertex.position)
            return Vtx(
                s: projected, lum: AnemoneCrevice.light(normal: vertex.normal, direction: light, depth: projected.z),
                p: rockTint)
        }
        buf.measureSubmission {
            for i in stride(from: 0, to: rocks.count, by: 3) {
                buf.tri(rocks[i], rocks[i + 1], rocks[i + 2], mat: Mat.crevice, oid: AnemoneCrevice.owner)
            }
        }
        let n = Anemone.nodes
        let K = Anemone.sides
        var ring = [Vtx](repeating: Vtx(s: .zero, lum: 0, p: .zero), count: (n + 1) * K + 1)
        var sc = [V3](repeating: .zero, count: n)
        var cl = [Float](repeating: 0, count: n)

        let circle = (0..<K).map { j in
            let angle = Float(j) / Float(K) * TAU
            return SIMD2(cos(angle), sin(angle))
        }
        for a in 0..<arms.count {
            let arm = arms[a]
            let id = UInt16(100 + a)
            for k in 0..<n { sc[k] = buf.project(arm.pos[k]) }

            var tipDir = V3(0, 1, 0)
            var tipAxis = V3(0, 0, 0)
            var tipLight: Float = 0
            for k in 0..<n {
                let u = Float(k) / Float(n - 1)
                let ka = max(k - 1, 0), kb = min(k + 1, n - 1)
                let T = norm(arm.pos[kb] - arm.pos[ka])
                let view = norm(cam.pos - arm.pos[k])
                let e1 = norm(simd_cross(T, view), V3(1, 0, 0))
                let e2 = simd_cross(e1, T)
                // which way the arm runs on the grid, for its outline
                let ax = sc[kb].x - sc[ka].x, ay = sc[kb].y - sc[ka].y
                let al = max((ax * ax + ay * ay).squareRoot(), 1e-4)
                let axis = V3(u, ax / al, ay / al)

                let r = arm.profile[k].x
                let along = arm.profile[k].y
                let f = armFog(sc[k].z)
                let slope =
                    (arm.profile[kb].x - arm.profile[ka].x)
                    / max(simd_distance(arm.pos[kb], arm.pos[ka]), 1e-4)
                let normalScale = 1 / (1 + slope * slope).squareRoot()
                cl[k] = along * f * 0.88
                for j in 0..<K {
                    let radial = e1 * circle[j].x + e2 * circle[j].y
                    let nrm = (radial - T * slope) * normalScale
                    let shade = 0.5 + 0.62 * max(0, simd_dot(nrm, light))
                    ring[k * K + j] = Vtx(
                        s: buf.project(arm.pos[k] + radial * r),
                        lum: min(along * shade * f, 1),
                        p: axis)
                }
                if k == n - 1 {
                    tipDir = T
                    tipAxis = axis
                    tipLight = along * (0.5 + 0.62 * max(0, simd_dot(T, light)))
                    for j in 0..<K {
                        let radial = e1 * circle[j].x + e2 * circle[j].y
                        let nrm = radial * 0.72 + T * 0.694
                        let shade = 0.5 + 0.62 * max(0, simd_dot(nrm, light))
                        ring[n * K + j] = Vtx(
                            s: buf.project(arm.pos[k] + T * (r * 0.7) + radial * (r * 0.72)),
                            lum: min(along * shade * f, 1),
                            p: axis)
                    }
                }
            }

            let tip = arm.pos[n - 1] + tipDir * (arm.profile[n - 1].x * Anemone.tipLength)
            let apex = buf.project(tip)
            let apexIndex = (n + 1) * K
            ring[apexIndex] = Vtx(s: apex, lum: min(tipLight * armFog(apex.z), 1), p: tipAxis)
            buf.measureSubmission {
                for k in 0..<n {
                    for j in 0..<K {
                        let jb = (j + 1) % K
                        let v0 = k * K + j, v1 = (k + 1) * K + j
                        let v2 = k * K + jb, v3 = (k + 1) * K + jb
                        buf.tri(ring[v0], ring[v1], ring[v2], mat: Mat.arm, oid: id)
                        buf.tri(ring[v2], ring[v1], ring[v3], mat: Mat.arm, oid: id)
                    }
                }
                for j in 0..<K {
                    buf.tri(ring[n * K + j], ring[apexIndex], ring[n * K + (j + 1) % K], mat: Mat.arm, oid: id)
                }
            }

            // the centre line, a hair behind the surface
            for k in 0..<(n - 1) {
                var par = V3(Float(k) / Float(n - 1), 0, 0)
                let ax = sc[k + 1].x - sc[k].x, ay = sc[k + 1].y - sc[k].y
                let al = max((ax * ax + ay * ay).squareRoot(), 1e-4)
                par.y = ax / al
                par.z = ay / al
                let p0 = sc[k]
                let p1 = sc[k + 1]
                let lumA = cl[k], lumB = cl[k + 1]
                buf.measureSubmission { buf.filament(p0, p1, oid: id, lumA: lumA, lumB: lumB, par: par) }
            }
        }
    }
}

extension AnemoneBase {
    static func light(normal: V3, direction: V3, depth: Float) -> Float {
        (0.19 + 0.22 * max(0, simd_dot(normal, direction))) * armFog(depth)
    }
}

extension AnemoneCrevice {
    static func light(normal: V3, direction: V3, depth: Float) -> Float {
        (0.31 + 0.59 * max(0, simd_dot(normal, direction))) * armFog(depth)
    }
}
