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
    private let lens: BoulevardLens
    let cam: Camera
    static let bloomThreshold: Float = 0.70
    let world: Boulevard
    private(set) var traffic: OceanTraffic
    private(set) var weather: BoulevardWeather
    private let seed: UInt64
    var rainMode: RainMode {
        get { weather.mode }
        set {
            guard newValue != weather.mode else { return }
            if seconds == 0 {
                weather = BoulevardWeather(seed: seed, mode: newValue)
            } else {
                weather.mode = newValue
            }
        }
    }
    lazy var lamps = BoulevardLamps(world: world)
    private var seconds: Double = 0
    var time: Float { Float(seconds) }
    var windIntensity: Float = 1
    let debugDescription = "Ocean Drive"
    var clock = BoulevardClock.fixed(0) {
        didSet { updateEnvironment() }
    }
    private let now: () -> Date
    private var civilSeconds = 0.0
    private(set) var environment = BoulevardEnvironment.midnight

    private func updateEnvironment() {
        let sample = clock.seconds(at: seconds, now: now)
        guard sample != civilSeconds else { return }
        civilSeconds = sample
        environment = BoulevardEnvironment(seconds: sample)
    }
    var style: ASCIICompositeStyle {
        ASCIICompositeStyle(
            top: environment.skyTop, bottom: environment.skyBottom, compactGlow: true, glowStrength: 0.30,
            surfaceBacking: SIMD4(rgb(14, 16, 22), environment.backingOpacity))
    }
    var cpuBackend: CPUScene? { self }
    var gpuBackend: GPUScene? { self }
    var program: GridProgram { Self.shaders }
    private static let shaders = GridProgram(source: gridShaderSource + "\n" + boulevardShaders)

    init(
        cols: Int, rows: Int, cellAspect: Float, seed: UInt64, lens: BoulevardLens = BoulevardLens(),
        traffic: OceanTraffic? = nil, trafficEnabled: Bool = true, now: @escaping () -> Date = Date.init
    ) {
        self.lens = lens
        self.seed = seed
        weather = BoulevardWeather(seed: seed)
        self.now = now
        self.cols = cols
        self.rows = rows
        cam = lens.camera(cols: cols, rows: rows, aspect: cellAspect)
        let enabled = traffic != nil || trafficEnabled
        world = Boulevard(seed: seed, traffic: enabled)
        self.traffic =
            traffic
            ?? OceanTraffic(
                seed: seed, settings: Boulevard.trafficSettings, warmupTicks: enabled ? 30 * OceanTraffic.hz : 0)
    }

    /// A grid change needs fresh projection caches but retains the running simulation.
    init(reframing street: BoulevardScene, cols: Int, rows: Int, cellAspect: Float) {
        self.cols = cols
        self.rows = rows
        lens = street.lens
        cam = lens.camera(cols: cols, rows: rows, aspect: cellAspect)
        seed = street.seed
        world = street.world
        weather = street.weather
        traffic = street.traffic
        seconds = street.seconds
        now = street.now
        clock = street.clock
        environment = street.environment
        civilSeconds = street.civilSeconds
        windIntensity = street.windIntensity
    }

    func configure(_ options: SceneOptions) {
        rainMode = options.rain
        clock = options.clock
    }

    func reframed(cols: Int, rows: Int, cellAspect: Float) -> IndependentScene? {
        BoulevardScene(reframing: self, cols: cols, rows: rows, cellAspect: cellAspect)
    }

    func mesh(for car: StreetCar) -> Boulevard.CarMesh { world.carMeshes[car.appearance] }

    // Weather and traffic use integer ticks derived from a Double timeline.
    // A six-hour Float rollover would needlessly replace the running street.
    var needsRestart: Bool { false }

    func advanceLive(elapsed: Double) {
        advance(Float(min(max(elapsed, 0), LiveStep.maximumSeconds)))
        if clock == .local && elapsed > LiveStep.maximumSeconds { updateEnvironment() }
    }

    func advance(_ dt: Float) {
        guard dt > 0 else { return }
        let previous = seconds
        seconds += Double(dt)
        weather.advance(to: Int((seconds * Double(BoulevardWeather.hz)).rounded()))
        if clock == .cycle || (clock == .local && Int(previous) != Int(seconds)) { updateEnvironment() }
        if !world.carMeshes.isEmpty { traffic.advance(to: Int(seconds * Double(OceanTraffic.hz))) }
    }
    func makeCPU() -> SceneCPU { BoulevardCPU(scene: self) }
    func makeGPU(device: MTLDevice, library: MTLLibrary) throws -> SceneGPU {
        try BoulevardGPU(scene: self, device: device, library: library)
    }
}

