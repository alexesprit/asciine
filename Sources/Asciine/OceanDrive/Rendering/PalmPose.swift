import simd

extension OceanDriveScene {
    var palmParts: [PalmPart] {
        var parts = Array(
            repeating: PalmPart(pivotAndPhase: .zero, axisAndPhase: .zero, inverseHeight: -1),
            count: geometry.verticesByPalmPart.count)
        for palm in geometry.palms {
            parts[palm.upperTrunk] = PalmPart(
                pivotAndPhase: SIMD4(palm.hinge, palm.phase), axisAndPhase: .zero,
                inverseHeight: 1 / (palm.crown.y - palm.hinge.y))
            for frond in palm.fronds {
                parts[frond.part] = PalmPart(
                    pivotAndPhase: SIMD4(palm.crown, palm.phase), axisAndPhase: SIMD4(frond.axis, frond.phase),
                    inverseHeight: 0)
            }
        }
        return parts
    }

    /// CPU reference for the Metal vertex shader. Pose in world space before projection.
    func posePalms(_ write: (Int, OceanDriveIndexedMesh.Vertex) -> Void) {
        let t = time
        let strength = windIntensity * smooth(0, 2, t)
        let breeze = weather.wind
        func pose(_ part: Int, origin: V3, shift: V3, linear: simd_float3x3) {
            // The inverse transpose also handles the upper trunk's non-rigid shear.
            let normals = linear.inverse.transpose
            let delta = linear - matrix_identity_float3x3
            for i in geometry.verticesByPalmPart[part] {
                let v = geometry.mesh.vertices[i]
                let position = v.position + shift + delta * (v.position - origin)
                write(
                    i, .init(position: position, normal: norm(normals * v.normal), deformationPart: v.deformationPart))
            }
        }
        for palm in geometry.palms {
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
                pose(frond.part, origin: palm.crown, shift: drift, linear: turn)
            }
        }
    }
}

// Swift/Metal layout for immutable world-space rig inputs.
struct PalmPart {
    // periphery:ignore - Read by the Ocean Drive Metal shaders.
    let pivotAndPhase: SIMD4<Float>
    // periphery:ignore - Frond rotation axis and phase.
    let axisAndPhase: SIMD4<Float>
    // periphery:ignore - Upper trunk inverse height, zero for a frond.
    let inverseHeight: Float
}
