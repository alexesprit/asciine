import AsciineRenderToolSupport
import Metal
@testable import AsciineEngine

private func requireSpan(_ condition: Bool, _ message: String) throws {
    if !condition { throw snapshotError("Spanning: " + message) }
}

/// Compare geometry before glyph sampling, and ownership after rasterization.
/// Per-view HUD, background gradient and edge glow are intentionally local.
func checkSpanning(device: MTLDevice) throws {
    guard let renderer = SceneRenderer(device: device, pixelFormat: .bgra8Unorm),
        let queue = device.makeCommandQueue()
    else { throw GridSetupError() }
    // Equal pitches and aligned edges allow the split ownership grid to be
    // checked cell by cell against a single continuous viewport.
    func region(_ id: String, _ x: Int, _ width: Int) -> DisplayRegion {
        let rect = CGRect(x: x, y: 0, width: width, height: 320)
        return DisplayRegion(id: id, frame: rect, pixels: rect.size, scale: 1, rotation: 0)
    }
    let left = region("left", 0, 320), right = region("right", 320, 320)
    let world = SpheresWorld(layout: try DisplayLayout([left, right]))
    world.seek(to: 292)
    func owners(_ display: DisplayRegion) throws -> [SIMD2<UInt16>] {
        renderer.layout(pixels: display.pixels, scale: display.scale)
        let scene = world.makeView(display: display, metrics: renderer.metrics)
        renderer.selectBackend(.cpu)
        renderer.renderCPU(scene)
        guard let cpu = renderer.cpu?.output.buf.oid else { throw GridSetupError() }
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm,
            width: Int(display.pixels.width), height: Int(display.pixels.height), mipmapped: false)
        desc.usage = .renderTarget
        guard let target = device.makeTexture(descriptor: desc) else { throw GridSetupError() }
        renderer.selectBackend(.gpu)
        let command = try drawOffscreen(renderer, scene, into: target)
        command.waitUntilCompleted()
        guard command.status == .completed, let tags = renderer.rasterTextures?.tags else { throw GridSetupError() }
        let bytes = try readOffscreen([tags], queue: queue)[0]
        let mismatches = cpu.indices.filter { cpu[$0] != rasterOwner(bytes, cell: $0) }
        // Metal's top-left rule and the CPU's edge epsilon can disagree at a silhouette.
        let cols = renderer.cols
        for i in mismatches {
            let touchesEdge = spanningOwnerTouchesEdge(
                cpu, tags: bytes, cell: i, cols: cols, rows: renderer.rows)
            try requireSpan(touchesEdge, "\(display.id) interior ownership mismatch at cell \(i)")
        }
        return cpu.indices.map { SIMD2(cpu[$0], rasterOwner(bytes, cell: $0)) }
    }
    let continuous = try owners(region("continuous", 0, 640))
    let edgeDifferences = continuous.filter { $0.x != $0.y }.count
    try requireSpan(
        edgeDifferences * 1000 <= continuous.count, "continuous CPU/GPU edge differences: \(edgeDifferences)")
    let first = try owners(left), second = try owners(right)
    try requireSpan(
        first.contains(SIMD2(repeating: 2)) && second.contains(SIMD2(repeating: 2)),
        "one sphere must straddle both targets")
    let cols = renderer.cols
    var differences = 0
    for i in continuous.indices {
        let col = i % (2 * cols), row = i / (2 * cols)
        let tiled = col < cols ? first[row * cols + col] : second[row * cols + col - cols]
        if tiled != continuous[i] { differences += 1 }
    }
    try requireSpan(differences <= 3, "stitched ownership differs at \(differences) cells")
    print(
        "Spanning off-axis CPU/GPU ownership passed; CPU/GPU edge differences: \(edgeDifferences); stitched differences: \(differences)."
    )
}
