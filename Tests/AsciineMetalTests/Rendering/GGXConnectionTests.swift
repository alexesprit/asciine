import Foundation
import Metal
import simd
import Testing

@testable import AsciineEngine

@MainActor
@Suite(
    .serialized,
    .enabled(
        if: ProcessInfo.processInfo.environment["ASCIINE_RUN_METAL"] == "1", "Run make test-metal to enable this suite")
)
struct GGXConnectionTests {
    private let normal = V3(0, 0, 1)
    private let light = TraceLighting(
        direction: V3(0, 0, 1), directional: .zero, emissionScale: SIMD4(1, 0, 0, 0), emissionTransport: true)

    private func run(
        _ function: String, triangles: [[V3]], translations: [V3], registered: [Bool],
        inputs: [SIMD4<Float>] = [], count: Int,
        receiver: TraceMaterial = TraceMaterial(pigment: .zero, reflection: .ggx(roughness: 1, f0: V3(repeating: 1)))
    ) throws -> [SIMD4<Float>] {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let queue = try #require(device.makeCommandQueue())
        let libraryPath = try #require(ProcessInfo.processInfo.environment["ASCIINE_GGX_PROBE"])
        let library = try device.makeLibrary(URL: URL(fileURLWithPath: libraryPath))
        let constants = MTLFunctionConstantValues()
        if function == "probeGGXBalance" {
            var disabled = false, enabled = true
            var noDeformation = UInt32.max
            constants.setConstantValue(&noDeformation, type: .uint, index: 10)
            constants.setConstantValue(&enabled, type: .bool, index: 12)
            for index in [15, 16, 17, 18] {
                constants.setConstantValue(&disabled, type: .bool, index: index)
            }
            constants.setConstantValue(&enabled, type: .bool, index: 21)
        }
        let kernel = try library.makeFunction(name: function, constantValues: constants)
        let pipeline = try device.makeComputePipelineState(function: kernel)
        let meshes = triangles.enumerated().map { index, points in
            TraceMesh(
                vertices: points.map { TraceVertex(position: $0, normal: -normal) },
                indices: [0, 1, 2], faces: [TraceFace(tag: UInt32(index + 1) << 8, material: 1)],
                samplesEmission: registered[index])
        }
        let instances = meshes.indices.map {
            TraceInstance(
                mesh: $0, tag: 0, materialBase: 0, translation: translations[$0],
                linear: matrix_identity_float3x3, normal: matrix_identity_float3x3, id: UInt64($0))
        }
        let lighting = light
        let scene = TraceScene(
            meshes: meshes,
            materials: [
                receiver,
                TraceMaterial(pigment: V3(repeating: 1), emission: TraceEmission(channel: 1)),
            ],
            instances: { instances }, lighting: { lighting })
        let acceleration = try TraceAcceleration(device: device, queue: queue, scene: scene, areaSampling: .area)
        let lights = acceleration.areaLights
        var frame = TraceFrameUniforms(
            lighting, lightCount: lights.count, lightBins: lights.prepare(lighting), bloomThreshold: 0)
        let result = try #require(device.makeBuffer(length: count * 16))
        let command = try #require(queue.makeCommandBuffer())
        let encoder = try #require(command.makeComputeCommandEncoder())
        encoder.setComputePipelineState(pipeline)
        acceleration.bind(encoder)
        acceleration.bindLights(encoder)
        if inputs.isEmpty {
            encoder.setBytes(&frame, length: MemoryLayout<TraceFrameUniforms>.stride, index: 7)
        } else {
            inputs.withUnsafeBytes { encoder.setBytes($0.baseAddress!, length: $0.count, index: 8) }
        }
        encoder.setBuffer(result, offset: 0, index: 9)
        let size = MTLSize(width: 1, height: 1, depth: 1)
        encoder.dispatchThreads(size, threadsPerThreadgroup: size)
        encoder.endEncoding()
        command.commit()
        try waitForRaytrace(command)
        return Array(
            UnsafeBufferPointer(start: result.contents().assumingMemoryBound(to: SIMD4<Float>.self), count: count))
    }

    @Test(arguments: [Float(0), 1])
    func mixedConnectionUsesFiniteMixtureAndFullDeltaWeight(roughness: Float) throws {
        let z: Float = 3.002
        let other = [V3(4, 0, z), V3(4, 3, z), V3(8, 0, z)]
        let selected = [V3(0, 0, z), V3(0, 2, z), V3(2, 0, z)]
        let pigment = V3(0.73, 0.42, 0.91), f0 = V3(0.08, 0.37, 0.66)
        let receiver = TraceMaterial(pigment: pigment, reflection: .diffuseGGX(roughness: roughness, f0: f0))
        let output = try run(
            "probeGGXBalance", triangles: [other, selected], translations: [.zero, .zero],
            registered: [true, true], count: 4, receiver: receiver)
        let u = sqrt(8_135_819.0 / 16_777_216)
        let v = 3_688_068.0 / 16_777_216
        let offset = SIMD3(2 * u * v, 2 * u * (1 - v), 3.0)
        let direction = simd_normalize(offset)
        let pLight = 0.25 * simd_length_squared(offset) / (2 * direction.z)
        let scatter = DiffuseGGXReference.evaluate(
            pigment: SIMD3<Double>(pigment), f0: SIMD3<Double>(f0), alpha: Double(roughness),
            view: SIMD3(0, 0, 1), toward: direction)
        let pBSDF = scatter.pdf
        let projected = scatter.brdf.x * direction.z
        #expect(output[0].x == 0.25 && output[0].w == 2)
        #expect(abs(Double(output[0].y) - pLight) < 2e-6)
        #expect(abs(Double(output[0].z) - pBSDF) < 2e-7)
        #expect(abs(Double(output[1].y) - pBSDF / (pLight + pBSDF)) < 2e-6)
        #expect(abs(Double(output[1].z) - projected / pLight) < 2e-6)
        #expect(abs(Double(output[1].w) - projected / (pLight + pBSDF)) < 2e-6)
        #expect(output[3].y == 1)
    }

