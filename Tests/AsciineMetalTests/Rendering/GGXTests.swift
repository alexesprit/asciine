import AsciineRenderToolSupport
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
struct GGXTests {
    private struct ProbeInput {
        var lobe = SIMD4<Float>(1, 1, 1, 1)
        var normal = SIMD4<Float>(0, 0, 1, 0)
        var geometry = SIMD4<Float>(0, 0, 1, 0)
        var view = SIMD4<Float>(0, 0, 1, 0)
        var toward = SIMD4<Float>(0, 0, 1, 0)
        var uniform = SIMD4<Float>.zero
        var pigment = SIMD4<Float>.zero
    }

    private struct ProbeOutput {
        let direction, weight, evaluation, distribution, sampleEvaluation: SIMD4<Float>
    }

    private struct Probe {
        let device: MTLDevice
        let pipeline: MTLComputePipelineState

        init(function name: String = "probeGGX") throws {
            device = try #require(MTLCreateSystemDefaultDevice())
            let libraryPath = try #require(ProcessInfo.processInfo.environment["ASCIINE_GGX_PROBE"])
            let library = try device.makeLibrary(URL: URL(fileURLWithPath: libraryPath))
            let function = try #require(library.makeFunction(name: name))
            pipeline = try device.makeComputePipelineState(function: function)
        }

