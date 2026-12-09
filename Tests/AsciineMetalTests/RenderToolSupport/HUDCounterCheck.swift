import Metal

#if SWIFT_PACKAGE
@testable import AsciineEngine
#endif

// Empty grid with a fixed field so leftover counter labels and digits are observable.
private final class CounterFixture: RenderScene, CPURasterScene, MetalRasterScene, CPURasterAdapter {
    let cols, rows: Int
    let cam = Camera()
    let time: Float = 0
    let style = ASCIICompositeStyle(top: .zero, bottom: .zero, glowStrength: 0)
    let debugDescription = "HUD counter fixture"
    let status: SceneStatus? = SceneStatus(fields: [.init(label: "speed", value: 1, precision: 0, unit: "")])
    let output: CPUGrid
    let program = SpheresScene.shaders
    var value: UInt32?
    var hudCounter: HUDCounter<UInt32>? { value.map { ("cells", $0) } }
    var cpuBackend: CPURasterScene? { self }
    var gpuBackend: MetalRasterScene? { self }

    init(cols: Int, rows: Int) {
        self.cols = cols
        self.rows = rows
        output = CPUGrid(cols: cols, rows: rows)
    }

    func makeCPU() -> CPURasterAdapter { self }
    func render(measure _: Bool, profile _: CPUFrameProfile?) -> (geometry: Double, resolve: Double) {
        output.buf.clear()
        return (0, 0)
    }
    func makeGPU(device: MTLDevice, library: MTLLibrary) throws -> MetalRasterAdapter {
        try CounterFrame(self, device: device, library: library)
    }
}

private final class CounterFrame: MetalRasterAdapter, RasterGridFrame {
    let fixture: CounterFixture
    let resolve: MTLComputePipelineState
    let rasterDepth = MetalRasterDepth(range: SpheresScene.rasterRange)
    let buffer: MTLBuffer
    let scenePreparationTime: CFTimeInterval = 0
    var hudCounter: HUDCounter<MTLBuffer>?

    init(_ fixture: CounterFixture, device: MTLDevice, library: MTLLibrary) throws {
        self.fixture = fixture
        guard let buffer = device.makeBuffer(length: 4, options: .storageModeShared)
        else { throw offscreenFailure("Could not allocate counter fixture.") }
        self.buffer = buffer
        resolve = try library.computePipeline("sphere_resolve")
    }

    func prepare(
        command _: MTLCommandBuffer, timings _: GPUStageTimings?, measureGeometry _: Bool,
        collectStatus: Bool, cpuProfile _: CPUFrameProfile?
    ) -> RasterGridFrame? {
        hudCounter =
            collectStatus
            ? fixture.hudCounter.map { counter in
                buffer.contents().storeBytes(of: counter.value, as: UInt32.self)
                return (counter.label, buffer)
            } : nil
        return self
    }

    func draw(on _: MTLRenderCommandEncoder) {}
    func bindResolve(_: MTLComputeCommandEncoder) {}
}

package func checkHUDCounters(device: MTLDevice) throws {
    let size = CGSize(width: 960, height: 600)
    let desc = MTLTextureDescriptor.texture2DDescriptor(
        pixelFormat: .bgra8Unorm, width: Int(size.width), height: Int(size.height), mipmapped: false)
    desc.usage = .renderTarget
    guard let renderer = SceneRenderer(device: device, pixelFormat: desc.pixelFormat),
        let target = device.makeTexture(descriptor: desc), let queue = device.makeCommandQueue()
    else { throw offscreenFailure("HUD counter check setup failed.") }
    renderer.layout(pixels: size, scale: 1)
    let fixture = CounterFixture(cols: renderer.cols, rows: renderer.rows)
    let cases: [(UInt32?, String)] = [(42, "speed 1   cells 42"), (0, "speed 1   cells 0"), (nil, "speed 1")]
    renderer.hud.performance = ["Stats 12.3 ms"]
    for backend in [RenderBackend.cpu, .gpu] {
        renderer.selectBackend(backend)
        for (value, expected) in cases {
            fixture.value = value
            let command = try drawOffscreen(renderer, fixture, into: target)
            command.waitUntilCompleted()
            guard command.status == .completed, let grid = renderer.gridTextures else {
                throw command.error ?? offscreenFailure("HUD counter frame failed.")
            }
            let layers = try readOffscreen([grid.cells, grid.glow], queue: queue)
            let pixels = layers[0]
            guard !layers[1].enumerated().contains(where: { $0.offset % 4 != 3 && $0.element != 0 }) else {
                throw offscreenFailure("\(backend.title) HUD text contributed to bloom on an empty scene.")
            }
            let row = (0..<fixture.cols).map { pixels[(2 * fixture.cols + $0) * 4 + 3] + 32 }
            let actual = String(decoding: row, as: UTF8.self).trimmingCharacters(in: .whitespaces)
            guard actual == expected else {
                throw offscreenFailure("\(backend.title) HUD counter expected '\(expected)', received '\(actual)'.")
            }
        }
    }
    print("HUD counter checks passed on CPU and GPU for 42, zero and unavailable.")
}
