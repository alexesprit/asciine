import Foundation
import simd
import Testing

@testable import AsciineEngine

struct TraceAngularEmissionTests {
    @Test func validatesParametersAndPreservesLambertianDefault() throws {
        #expect(TraceEmission(channel: 1).angular == nil)
        for (angle, exponent, sharpness) in [
            (Float.nan, Float(2), Float(0)), (80, 2, 0), (0, 0, 0), (0, 33, 0), (0, 2, -1), (0, 2, 33),
        ] {
            #expect(throws: PathTracingError.self) {
                try TraceAngularEmission(
                    tangent: V3(1, 0, 0), aimDegrees: angle, exponent: exponent, transverseSharpness: sharpness)
            }
        }
        #expect(throws: PathTracingError.self) {
            try TraceAngularEmission(tangent: .zero, aimDegrees: 0, exponent: 2)
        }
        let cosineSquared = try TraceAngularEmission(tangent: V3(0, 0, 1), aimDegrees: 0, exponent: 2)
        // Analytic projected integral of cos^p: 2*pi/(p+2).
        #expect(abs(cosineSquared.normalization - 2) < 0.0001)
    }

    @Test(arguments: [(Float(35), Float(2), Float(0)), (50, 6, 0), (50, 2, 10), (79, 32, 32), (-79, 1, 32)])
    func normalizedPowerMatchesIndependentSimpsonIntegration(aim: Float, exponent: Float, sharpness: Float) throws {
        let profile = try TraceAngularEmission(
            tangent: V3(0, 0, 1), aimDegrees: aim, exponent: exponent, transverseSharpness: sharpness)
        // Simpson polar integration instead of the preparation's midpoint mu integration.
        let count = 512, azimuths = 1024
        let beta = Double(aim) * .pi / 180
        var integral = 0.0
        for row in 0...count {
            let theta = Double(row) * .pi / Double(2 * count)
            let normal = cos(theta)
            var ring = 0.0
            for column in 0..<azimuths {
                let tangent = sin(theta) * cos(Double(column) * 2 * .pi / Double(azimuths))
                let axis = normal * cos(beta) + tangent * sin(beta)
                let across = tangent * cos(beta) - normal * sin(beta)
                ring += pow(max(0, axis), Double(exponent)) * exp(-Double(sharpness) * across * across)
            }
            let coefficient: Double = row == 0 || row == count ? 1 : (row.isMultiple(of: 2) ? 2 : 4)
            integral += coefficient * ring * normal * sin(theta)
        }
        integral *= (.pi / Double(2 * count) / 3) * (2 * .pi / Double(azimuths))
        #expect(abs(integral * Double(profile.normalization) / .pi - 1) < 0.001)
    }

    @Test func emitterFramesValidateActualTransformsAndRejectInvalidGeometry() throws {
        let profile = try TraceAngularEmission(tangent: V3(1, 0, 0), aimDegrees: 40, exponent: 3)
        let material = TraceMaterial(pigment: .one, emission: TraceEmission(channel: 1, angular: profile))
        let mesh = TraceMesh(
            vertices: [V3(0, 0, 0), V3(0, 0, 1), V3(1, 0, 0)].map { TraceVertex(position: $0, normal: V3(0, 1, 0)) },
            indices: [0, 1, 2], faces: [TraceFace()])
        func validate(
            _ mesh: TraceMesh, material: TraceMaterial, transform: simd_float3x3 = matrix_identity_float3x3,
            deforming: Int? = nil
        ) throws {
            let instance = TraceInstance(
                mesh: 0, tag: 1, materialBase: 0, translation: .zero, linear: transform,
                normal: transform.inverse.transpose)
            try mesh.faces.withUnsafeBufferPointer {
                try TraceAngularEmission.validate(
                    [instance], meshes: [mesh], materials: [material], faces: $0, deformingMesh: deforming)
            }
        }
        let rotation = simd_float3x3(simd_quatf(angle: 1.2, axis: V3(0, 1, 0)))
        try validate(mesh, material: material, transform: rotation * simd_float3x3(diagonal: V3(2, 3, 0.5)))
        var twoSided = material
        twoSided.twoSided = true
        #expect(throws: PathTracingError.self) { try validate(mesh, material: twoSided) }
        #expect(throws: PathTracingError.self) { try validate(mesh, material: material, deforming: 0) }
        #expect(throws: PathTracingError.self) {
            try validate(mesh, material: material, transform: simd_float3x3(diagonal: V3(-1, 1, 1)))
        }
        var parallel = material
        parallel.emission?.angular = try TraceAngularEmission(tangent: V3(0, 1, 0), aimDegrees: 40, exponent: 3)
        #expect(throws: PathTracingError.self) { try validate(mesh, material: parallel) }
        let tinyParallel = TraceMesh(
            vertices: [V3(0, 0, 0), V3(0, 0.0001, 0), V3(0, 0, 0.001)].map {
                TraceVertex(position: $0, normal: V3(1, 0, 0))
            }, indices: [0, 1, 2], faces: [TraceFace()])
        #expect(throws: PathTracingError.self) { try validate(tinyParallel, material: material) }
        var degenerate = mesh
        degenerate = TraceMesh(vertices: mesh.vertices, indices: [0, 0, 0], faces: mesh.faces)
        #expect(throws: PathTracingError.self) { try validate(degenerate, material: material) }
    }
}
