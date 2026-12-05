import Metal

private func requireSpan(_ condition: Bool, _ message: String) throws {
    if !condition { throw snapshotError("Spanning: " + message) }
}

/// Compare geometry before glyph sampling, and ownership after rasterization.
/// Per-view HUD, background gradient and edge glow are intentionally local.
func checkSpanning(device: MTLDevice) throws {
    guard let renderer = SceneRenderer(device: device, pixelFormat: .bgra8Unorm),
        let queue = device.makeCommandQueue()
    else { throw GridSetupError() }
    // In desktop points this screen starts left and above the primary. Its padded
    // grid begins a pixel before the horizontal edge and two before the vertical edge.
    let display = DisplayRegion(
        id: "scaled", frame: CGRect(x: -100, y: 20, width: 101, height: 82),
        pixels: CGSize(width: 202, height: 164), scale: 2, rotation: 0)
    let metrics = GridMetrics(
        cols: 51, rows: 21, cellW: 4, cellH: 8, originX: -1, originY: -2,
        targetSize: display.pixels)
    let lens = display.gridProjection(metrics: metrics, origin: CGPoint(x: -80, y: 62), focalPoints: 100)
    try requireSpan(lens.centerAndFocal == V3(10.25, 10.25, 25) && lens.aspect == 2, "value-based display projection")
    try checkWideDesktopSilhouettes(renderer: renderer)
    for name in ["single", "horizontal", "vertical", "laptop", "mixed", "portrait", "offset"] {
        let url = URL(fileURLWithPath: "Tests/layouts/\(name).json")
        let layout = try DisplayLayout(file: url)
        let world = SpheresWorld(layout: layout)
        world.seek(to: 93)
        let center = world.centers[0]
        var reference: CGPoint?
        for display in layout.displays {
            for denser in [false, true] {
                renderer.layout(pixels: display.pixels, scale: display.scale, denser: denser)
                let scene = world.makeView(display: display, metrics: renderer.metrics)
                let p = scene.cam.project(center)
                let px = Double(p.x * Float(renderer.cellW) + renderer.originX)
                let py = Double(p.y * Float(renderer.cellH) + renderer.originY)
                let desktop = CGPoint(
                    x: display.frame.minX + px * display.frame.width / display.pixels.width,
                    y: display.frame.maxY - py * display.frame.height / display.pixels.height)
                if let reference {
                    try requireSpan(hypot(reference.x - desktop.x, reference.y - desktop.y) < 0.001, name)
                }
                reference = desktop
                try requireSpan(
                    world.tick == 93 && scene.time == Float(93) / 60 && center == world.centers[0],
                    "view changed revision")
            }
        }
    }

    // Equal pitches and aligned edges allow the split ownership grid to be
    // checked cell by cell against a single continuous viewport.
    func region(_ id: String, _ x: Int, _ width: Int) -> DisplayRegion {
        let rect = CGRect(x: x, y: 0, width: width, height: 320)
        return DisplayRegion(id: id, frame: rect, pixels: rect.size, scale: 1, rotation: 0)
    }
    let left = region("left", 0, 320), right = region("right", 320, 320)
    let world = SpheresWorld(layout: try DisplayLayout([left, right]))
    var horizontal = false, vertical = false
    var previous = CGPoint.zero
    renderer.layout(pixels: left.pixels, scale: 1)
    let view = world.makeView(display: left, metrics: renderer.metrics)
    for tick in 0..<1800 {
        world.seek(to: tick)
        let p = view.cam.project(world.centers[0])
        let point = CGPoint(x: Double(p.x) * Double(renderer.cellW), y: Double(p.y) * Double(renderer.cellH))
        if tick > 0 {
            if previous.x < 320 && point.x >= 320 { horizontal = true }
            if previous.y > 0 && point.y <= 0 { vertical = true }
            try requireSpan(hypot(point.x - previous.x, point.y - previous.y) < 12, "trajectory discontinuity")
        }
        previous = point
    }
    try requireSpan(horizontal && vertical, "missing crossing")
    world.seek(to: 292)
    let before = world.centers
    world.updateLayout(try DisplayLayout([right]))
    world.seek(to: 292)
    try requireSpan(world.centers == before, "removing a display moved geometry")
    world.updateLayout(try DisplayLayout([left, right]))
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
        let mismatches = cpu.indices.filter { cpu[$0] != UInt16(bytes[4 * $0 + 1]) }
        // Metal's top-left rule and the CPU's edge epsilon can disagree at a silhouette.
        let cols = renderer.cols
        for i in mismatches {
            let gpu = UInt16(bytes[4 * i + 1])
            let touchesEdge = (-1...1).contains { dy in
                (-1...1).contains { dx in
                    let x = i % cols + dx, y = i / cols + dy
                    guard (0..<cols).contains(x), (0..<renderer.rows).contains(y) else { return false }
                    return cpu[y * cols + x] == gpu || UInt16(bytes[4 * (y * cols + x) + 1]) == cpu[i]
                }
            }
            try requireSpan(touchesEdge, "\(display.id) interior ownership mismatch at cell \(i)")
        }
        return cpu.indices.map { SIMD2(cpu[$0], UInt16(bytes[4 * $0 + 1])) }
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
        "Spanning projection, world ticks, crossings and off-axis CPU/GPU ownership passed; CPU/GPU edge differences: \(edgeDifferences); stitched differences: \(differences)."
    )
}

private func checkWideDesktopSilhouettes(renderer: SceneRenderer) throws {
    let layout = try DisplayLayout(file: URL(fileURLWithPath: "Tests/layouts/wide-desktop.json"))
    let world = SpheresWorld(layout: layout)
    // At each arrival the blue sphere is fully visible and clear of its neighbors.
    for (display, tick) in zip(layout.displays, [0, 840, 1260]) {
        world.seek(to: tick)
        renderer.layout(pixels: display.pixels, scale: display.scale, denser: true)
        renderer.selectBackend(.cpu)
        renderer.renderCPU(world.makeView(display: display, metrics: renderer.metrics))
        guard let owners = renderer.cpu?.output.buf.oid else { throw GridSetupError() }
        var bounds = CGRect.null
        for i in owners.indices where owners[i] == 3 {
            bounds = bounds.union(CGRect(x: i % renderer.cols, y: i / renderer.cols, width: 1, height: 1))
        }
        let pitchX = CGFloat(renderer.cellW) * display.frame.width / display.pixels.width
        let pitchY = CGFloat(renderer.cellH) * display.frame.height / display.pixels.height
        let width = bounds.width * pitchX, height = bounds.height * pitchY
        let diameter: CGFloat = 211.2  // radius 1.1 at 96 points per unit
        try requireSpan(
            !bounds.isNull && abs(width - diameter) <= pitchX && abs(height - diameter) <= pitchY,
            "\(display.id) blue sphere measures \(width) × \(height) desktop points")
        print("\(display.id) blue sphere: \(width) × \(height) desktop points")
    }
}
