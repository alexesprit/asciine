import Metal
import simd

struct BoulevardLens {
    var eye = V3(-6.8, 3.25, 13)
    var direction = V3(0.85, 0.015, -1)
    var focalHeight: Float = 0.94
    var center = SIMD2<Float>(0.5, 0.50)

    func camera(cols: Int, rows: Int, aspect: Float) -> Camera {
        let forward = norm(direction)
        let right = norm(simd_cross(forward, V3(0, 1, 0)))
        return Camera(
            pos: eye, right: right, up: simd_cross(right, forward), fwd: forward,
            focal: Float(rows) * focalHeight, aspect: aspect, cx: Float(cols) * center.x, cy: Float(rows) * center.y)
    }
}

final class BoulevardScene: IndependentScene, GPUScene, CPUScene {
    let cols, rows: Int
    let cam: Camera
    static let bloomThreshold: Float = 0.70
    let world: Boulevard
    private var seconds: Double = 0
    var time: Float { Float(seconds) }
    var windIntensity: Float = 1
    let debugDescription = "Ocean Drive at blue hour"
    let style = ASCIICompositeStyle(
        top: rgb(15, 18, 45), bottom: rgb(44, 35, 60), compactGlow: true, glowStrength: 0.30)
    var cpuBackend: CPUScene? { self }
    var gpuBackend: GPUScene? { self }
    var program: GridProgram { Self.shaders }
    private static let shaders = GridProgram(source: gridShaderSource + "\n" + boulevardShaders)

    init(cols: Int, rows: Int, cellAspect: Float, seed: UInt64, lens: BoulevardLens = BoulevardLens()) {
        self.cols = cols
        self.rows = rows
        cam = lens.camera(cols: cols, rows: rows, aspect: cellAspect)
        world = Boulevard(seed: seed)
    }

    func advance(_ dt: Float) { seconds += Double(dt) }
    func makeCPU() -> SceneCPU { BoulevardCPU(scene: self) }
    func makeGPU(device: MTLDevice, library: MTLLibrary) throws -> SceneGPU {
        try BoulevardGPU(scene: self, device: device, library: library)
    }
}

/// Flat shading is constant across each face. Both adapters prepare the same
/// surface inputs once, leaving the original world materials and normals intact.
struct BoulevardSurface {
    let position: V3
    let attributes: SIMD4<Float>
    let tag: UInt32

    init(_ vertex: Boulevard.Vertex, position: V3, normal: V3, midpoint: V3) {
        self.position = position
        tag = vertex.tag
        var color = vertex.pigment
        let finish = Boulevard.Finish(rawValue: UInt8(truncatingIfNeeded: tag))
        let cosine = simd_dot(normal, V3(-0.42, 0.48, 0.76))
        let diffuse = finish?.isTwoSided == true ? abs(cosine) : max(0, cosine)
        var light = 0.32 + 0.52 * diffuse
        switch finish {
        case .neon: light = 1
        case .window: light = 0.87
        case .stucco where (10...13).contains(tag >> 8):
            let hotel = Int(tag >> 8) - 10
            let blade = Float(10 * hotel - 6) + (hotel == 1 ? 2.72 : 6.72)
            let spill = max(0, 1 - abs(midpoint.x - blade) / 3.6) * max(0, 1 - abs(midpoint.z) / 2)
            color = lerp(color, hotel == 1 ? rgb(58, 241, 224) : rgb(255, 106, 164), spill * 0.58)
        default: break
        }
        attributes = SIMD4(color, light)
    }

    static func prepare(_ world: Boulevard) -> [Self] {
        var result: [Self] = []
        result.reserveCapacity(world.vertices.count)
        for i in stride(from: 0, to: world.vertices.count, by: 4) {
            let face = world.vertices[i..<i + 4]
            let center = face.reduce(V3.zero) { $0 + $1.position } / 4
            result.append(contentsOf: face.map { Self($0, position: $0.position, normal: $0.normal, midpoint: center) })
        }
        return result
    }
}
