import Metal

/// Per-view inputs and GPU-only outputs for the hardware raster passes.
final class ReefGPUFrameGeometry {
    private static let fishRings = 34
    private static let fishSides = 22
    private static let fishVertices = fishRings * fishSides
    // Two eyes and up to 72 dorsal, 72 anal, 32 paired-fin and 21 tail rays.
    private static let maxFishRays = 72 + 72 + 32 + 21

    // Layout matches Metal's GeometryFrame. Shaders read these fields directly.
    struct Frame {
        // periphery:ignore
        var position: SIMD4<Float>
        // periphery:ignore
        var forward: SIMD4<Float>
        // periphery:ignore
        var up: SIMD4<Float>
        // periphery:ignore
        var side: SIMD4<Float>
        // periphery:ignore
        var velocity: SIMD4<Float>
        var counts: SIMD4<UInt32>  // reserved, arms, coral strokes, snow
        var bubbleCount: UInt32
    }

    // Metal reads the coral buffer directly.
    private struct CoralStroke {
        // periphery:ignore
        var aAndPhase: SIMD4<Float>
        // periphery:ignore
        var bAndGlyph: SIMD4<Float>
        // periphery:ignore
        var tint: SIMD4<Float>
    }

    // Metal reads the particle buffer directly.
    private struct Particle {
        // periphery:ignore
        var positionAndPhaseOrSize: SIMD4<Float>
        var speedOrDelay: Float
    }

    private let device: MTLDevice
    private weak var cachedScene: ReefWorld?
    private var staticData: StaticData?
    private var particles: MTLBuffer?
    private var details: MTLBuffer?
    private let fishPose: MTLBuffer
    private let drawLayout: MTLBuffer
    private(set) var workCount = 0
    var poseCount: Int { Self.fishVertices }

    private struct StaticData {
        let indices, corals, nodes, arms, surfaces: MTLBuffer
        let surfaceCount, coralCount: Int
    }

    static var matchesShaderLayout: Bool {
        MemoryLayout<Frame>.stride == 112 && MemoryLayout<Frame>.offset(of: \.counts) == 80
            && MemoryLayout<Frame>.offset(of: \.bubbleCount) == 96 && MemoryLayout<CoralStroke>.stride == 48
            && MemoryLayout<Particle>.stride == 32 && MemoryLayout<Particle>.offset(of: \.speedOrDelay) == 16
            && MemoryLayout<SIMD2<Float>>.stride == 8
            && Anemone.nodes == 12 && Anemone.sides == 8 && Anemone.tipLength == 1.08
    }

    init?(device: MTLDevice) {
        guard let fishPose = device.makeBuffer(length: Self.fishVertices * 32, options: .storageModePrivate),
            // MTLDrawPrimitivesIndirectArguments followed by the two adaptive fin counts.
            let drawLayout = device.makeBuffer(length: 6 * 4, options: .storageModePrivate)
        else { return nil }
        self.device = device
        self.fishPose = fishPose
        self.drawLayout = drawLayout
    }

    private func vector(_ p: V3, _ w: Float = 0) -> SIMD4<Float> { SIMD4(p.x, p.y, p.z, w) }

    private func buildStaticData(_ scene: ReefWorld) -> StaticData? {
        func input<T>(_ values: [T]) -> MTLBuffer? {
            values.withUnsafeBytes { bytes in
                if let base = bytes.baseAddress, !bytes.isEmpty {
                    return device.makeBuffer(bytes: base, length: bytes.count, options: .storageModeShared)
                }
                return device.makeBuffer(length: MemoryLayout<T>.stride, options: .storageModeShared)
            }
        }

        var indices: [UInt32] = []
        var base = 0
        func tube(rings: Int, sides: Int, capped: Bool) {
            for i in 0..<(rings - 1) {
                for j in 0..<sides {
                    let a = UInt32(base + i * sides + j), b = a + UInt32(sides)
                    let c = UInt32(base + i * sides + (j + 1) % sides), d = c + UInt32(sides)
                    indices.append(contentsOf: [a, b, c, c, b, d])
                }
            }
            if capped {
                let last = base + (rings - 1) * sides
                for j in 0..<sides {
                    indices.append(contentsOf: [UInt32(last + j), UInt32(last + sides), UInt32(last + (j + 1) % sides)])
                }
            }
            base += rings * sides + (capped ? 1 : 0)
        }

        for _ in scene.anemone.arms { tube(rings: Anemone.nodes + 1, sides: Anemone.sides, capped: true) }
        tube(rings: Self.fishRings, sides: Self.fishSides, capped: false)

        var corals: [CoralStroke] = []
        for coral in scene.corals {
            let tint = vector(coral.tint)
            for segment in coral.segs {
                corals.append(
                    CoralStroke(
                        aAndPhase: vector(segment.a, coral.ph),
                        bAndGlyph: vector(segment.b), tint: tint))
            }
            for (i, tip) in coral.tips.enumerated() {
                corals.append(
                    CoralStroke(
                        aAndPhase: vector(tip, coral.ph),
                        bAndGlyph: vector(tip, Float(i % 3 == 0 ? ch("o") : ch("*"))), tint: tint))
            }
        }
        let armProfiles = scene.anemone.arms.flatMap(\.profile)
        guard let indexBuffer = input(indices),
            let coralBuffer = input(corals), let armBuffer = input(armProfiles),
            let nodes = device.makeBuffer(
                length: max(1, armProfiles.count) * MemoryLayout<V3>.stride,
                options: [.storageModeShared, .cpuCacheModeWriteCombined]),
            let surfaces = device.makeBuffer(length: base * 32, options: .storageModePrivate)
        else { return nil }
        return StaticData(
            indices: indexBuffer, corals: coralBuffer, nodes: nodes,
            arms: armBuffer, surfaces: surfaces, surfaceCount: base, coralCount: corals.count)
    }

