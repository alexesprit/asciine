import AsciineRenderToolSupport
import Foundation
import Metal
import simd
import Testing

@testable import AsciineEngine

extension PathTracingTests {
    @Test func directionalEmissionMatchesQuadratureAndBSDFHits() throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let queue = try #require(device.makeCommandQueue())
        let metrics = GridMetrics(pixels: CGSize(width: 5, height: 10), cellWidth: 5)
        let style = SpheresIndependentScene(cols: metrics.cols, rows: metrics.rows, cellAspect: 2).style
        let profile = try TraceAngularEmission(
            tangent: V3(0, 0, 1), aimDegrees: 40, exponent: 3, transverseSharpness: 2)
        let points = [V3(-0.5, 2, -0.5), V3(0.5, 2, -0.5), V3(0.5, 2, 0.5), V3(-0.5, 2, 0.5)]
        let emitter = TraceMesh(
            vertices: points.map { TraceVertex(position: $0, normal: V3(0, -1, 0)) }, indices: [0, 1, 2, 0, 2, 3],
            faces: [TraceFace(tag: 0x202, material: 1), TraceFace(tag: 0x202, material: 1)], samplesEmission: true)
        let plane = TraceMesh(
            vertices: [V3(-100, 0, -100), V3(-100, 0, 100), V3(100, 0, 100), V3(100, 0, -100)].map {
                TraceVertex(position: $0, normal: V3(0, 1, 0))
            }, indices: [0, 1, 2, 0, 2, 3], faces: [TraceFace(tag: 0x102), TraceFace(tag: 0x102)])
        let materials = [
            TraceMaterial(pigment: .one),
            TraceMaterial(pigment: .one, emission: TraceEmission(channel: 1, angular: profile)),
        ]
        let receiver = V3(0, 0.002, 1.5)
        let camera = Camera(
            pos: V3(0, 1, 1.5), right: V3(1, 0, 0), up: V3(0, 0, -1), fwd: V3(0, -1, 0), focal: 1, aspect: 2, cx: 0.5,
            cy: 0.5, orthographic: true)
        typealias Placement = (linear: simd_float3x3, translation: V3)
        let identity: Placement = (matrix_identity_float3x3, .zero)
        func angular(_ outgoing: V3, linear: simd_float3x3 = matrix_identity_float3x3) -> Float {
            let beta: Float = 40 * .pi / 180
            let normal = normalize(linear.inverse.transpose * V3(0, -1, 0))
            let transformed = linear * V3(0, 0, 1)
            let tangent = normalize(transformed - normal * simd_dot(normal, transformed))
            let axis = cos(beta) * normal + sin(beta) * tangent
            let across = cos(beta) * tangent - sin(beta) * normal
            return profile.normalization * pow(max(0, simd_dot(outgoing, axis)), 3)
                * exp(-2 * pow(simd_dot(outgoing, across), 2))
        }
        // Independent rectangular midpoint quadrature; no production sampler or PDF helper.
        func integral(_ placements: [Placement]) -> Float {
            var total: Float = 0
            let resolution = 256
            for placement in placements {
                let normal = normalize(placement.linear.inverse.transpose * V3(0, -1, 0))
                let area = simd_length(simd_cross(placement.linear * V3(1, 0, 0), placement.linear * V3(0, 0, 1)))
                for x in 0..<resolution {
                    for z in 0..<resolution {
                        let local = V3(
                            (Float(x) + 0.5) / Float(resolution) - 0.5, 2,
                            (Float(z) + 0.5) / Float(resolution) - 0.5)
                        let target = placement.linear * local + placement.translation
                        let delta = target - receiver, direction = normalize(delta)
                        total +=
                            area * angular(-direction, linear: placement.linear) * max(0, simd_dot(normal, -direction))
                            * direction.y / (.pi * simd_length_squared(delta))
                    }
                }
            }
            return total / Float(resolution * resolution)
        }
        let expected = integral([identity])
        var reverseInstances = false
        func input(sampled: Bool, placements: [Placement] = [identity]) -> TraceScene {
            var lamp = emitter
            lamp.samplesEmission = sampled
            // Distinct registered meshes share the same directional material.
            let meshes = [plane] + placements.map { _ in lamp }
            let instances = meshes.indices.map { index in
                let placement = index == 0 ? identity : placements[index - 1]
                return TraceInstance(
                    mesh: index, tag: 0, materialBase: 0, translation: placement.translation,
                    linear: placement.linear, normal: placement.linear.inverse.transpose, id: UInt64(index))
            }
            return TraceScene(
                meshes: meshes, materials: materials,
                instances: { reverseInstances ? Array(instances.reversed()) : instances },
                lighting: {
                    TraceLighting(
                        direction: V3(0, 1, 0), skyLow: .zero, skyHigh: .zero, directional: .zero,
                        emissionScale: SIMD4(1, 0, 0, 0), emissionTransport: true)
                })
        }
        func render(
            _ input: TraceScene, _ camera: Camera, bounces: UInt32, samples: Int,
            pass: PathTracingSettings.Pass = .transport, mis: Bool = true, reorder: Bool = false
        ) throws -> Float {
            let tracer = try PathTracer(
                device: device, queue: queue, input: input, metrics: metrics,
                settings: PathTracingSettings(
                    multipleImportance: mis, pass: pass, denoise: .off,
                    sampling: RaytraceSampling(samples: 256, bounces: bounces, seed: 101), accumulate: true,
                    diagnostics: true))
            reverseInstances = false
            defer { reverseInstances = false }
            for batch in 0..<(samples / 256) {
                if reorder && batch == samples / 512 { reverseInstances = true }
                let command = try #require(queue.makeCommandBuffer())
                try tracer.encode(camera: camera, style: style, command: command, timings: nil, samples: nil)
                command.commit(); command.waitUntilCompleted()
                if let error = command.error { throw error }
            }
            let bytes = try readTraceDiagnostics(tracer, device: device)[6]
            return bytes.withUnsafeBytes { bytes in
                let pixel = bytes.loadUnaligned(as: SIMD4<Float>.self)
                return pixel.x * pixel.w
            }
        }
        let nee = try render(input(sampled: true), camera, bounces: 1, samples: 8192, mis: false)
        let mis = try render(input(sampled: true), camera, bounces: 2, samples: 65536)
        let bsdf = try render(input(sampled: false), camera, bounces: 2, samples: 262144)
        #expect(abs(nee / expected - 1) < 0.01)
        #expect(abs(mis / expected - 1) < 0.02)
        #expect(abs(bsdf / expected - 1) < 0.05)
        let placements: [Placement] = [
            (
                simd_float3x3(simd_quatf(angle: 0.7, axis: V3(0, 1, 0))) * simd_float3x3(diagonal: V3(1.7, 1.2, 0.6)),
                V3(-1, 0, 0.2)
            ),
            (
                simd_float3x3(simd_quatf(angle: -0.5, axis: V3(0, 1, 0))) * simd_float3x3(diagonal: V3(0.8, 1.4, 1.3)),
                V3(1, 0, -0.1)
            ),
        ]
        let transformedExpected = integral(placements)
        let transformedNEE = try render(
            input(sampled: true, placements: placements), camera, bounces: 1, samples: 16384, mis: false)
        let transformedMIS = try render(
            input(sampled: true, placements: placements), camera, bounces: 2, samples: 65536, reorder: true)
        let transformedBSDF = try render(
            input(sampled: false, placements: placements), camera, bounces: 2, samples: 262144)
        #expect(abs(transformedNEE / transformedExpected - 1) < 0.01)
        #expect(abs(transformedMIS / transformedExpected - 1) < 0.02)
        #expect(abs(transformedBSDF / transformedExpected - 1) < 0.05)
        print("Directional identity reference=\(expected) NEE=\(nee) MIS=\(mis) BSDF=\(bsdf)")
        print(
            "Directional transformed shared material reference=\(transformedExpected) NEE=\(transformedNEE) reorderedMIS=\(transformedMIS) BSDF=\(transformedBSDF)"
        )
        var visible = camera
        visible.pos = V3(0, 0.1, 1.5)
        visible.fwd = norm(V3(0, 2, 0) - visible.pos)
        let direct = try render(input(sampled: true), visible, bounces: 1, samples: 256, pass: .visibility)
        #expect(abs(direct - angular(-visible.fwd)) < 0.001, "direct=\(direct), expected=\(angular(-visible.fwd))")
    }
}