        func run(_ inputs: [ProbeInput]) throws -> [ProbeOutput] {
            let source = try #require(
                inputs.withUnsafeBytes { device.makeBuffer(bytes: $0.baseAddress!, length: $0.count) })
            let output = try #require(device.makeBuffer(length: inputs.count * MemoryLayout<ProbeOutput>.stride))
            let queue = try #require(device.makeCommandQueue())
            let command = try #require(queue.makeCommandBuffer())
            let encoder = try #require(command.makeComputeCommandEncoder())
            encoder.setComputePipelineState(pipeline)
            encoder.setBuffer(source, offset: 0, index: 0)
            encoder.setBuffer(output, offset: 0, index: 1)
            encoder.dispatchThreads(
                MTLSize(width: inputs.count, height: 1, depth: 1),
                threadsPerThreadgroup: MTLSize(width: pipeline.threadExecutionWidth, height: 1, depth: 1))
            encoder.endEncoding()
            command.commit()
            try waitForRaytrace(command)
            return Array(
                UnsafeBufferPointer(
                    start: output.contents().assumingMemoryBound(to: ProbeOutput.self), count: inputs.count))
        }
    }

    private func samples(
        _ input: ProbeInput, seed: UInt64, using probe: Probe, count: Int = 65_536, mixed: Bool = false
    ) throws -> [ProbeOutput] {
        var state = seed
        func uniform() -> Float {
            // SplitMix64, independent of the renderer's per-cell RNG.
            state &+= 0x9e37_79b9_7f4a_7c15
            var z = state
            z = (z ^ (z >> 30)) &* 0xbf58_476d_1ce4_e5b9
            z = (z ^ (z >> 27)) &* 0x94d0_49bb_1331_11eb
            return Float((z ^ (z >> 31)) >> 40) / 16_777_216
        }
        return try probe.run(
            (0..<count).map { _ in
                var next = input
                next.uniform = SIMD4(uniform(), uniform(), 0, 0)
                if mixed { next.uniform.w = Float(bitPattern: UInt32(uniform() * 16_777_216) | 0x3f00_0000) }
                return next
            })
    }

    @Test func mixedLiteralReciprocityAndIndependentDiffuseSupport() throws {
        let probe = try Probe(function: "probeDiffuseGGX")
        let pigment = SIMD4<Float>(0.73, 0.42, 0.91, 0)
        let lobe = SIMD4<Float>(0.08, 0.37, 0.66, 0.36)
        let view = SIMD4<Float>(0.8, 0, 0.6, 0), toward = SIMD4<Float>(0, 0.6, 0.8, 0)
        let grazing = SIMD4<Float>(1, 0, 0.001, 0), opposite = SIMD4<Float>(-1, 0, 0.001, 0)
        let narrow = SIMD4(lobe.x, lobe.y, lobe.z, 0.0001)
        let result = try probe.run([
            ProbeInput(lobe: lobe, view: view, toward: toward, pigment: pigment),
            ProbeInput(lobe: lobe, view: toward, toward: view, pigment: pigment),
            ProbeInput(lobe: narrow, view: grazing, toward: opposite, pigment: pigment),
            ProbeInput(lobe: narrow, geometry: SIMD4(1, 0, 0, 0), view: grazing, toward: opposite, pigment: pigment),
        ])
        let expectedBRDF = V3(0.208608838, 0.119970057, 0.165656412)
        let expectedProjected = V3(0.166887070, 0.095976045, 0.132525129)
        let forward = Self.rgb(result[0].evaluation)
        let reverse = Self.rgb(result[1].evaluation)
        #expect(simd_distance(forward, expectedProjected) < 2e-7)
        #expect(simd_distance(forward / 0.8, expectedBRDF) < 2e-7)
        #expect(simd_distance(reverse / 0.6, expectedBRDF) < 2e-7)
        #expect(abs(result[0].evaluation.w - 0.156361708) < 2e-7)
        #expect(abs(result[0].distribution.y - 0.599893445) < 2e-7)
        let near = result[2]
        let cosine = Double(grazing.z)
        let expected =
            SIMD3<Double>(Self.rgb(pigment)) * (1 - SIMD3<Double>(Self.rgb(lobe)))
            * (28 / (23 * Double.pi) * pow(DiffuseGGXReference.attenuation(cosine), 2) * cosine)
        #expect(near.distribution.z == 0 && near.evaluation.w > 0)
        #expect(simd_distance(SIMD3<Double>(Self.rgb(near.evaluation)), expected) < 1e-13)
        #expect(result[3].evaluation == .zero)
    }

    @Test func mixedFurnaceMatchesIndependentQuadrature() throws {
        let probe = try Probe(function: "probeDiffuseGGX")
        for (pigment, f0): (V3, V3) in [
            (V3(repeating: 1), V3(0, 0.04, 0.78)), (V3(0.73, 0.42, 0.91), V3(0.08, 0.37, 0.66)),
            (V3(0.3, 0.2, 0.15), V3(repeating: 1)), (.zero, V3(0.03, 0.45, 0.9)),
        ] {
            for alpha: Float in [0, 0.25, 1] {
                for co: Float in [0.04, 0.4, 1] {
                    let input = ProbeInput(
                        lobe: SIMD4(f0, alpha), view: SIMD4(sqrt(1 - co * co), 0, co, 0),
                        pigment: SIMD4(pigment, 0))
                    let outputs = try samples(input, seed: 287, using: probe, count: 32_768, mixed: true)
                    let expected = DiffuseGGXReference.furnace(
                        pigment: SIMD3<Double>(pigment), f0: SIMD3<Double>(f0), alpha: Double(alpha), co: Double(co))
                    let measured =
                        outputs.reduce(SIMD3<Double>.zero) { $0 + SIMD3<Double>(Self.rgb($1.weight)) }
                        / Double(outputs.count)
                    #expect(expected.max() <= 1.000_001)
                    #expect(abs(measured - expected).max() < 0.017)
                    #expect(measured.max() < 1.017)
                }
            }
        }
    }

    @Test func mixedSampleMeasuresAndDegenerateProbabilities() throws {
        let probe = try Probe(function: "probeDiffuseGGX")
        let pigment = V3(0.73, 0.42, 0.91), f0 = V3(0.08, 0.37, 0.66)
        let pd = DiffuseGGXReference.diffuseProbability(pigment: SIMD3<Double>(pigment), f0: SIMD3<Double>(f0), co: 1)
        let ps = 1 - pd
        for alpha: Float in [0, 1] {
            let input = ProbeInput(lobe: SIMD4(f0, alpha), pigment: SIMD4(pigment, 0))
            let outputs = try samples(input, seed: 9041, using: probe, mixed: true)
            var delta = 0, rejected = 0
            var maxThroughputError = 0.0, maxPDFError = 0.0
            for output in outputs {
                if output.weight.w == 0 {
                    rejected += 1
                    continue
                }
                if output.direction.w == 0 {
                    delta += 1
                    maxThroughputError = max(
                        maxThroughputError, abs(SIMD3<Double>(Self.rgb(output.weight)) * ps - SIMD3<Double>(f0)).max())
                    continue
                }
                let direction = SIMD3<Double>(Self.rgb(output.direction))
                let reference = DiffuseGGXReference.evaluate(
                    pigment: SIMD3<Double>(pigment), f0: SIMD3<Double>(f0), alpha: Double(alpha),
                    view: SIMD3(0, 0, 1), toward: direction)
                let pdf = Double(output.direction.w)
                maxPDFError = max(maxPDFError, abs(pdf - reference.pdf))
                maxThroughputError = max(
                    maxThroughputError,
                    abs(SIMD3<Double>(Self.rgb(output.weight)) * pdf - reference.brdf * direction.z).max())
            }
            let count = Double(outputs.count)
            #expect(maxThroughputError < 5e-7 && maxPDFError < 5e-7)
            if alpha == 0 {
                #expect(rejected == 0)
                #expect(abs(Double(delta) / count - ps) < 0.007)
            } else {
                #expect(delta == 0)
                #expect(abs(Double(rejected) / count - ps / 2) < 0.007)
            }
        }
        let degenerate = try probe.run([
            ProbeInput(lobe: SIMD4(f0, 0)),  // zero pigment
            ProbeInput(lobe: SIMD4(1, 1, 1, 1), pigment: SIMD4(pigment, 0)),
            ProbeInput(lobe: SIMD4(f0, 0), pigment: SIMD4(1e-10, 0, 0, 0)),
            ProbeInput(lobe: .zero),  // a black delta at normal incidence
        ])
        #expect(degenerate[0].distribution.x == 0 && Self.rgb(degenerate[0].weight) == f0)
        #expect(degenerate[1].distribution.x == 0 && degenerate[1].evaluation.w == degenerate[1].distribution.z)
        let oneBin: Float = 1.0 / 16_777_216.0
        #expect(degenerate[2].distribution.x == oneBin)
        #expect(degenerate[2].distribution.y == 1 - oneBin)
        #expect(degenerate[3].direction.w == 0 && Self.rgb(degenerate[3].weight) == .zero)
    }

    private static func rgb(_ packed: SIMD4<Float>) -> V3 {
        V3(packed.x, packed.y, packed.z)
    }

    @Test func furnaceAndDirectionMeasure() throws {
        let probe = try Probe()
        let f0 = SIMD3<Double>(0.07, 0.35, 0.8)
        for alpha: Float in [1, 0.25, 0.0001] {
            for cosine: Float in alpha == 1 ? [1, 0.4, 0.03] : [1] {
                let input = ProbeInput(
                    lobe: alpha == 0.25 ? SIMD4(0.07, 0.35, 0.8, alpha) : SIMD4(1, 1, 1, alpha),
                    view: SIMD4(sqrt(1 - cosine * cosine), 0, cosine, 0))
                let rho: SIMD3<Double>
                if alpha == 1 {
                    let c = Double(cosine)
                    rho = SIMD3(repeating: 1 - c * log((1 + c) / c))
                } else if alpha == 0.25 {
                    let coarse = Self.normalFurnace(alpha: Double(alpha), f0: f0, steps: 4096)
                    rho = Self.normalFurnace(alpha: Double(alpha), f0: f0, steps: 8192)
                    #expect(simd_distance(coarse, rho) < 2e-6)
                } else {
                    rho = SIMD3(repeating: 1)
                }

                // At alpha=1 the eligible direction is uniform over the hemisphere;
                // each of four equal-area bins has one quarter of the accepted mass.
                let acceptance =
                    alpha == 1
                    ? 1 / (1 + Double(cosine)) : 1 / (1 + Double(alpha) * Double(alpha))
                for seed: UInt64 in [287, 9041] {
                    let result = try samples(input, seed: seed, using: probe)
                    var measured = SIMD3<Double>.zero
                    var bins = [Int](repeating: 0, count: 4)
                    var azimuth = [Int](repeating: 0, count: 4)
                    let cumulativeMass = [0.25, 0.5, 0.75]
                    let slopeThresholds = cumulativeMass.map { Float(sqrt($0 / (1 - $0))) * alpha }
                    var slopeCounts = [Int](repeating: 0, count: slopeThresholds.count)
                    var maxPDFError: Float = 0
                    var bounded = true
                    for sample in result where sample.weight.w == 1 {
                        let weight = SIMD3<Double>(
                            Double(sample.weight.x), Double(sample.weight.y), Double(sample.weight.z))
                        measured += weight
                        bounded =
                            bounded && weight.min() >= 0 && weight.max() <= 1
                            && sample.direction.w.isFinite && sample.direction.w > 0
                        bins[min(3, Int(sample.direction.z * 4))] += 1
                        azimuth[(sample.direction.x < 0 ? 1 : 0) + (sample.direction.y < 0 ? 2 : 0)] += 1
                        if cosine == 1 && alpha < 1 {
                            let slope = hypot(sample.direction.x, sample.direction.y) / (1 + sample.direction.z)
                            for index in slopeThresholds.indices where slope < slopeThresholds[index] {
                                slopeCounts[index] += 1
                            }
                        }
                        if alpha == 1 {
                            let pdf = 1 / (2 * Float.pi * (1 + cosine))
                            maxPDFError = max(maxPDFError, abs(sample.direction.w - pdf))
                        }
                    }
                    let count = Double(result.count)
                    #expect(bounded)
                    #expect((abs(measured / count - rho)).max() < 0.009)
                    #expect(abs(Double(bins.reduce(0, +)) / count - acceptance) < 0.009)
                    if alpha == 1 {
                        #expect(maxPDFError < 2e-6)
                        #expect(bins.allSatisfy { abs(Double($0) / count - acceptance / 4) < 0.008 })
                    }
                    if cosine == 1 && alpha != 0.0001 {
                        #expect(azimuth.allSatisfy { abs(Double($0) / count - acceptance / 4) < 0.008 })
                    }
                    if cosine == 1 && alpha < 1 {
                        for (hits, mass) in zip(slopeCounts, cumulativeMass) {
                            #expect(abs(Double(hits) / count - mass) < 0.008)
                        }
                    }
                }
            }
        }
    }

    // For a normally viewing receiver, rotational symmetry leaves a single
    // incident elevation integral. Integrate the BRDF directly over cos(theta).
    private static func normalFurnace(alpha: Double, f0: SIMD3<Double>, steps: Int) -> SIMD3<Double> {
        var sum = SIMD3<Double>.zero
        for j in 0..<steps {
            let mu = (Double(j) + 0.5) / Double(steps)
            let h = sqrt((1 + mu) / 2)
            let a2 = alpha * alpha
            let d = a2 / (.pi * pow(1 + (a2 - 1) * h * h, 2))
            let lambda = (sqrt(1 + a2 * (1 / (mu * mu) - 1)) - 1) / 2
            let fresnel = f0 + (1 - f0) * pow(1 - h, 5)
            sum += fresnel * (d / (4 * (1 + lambda)))
        }
        return sum * (2 * .pi / Double(steps))
    }

    @Test func shaderSupportDeltaAndGrazing() throws {
        let probe = try Probe()
        let z = SIMD4<Float>(0, 0, 1, 0)
        let f0 = SIMD4<Float>(0.08, 0.3, 0.9, 0)
        let view = SIMD4<Float>(0.8, 0, 0.6, 0)
        let tilted = SIMD4<Float>(0.98, 0, 0.2, 0)
        let grazing = SIMD4<Float>(1, 0, 1e-24, 0)
        let samples = try probe.run([
            ProbeInput(lobe: f0, view: view),
            ProbeInput(lobe: f0, geometry: tilted, view: view),
            ProbeInput(lobe: SIMD4(0.08, 0.3, 0.9, 0.0001)),
            ProbeInput(view: grazing, toward: SIMD4(-1, 0, 1e-24, 0)),
            ProbeInput(view: SIMD4(0, 0, Float(bitPattern: 0x7fc0_0001), 0)),
            ProbeInput(geometry: SIMD4(0, 0, .infinity, 0)),
            ProbeInput(view: z, toward: SIMD4(1, 0, 0, 0)),
            ProbeInput(view: view, toward: z),
            ProbeInput(view: z, toward: view),
        ])
        #expect(samples[0].weight.w == 1)
        #expect(samples[0].direction == SIMD4(-0.8, 0, 0.6, 0))
        #expect(samples[0].evaluation == .zero)
        let expected = f0 + (1 - f0) * pow(Float(0.4), 5)
        #expect(abs(samples[0].weight.x - expected.x) < 1e-6)
        #expect(abs(samples[0].weight.y - expected.y) < 1e-6)
        #expect(abs(samples[0].weight.z - expected.z) < 1e-6)
        #expect(samples[1].weight == .zero)
        #expect(samples[2].weight.w == 1)
        #expect(abs(samples[2].evaluation.x - 0.08 / (4 * .pi * 1e-8)) < 1)
        #expect(samples[3].evaluation.w > 0)
        #expect(samples[3].evaluation.x.isFinite)
        #expect(samples[4].weight == .zero && samples[4].evaluation == .zero)
        #expect(samples[5].weight == .zero && samples[5].evaluation == .zero)
        #expect(samples[6].evaluation == .zero)
        #expect(abs(samples[7].evaluation.x * 0.6 - samples[8].evaluation.x) < 1e-6)
    }

    @Test func distributionNormalizesInProjectedSolidAngle() throws {
        let probe = try Probe()
        let count = 4096
        for alpha: Float in [1, 0.25, 0.0001] {
            let inputs = (0..<count).map { i -> ProbeInput in
                let u = (Double(i) + 0.5) / Double(count)
                let slope = Double(alpha) * sqrt(u / (1 - u))
                let cosine = 1 / sqrt(1 + slope * slope)
                return ProbeInput(
                    lobe: SIMD4(1, 1, 1, alpha), toward: SIMD4(Float(slope * cosine), 0, Float(cosine), 0))
            }
            let result = try probe.run(inputs)
            let a2 = Double(alpha) * Double(alpha)
            var sum = 0.0
            for (index, output) in result.enumerated() {
                let u = (Double(index) + 0.5) / Double(count)
                let t2 = a2 * u / (1 - u)
                // Derivative of projected solid angle for the radial slope
                // substitution, integrated over the full azimuth.
                let projectedJacobian = Double.pi * a2 / pow((1 - u) * (1 + t2), 2)
                sum += Double(output.distribution.x) * projectedJacobian
            }
            #expect(abs(sum / Double(count) - 1) < 2e-5)
        }
    }

    @Test func broadLobeEvaluatesNearlyOppositeRepresentedDirections() throws {
        let probe = try Probe()
        // Both rays are above the plane. The reconstructed half-vector's dot
        // with the rounded view is negative even though the unit-direction
        // half-chord is positive. At alpha=1 the PDF tends to 1/(2*pi).
        let pair = ProbeInput(
            view: SIMD4(0.02, 0.99979997, 1e-9, 0),
            toward: SIMD4(-0.020000003, -0.99979997, 1.6673638e-9, 0))
        let result = try #require(probe.run([pair]).first)
        #expect(abs(result.evaluation.w - 1 / (2 * Float.pi)) < 1e-6)
        #expect(result.evaluation.x > 0 && result.evaluation.x.isFinite)
    }

    @Test func narrowGrazingDistributionAndEvaluatedDensityAgree() throws {
        let probe = try Probe()
        let n = simd_normalize(SIMD3<Double>(1, 2, 3))
        let t = simd_normalize(simd_cross(SIMD3<Double>(0, 1, 1), n))
        let alpha = 0.0001
        for (viewCosine, tilt): (Double, Double) in [(0.00001, 0), (0.001, 0), (0.0382, 0), (0.0384, 0.0384)] {
            let g = simd_normalize(n + tilt * t)
            let view = sqrt(1 - viewCosine * viewCosine) * t + viewCosine * n
            let coarse = Self.grazingBins(alpha: alpha, normal: n, geometry: g, tangent: t, view: view, steps: 1024)
            let expected = Self.grazingBins(alpha: alpha, normal: n, geometry: g, tangent: t, view: view, steps: 2048)
            #expect(zip(coarse, expected).allSatisfy { abs($0 - $1) < 0.0015 }, "\(viewCosine): \(coarse), \(expected)")
            let input = ProbeInput(
                lobe: SIMD4(0.08, 0.3, 0.9, Float(alpha)), normal: SIMD4(V3(n), 0),
                geometry: SIMD4(V3(g), 0), view: SIMD4(V3(view), 0))
            for seed: UInt64 in [287, 9041] {
                let draws = try samples(input, seed: seed, using: probe)
                var bins = [Int](repeating: 0, count: 5)
                var worstPDF: Float = 1
                var worstScatter: Float = 1
                for draw in draws {
                    guard draw.weight.w == 1 else {
                        bins[4] += 1
                        continue
                    }
                    let i = SIMD3<Double>(Double(draw.direction.x), Double(draw.direction.y), Double(draw.direction.z))
                    bins[Self.grazingBin(simd_dot(n, i) - viewCosine, alpha: alpha)] += 1
                    let evaluated = draw.sampleEvaluation.w
                    let sampled = draw.direction.w
                    worstPDF = max(worstPDF, sampled / evaluated, evaluated / sampled)
                    let projected = sampled * draw.weight.x
                    let reconstructed = draw.sampleEvaluation.x
                    worstScatter = max(worstScatter, projected / reconstructed, reconstructed / projected)
                }
                // A fixed 0.008 absolute bin budget is over four standard
                // errors for 65,536 independent draws even at mass 0.5.
                #expect(zip(bins, expected).allSatisfy { abs(Double($0) / Double(draws.count) - $1) < 0.008 })
                #expect(worstPDF < 1.06 && worstScatter < 1.06)
            }
        }
    }

    private static func grazingBin(_ delta: Double, alpha: Double) -> Int {
        [(-0.5 * alpha), 0, (0.5 * alpha)].firstIndex { delta < $0 } ?? 3
    }

    /// Integrate the visible-normal law in facet slope space. In the
    /// projected NDF, slope radius alpha*tan(theta) has CDF sin²(theta).
    /// Weight that measure by the facet's visible projection before reflecting.
    private static func grazingBins(
        alpha: Double, normal: SIMD3<Double>, geometry: SIMD3<Double>, tangent: SIMD3<Double>,
        view: SIMD3<Double>, steps: Int
    ) -> [Double] {
        let bitangent = simd_cross(normal, tangent)
        let co = simd_dot(normal, view)
        let q = sqrt(co * co + alpha * alpha * (1 - co * co))
        var result = [Double](repeating: 0, count: 5)
        for radial in 0..<steps {
            let theta = (Double(radial) + 0.5) * (.pi / 2) / Double(steps)
            let r = alpha * tan(theta)
            let radialWeight = sin(2 * theta) * (.pi / 2) / Double(steps)
            for angular in 0..<steps {
                let phi = (Double(angular) + 0.5) * (2 * .pi) / Double(steps)
                let h = simd_normalize(normal + r * (cos(phi) * tangent + sin(phi) * bitangent))
                let visible = simd_dot(view, h)
                if visible <= 0 { continue }
                let mass = radialWeight * (2 * visible / ((co + q) * simd_dot(normal, h))) / Double(steps)
                let toward = 2 * visible * h - view
                let ci = simd_dot(normal, toward)
                let precisionThreshold = 64 * Double(Float.ulpOfOne) * (1 - alpha * alpha)
                let resolves = alpha * 2 * visible >= precisionThreshold
                let bin =
                    ci > 0 && simd_dot(geometry, toward) > 0 && resolves
                    ? grazingBin(ci - co, alpha: alpha) : 4
                result[bin] += mass
            }
        }
        return result
    }
}