    func prepare(_ scene: ReefWorld) -> Frame? {
        if cachedScene !== scene {
            guard let data = buildStaticData(scene) else { return nil }
            staticData = data
            cachedScene = scene
        }
        guard let data = staticData else { return nil }
        let particleCount = scene.snow.count + scene.bubbles.count
        let particleStride = MemoryLayout<Particle>.stride
        if (particles?.length ?? 0) < max(1, particleCount) * particleStride {
            particles = device.makeBuffer(
                length: max(32, 2 * particleCount) * particleStride,
                options: [.storageModeShared, .cpuCacheModeWriteCombined])
        }
        let arms = scene.anemone.arms
        let singleStrokes = arms.count * (Anemone.nodes - 1) + 2 + data.coralCount + particleCount
        workCount = max(data.surfaceCount, singleStrokes + Self.maxFishRays)
        let detailBytes = (singleStrokes + Self.maxFishRays * 7) * 64
        if (details?.length ?? 0) < detailBytes {
            details = device.makeBuffer(length: detailBytes + 64 * 32, options: .storageModePrivate)
        }
        guard let particles, details != nil else { return nil }

        let spineStride = Anemone.nodes * MemoryLayout<V3>.stride
        for (i, arm) in arms.enumerated() {
            arm.pos.withUnsafeBytes {
                data.nodes.contents().advanced(by: i * spineStride).copyMemory(
                    from: $0.baseAddress!, byteCount: spineStride)
            }
        }
        let input = particles.contents().bindMemory(to: Particle.self, capacity: particles.length / particleStride)
        for (i, snow) in scene.snow.enumerated() {
            input[i] = Particle(positionAndPhaseOrSize: vector(snow.p, snow.ph), speedOrDelay: snow.sp)
        }
        for (i, bubble) in scene.bubbles.enumerated() {
            input[scene.snow.count + i] = Particle(
                positionAndPhaseOrSize: vector(bubble.p, bubble.size),
                speedOrDelay: bubble.delay)
        }

        let fish = scene.fish
        return Frame(
            position: vector(fish.pos, fish.effort), forward: vector(fish.F, fish.phase),
            up: vector(fish.U, fish.bend), side: vector(fish.S, fish.pect), velocity: vector(fish.vel),
            counts: SIMD4(
                0, UInt32(arms.count), UInt32(data.coralCount),
                UInt32(scene.snow.count)), bubbleCount: UInt32(scene.bubbles.count))
    }

    func bindPose(_ encoder: MTLComputeCommandEncoder) {
        encoder.setBuffer(fishPose, offset: 0, index: 2)
        encoder.setBuffer(drawLayout, offset: 0, index: 3)
    }

    func bindGeometry(_ encoder: MTLComputeCommandEncoder) {
        let data = staticData!
        bindPose(encoder)
        // Leave the former rock buffer slot open to keep the surviving bindings stable.
        encoder.setBuffer(data.nodes, offset: 0, index: 5)
        encoder.setBuffer(data.arms, offset: 0, index: 6)
        encoder.setBuffer(data.corals, offset: 0, index: 7)
        encoder.setBuffer(particles, offset: 0, index: 8)
        encoder.setBuffer(data.surfaces, offset: 0, index: 9)
        encoder.setBuffer(details, offset: 0, index: 10)
    }

    var drawBuffers: GridDrawBuffers {
        let data = staticData!
        return GridDrawBuffers(
            surfaces: data.surfaces, indices: data.indices, details: details!, drawLayout: drawLayout)
    }
}