    @Test func selectedConnectionUsesEachBalanceWeight() throws {
        // The two areas are 6 and 2. The CDF gives the selected second triangle
        // exactly 2^22 of its 2^24 bins. It faces the receiver 3 units below.
        let z: Float = 3.002
        let other = [V3(4, 0, z), V3(4, 3, z), V3(8, 0, z)]
        let selected = [V3(0, 0, z), V3(0, 2, z), V3(2, 0, z)]
        let output = try run(
            "probeGGXBalance", triangles: [other, selected], translations: [.zero, .zero],
            registered: [true, true], count: 4)
        // Seed 7 supplies these literal draws after one CDF draw. Use Double
        // geometry, the independent alpha=1 normal-view solution and no GPU
        // PDF or radiance to define the expected values.
        let u = sqrt(8_135_819.0 / 16_777_216)
        let v = 3_688_068.0 / 16_777_216
        let x = 2 * u * v, y = 2 * u * (1 - v)
        let squared = 9 + x * x + y * y
        let cosine = 3 / sqrt(squared)
        let pLight = 0.25 * squared / (2 * cosine)
        let pBSDF = 1 / (4 * Double.pi)
        let projected = cosine / (2 * Double.pi * (1 + cosine))
        #expect(output[0].x == 0.25 && output[0].w == 2)
        #expect(abs(Double(output[0].y) - pLight) < 2e-6)
        #expect(abs(Double(output[0].z) - pBSDF) < 1e-7)
        #expect(abs(Double(output[1].x) - pLight / (pLight + pBSDF)) < 2e-6)
        #expect(abs(Double(output[1].y) - pBSDF / (pLight + pBSDF)) < 2e-6)
        #expect(abs(Double(output[1].z) - projected / pLight) < 2e-6)
        #expect(abs(Double(output[1].w) - projected / (pLight + pBSDF)) < 2e-6)
        #expect(output[2].x == 1 && output[2].y == 0 && output[2].z == 0)
        #expect(abs(Double(output[2].w) - sqrt(squared)) < 2e-6)
        #expect(output[3].x == 1)
    }

    @Test func translatedGrazingEndpointAndBlocker() throws {
        let translation = V3(100, 0, 1000)
        let local = [V3.zero, V3(4, 0, 4), V3(0, 4, 0)]
        let world = local.map { $0 + translation }
        let origin = V3(100, 2, 1000.004)
        let u = (7_600_000.0 / 16_777_216).squareRoot()
        let v = 5_700_000.0 / 16_777_216
        let uv = SIMD4(Float(u * (1 - v)), Float(u * v), 0, 0)
        let exact =
            SIMD3<Double>(world[0]) - SIMD3<Double>(origin)
            + (u * (1 - v)) * SIMD3<Double>(local[1]) + (u * v) * SIMD3<Double>(local[2])
        let span = simd_length(exact)
        for (triangle, transform) in [(world, V3.zero), (local, translation)] {
            let results = try run(
                "probeGGXEndpoint", triangles: [triangle], translations: [transform], registered: [true],
                inputs: [SIMD4(origin, 0), uv], count: 2)
            #expect(results[0].z == 1 && results[0].w == 1)
            #expect(abs(Double(results[0].x) - span) < 1e-6)
            #expect(abs(Double(results[0].y) - span) < 0.0005)
        }

        // The blocker is a distinct primitive roughly 0.0003 units in front
        // of the target and faces back down the connection direction.
        let point = V3(SIMD3<Double>(origin) + exact * ((span - 0.0003) / span))
        let blocker = [point + V3(-0.1, -0.1, 0), point + V3(-0.1, 0.2, 0), point + V3(0.2, -0.1, 0)]
        let blocked = try run(
            "probeGGXEndpoint", triangles: [world, blocker], translations: [.zero, .zero],
            registered: [true, false], inputs: [SIMD4(origin, 0), uv], count: 2)
        #expect(blocked[0].y == 0 && blocked[0].z == 0 && blocked[0].w == 0)
    }

    @Test func emitterRangeUsesTheCappedHardwareQuery() throws {
        for z in [Float(64).nextDown, 64, Float(64).nextUp] {
            let triangle = [V3(-1, -1, z), V3(-1, 3, z), V3(3, -1, z)]
            let result = try run(
                "probeGGXEndpoint", triangles: [triangle], translations: [.zero], registered: [true],
                inputs: [.zero, SIMD4(0.25, 0.25, 0, 0)], count: 2)[0]
            #expect(result.y == z)
            #expect(result.z == result.w)
            if z != 64 { #expect(result.z == (z < 64 ? 1 : 0)) }
        }
    }
}
