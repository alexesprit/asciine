import simd

/// Each range indexes immutable rest vertices. Bend is a shear about the hinge:
/// its ring stays fixed and the upper ring follows the crown without opening seams.
struct PalmRig {
    struct Frond {
        let vertices: Range<Int>
        let axis: V3
        let phase: Float
    }

    let phase: Float
    let crown, hinge: V3
    let upperTrunk: Range<Int>
    var fronds: [Frond] = []

    var movingVertices: Range<Int> {
        upperTrunk.lowerBound..<(fronds.last?.vertices.upperBound ?? upperTrunk.upperBound)
    }
}

extension BoulevardScene {
    /// CPU reference for the Metal vertex shader. Pose in world space before projection.
    func posePalms(_ write: (Int, BoulevardSurface) -> Void) {
        let t = time
        let strength = windIntensity * smooth(0, 2, t)
        let breeze = weather.wind
        func pose(_ range: Range<Int>, origin: V3, shift: V3, linear: simd_float3x3) {
            // The inverse transpose also handles the upper trunk's non-rigid shear.
            let normals = linear.inverse.transpose
            let delta = linear - matrix_identity_float3x3
            for i in stride(from: range.lowerBound, to: range.upperBound, by: 4) {
                let normal = norm(normals * world.vertices[i].normal)
                for j in i..<i + 4 {
                    let v = world.vertices[j]
                    let position = v.position + shift + delta * (v.position - origin)
                    write(
                        j,
                        BoulevardSurface(
                            v, position: position, normal: normal, midpoint: position, environment: environment))
                }
            }
        }
        for palm in world.palms {
            let bend = strength * (0.10 + 0.027 * sin(0.68 * t + palm.phase))
            let drift = bend * V3(breeze.x, 0, breeze.y)
            var shear = matrix_identity_float3x3
            shear.columns.1 += drift / (palm.crown.y - palm.hinge.y)
            pose(palm.upperTrunk, origin: palm.hinge, shift: .zero, linear: shear)
            for frond in palm.fronds {
                let response = simd_dot(V3(breeze.x, 0, breeze.y), simd_cross(V3(0, 1, 0), frond.axis))
                let angle =
                    strength * response
                    * (0.038 + (0.045 * sin(0.94 * t + frond.phase) + 0.018 * sin(1.39 * t + 2 * frond.phase)))
                let turn = simd_float3x3(simd_quatf(angle: angle, axis: frond.axis))
                pose(frond.vertices, origin: palm.crown, shift: drift, linear: turn)
            }
        }
    }
}
