import Foundation
import simd

/// Angular radiance, normalized so the projected hemisphere integral is pi.
/// Geometry supplies the normal; tangent is expressed in the emitter mesh's coordinates.
struct TraceAngularEmission {
    private(set) var tangent: V3
    let lobe: SIMD4<Float>  // cos(aim), sin(aim), exponent, transverse sharpness
    let normalization: Float

    init(tangent: V3, aimDegrees: Float, exponent: Float, transverseSharpness: Float = 0) throws {
        guard tangent.x.isFinite, tangent.y.isFinite, tangent.z.isFinite,
            simd_length_squared(tangent) > 0.000001,
            aimDegrees.isFinite, abs(aimDegrees) < 80,
            exponent.isFinite, (1...32).contains(exponent),
            transverseSharpness.isFinite, (0...32).contains(transverseSharpness)
        else { throw PathTracingError("Invalid directional emission parameters.") }
        self.tangent = norm(tangent)
        let angle = Double(aimDegrees) * .pi / 180
        let c = cos(angle), s = sin(angle)
        lobe = SIMD4(Float(c), Float(s), exponent, transverseSharpness)
        // Integrate in mu=cos(theta) and azimuth; cosine belongs to the power integral,
        // not the angular radiance factor. Double precision avoids preparation drift.
        let rows = 256, columns = 512
        var integral = 0.0
        for row in 0..<rows {
            let mu = (Double(row) + 0.5) / Double(rows)
            let radius = sqrt(1 - mu * mu)
            for column in 0..<columns {
                let transverse = radius * cos(2 * .pi * (Double(column) + 0.5) / Double(columns))
                let alignment = max(0, mu * c + transverse * s)
                let across = transverse * c - mu * s
                integral += pow(alignment, Double(exponent)) * exp(-Double(transverseSharpness) * across * across) * mu
            }
        }
        integral *= 2 * .pi / Double(rows * columns)
        guard integral.isFinite, integral > 0 else {
            throw PathTracingError("Directional emission has no finite positive emitted power.")
        }
        normalization = Float(.pi / integral)
    }

    func rotated(_ rotation: simd_quatf) -> Self {
        var copy = self
        copy.tangent = rotation.act(tangent)
        return copy
    }

    static func validate(
        _ instances: [TraceInstance], meshes: [TraceMesh], materials: [TraceMaterial],
        faces: UnsafeBufferPointer<TraceFace>, deformingMesh: Int?
    ) throws {
        guard !instances.isEmpty else { return }
        var offsets: [Int] = [], count = 0
        for mesh in meshes { offsets.append(count); count += mesh.faces.count }
        for instance in instances {
            let mesh = meshes[instance.mesh]
            for face in mesh.faces.indices {
                let material = materials[Int(instance.materialBase + faces[offsets[instance.mesh] + face].material)]
                guard let profile = material.emission?.angular else { continue }
                guard !material.twoSided, instance.mesh != deformingMesh, instance.linear.determinant > 0 else {
                    throw PathTracingError(
                        "Directional emitters require one-sided, non-deforming, positive-determinant geometry.")
                }
                let p = (0..<3).map { instance.linear * mesh.vertices[Int(mesh.indices[face * 3 + $0])].position }
                let normal = simd_cross(p[1] - p[0], p[2] - p[0])
                let tangent = instance.linear * profile.tangent
                let normalSquared = simd_length_squared(normal)
                guard normalSquared.isFinite, normalSquared > 1e-16 else {
                    throw PathTracingError("Degenerate directional emitter.")
                }
                // Core.norm intentionally falls back for tiny vectors; a frame must use
                // the true geometric direction, just as Metal normalize does.
                let unitNormal = normal / sqrt(normalSquared)
                let projected = tangent - unitNormal * simd_dot(unitNormal, tangent)
                guard simd_length_squared(projected).isFinite,
                    simd_length_squared(projected) > 1e-8 * simd_length_squared(tangent)
                else { throw PathTracingError("Degenerate directional emitter or emission tangent.") }
            }
        }
    }
}