struct VehiclePose {
    let origin: V3
    let rotation: simd_float3x3

    func position(_ local: V3) -> V3 { origin + rotation * local }

    static let identity = VehiclePose(origin: .zero, rotation: matrix_identity_float3x3)
}

extension StreetCar {
    func pose(in lane: TrafficLane) -> VehiclePose {
        let x = lane.longitudinal(at: distance - Boulevard.nose)
        let height =
            (Boulevard.roadHeight(at: x + Boulevard.wheelbase / 2)
                + Boulevard.roadHeight(at: x - Boulevard.wheelbase / 2)) / 2
        let grade = Boulevard.downhillGrade * clamp01((x - Boulevard.crest) / Boulevard.wheelbase + 0.5)
        let forward = norm(V3(lane.direction, -lane.direction * grade, 0))
        let rotation = simd_float3x3(columns: (forward, V3(grade, 1, 0) * abs(forward.x), V3(0, 0, lane.direction)))
        return VehiclePose(origin: V3(x, height, lane.lateral), rotation: rotation)
    }

    var tailIntensity: Float { 0.76 + 0.24 * clamp01(-acceleration / 1.5) }

    // Grid ownership is 16-bit; the simulation keeps the full trip identity.
    var owner: UInt32 { Boulevard.firstCarOwner + UInt32(id % UInt64(65536 - Boulevard.firstCarOwner)) }
}

/// Flat shading is constant across each face. Both adapters prepare the same
/// surface inputs once, leaving the original world materials and normals intact.
struct BoulevardSurface {
    let position: V3
    let attributes: SIMD4<Float>
    let tag: UInt32

    init(
        _ vertex: Boulevard.Vertex, position: V3, normal: V3, midpoint: V3, car: StreetCar? = nil,
        environment: BoulevardEnvironment = .midnight
    ) {
        self.position = position
        let tail = UInt8(truncatingIfNeeded: vertex.tag) == Boulevard.Finish.tailLamp.rawValue
        if let car {
            tag = car.owner << 8 | (tail ? UInt32(Boulevard.Finish.neon.rawValue) : vertex.tag & 255)
        } else {
            tag = vertex.tag
        }
        var color = vertex.pigment
        let finish = Boulevard.Finish(rawValue: UInt8(truncatingIfNeeded: tag))
        let cosine = simd_dot(normal, environment.direction)
        let diffuse = finish?.isTwoSided == true ? abs(cosine) : max(0, cosine)
        var light = environment.ambient + 0.52 * diffuse
        switch finish {
        case .neon: light = car.map { (tail ? $0.tailIntensity : 1) * environment.vehicleLamps } ?? environment.neon
        case .canopyLamp: light = environment.streetLamps
        case .window: light = environment.windows
        case .stucco where (10...13).contains(tag >> 8):
            let hotel = Int(tag >> 8) - 10
            let blade = Float(10 * hotel - 6) + (hotel == 1 ? 2.72 : 6.72)
            let spill = max(0, 1 - abs(midpoint.x - blade) / 3.6) * max(0, 1 - abs(midpoint.z) / 2)
            color = lerp(color, hotel == 1 ? rgb(58, 241, 224) : rgb(255, 106, 164), spill * 0.58)
        default: break
        }
        attributes = SIMD4(
            finish == .neon || finish == .canopyLamp || finish == .window ? color : color * environment.tint, light)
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
