import QuartzCore

/// Scene clocks and views live on the host main thread. Rendering encodes one
/// revision synchronously, including copying the draw constants into Metal.
protocol SharedWorld: AnyObject {
    var tick: Int { get }
    func advanceLive(by ticks: Int)
    func seek(to tick: Int)
    func makeView(display: DisplayRegion, metrics: GridMetrics) -> RenderScene
    func updateLayout(_ layout: DisplayLayout)
}

extension SharedWorld {
    func advanceLive(by ticks: Int) { seek(to: tick + min(ticks, LiveStep.maximumTicks)) }
    func updateLayout(_: DisplayLayout) {}
}

struct ScheduledTicks {
    private var lastTick = 0

    mutating func consume(_ tick: Int) -> Int? {
        guard tick > lastTick else { return nil }
        let elapsed = tick - lastTick
        lastTick = tick
        return elapsed
    }
}

/// The standalone capture driver supplies ticks directly. A live session samples
/// a monotonic epoch independently of display callbacks and skipped timer fires.
final class LiveWorld {
    let world: SharedWorld
    private var ticks = ScheduledTicks()
    private var timer: Timer?

    init(_ world: SharedWorld) {
        self.world = world
        let start = CACurrentMediaTime()
        let timer = Timer(timeInterval: 1 / 60, repeats: true) { [weak self] _ in
            guard let self else { return }
            update(scheduledTick: Int((CACurrentMediaTime() - start) * 60))
        }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func update(scheduledTick: Int) {
        if let elapsed = ticks.consume(scheduledTick) { world.advanceLive(by: elapsed) }
    }

    deinit { timer?.invalidate() }
}

struct GridMetrics {
    let cols, rows, cellW, cellH: Int
    let originX, originY: Float
    let targetSize: CGSize
}

extension GridMetrics {
    static func cellWidth(pixels: CGSize, scale: CGFloat, cellScale: CellScale) -> Int {
        let s = max(scale, 1)
        let wPt = pixels.width / s, hPt = pixels.height / s
        // at least ~110 columns and ~60 rows, whichever asks for smaller cells
        let cwPt = min(wPt / 110, hPt / 60 / 2)
        let normalWidth = max(Int((cwPt * s).rounded()), 4)
        // Scale the integer Normal width so the 50% preset keeps Denser's rounding.
        return max(Int((Double(normalWidth) * cellScale.rawValue).rounded()), 1)
    }

    init(pixels: CGSize, cellWidth: Int) {
        let cellHeight = cellWidth * 2
        let cols = Int((pixels.width / CGFloat(cellWidth)).rounded(.up))
        let rows = Int((pixels.height / CGFloat(cellHeight)).rounded(.up))
        self.init(
            cols: cols, rows: rows, cellW: cellWidth, cellH: cellHeight,
            originX: Float((pixels.width - CGFloat(cols * cellWidth)) / 2).rounded(),
            originY: Float((pixels.height - CGFloat(rows * cellHeight)) / 2).rounded(),
            targetSize: pixels)
    }
}

extension DisplayRegion {
    /// Convert a desktop-space lens into the actual padded character grid.
    func gridProjection(metrics: GridMetrics, origin: CGPoint, focalPoints: Float) -> (
        centerAndFocal: V3, aspect: Float
    ) {
        let x = Float(metrics.targetSize.width / frame.width) / Float(metrics.cellW)
        let y = Float(metrics.targetSize.height / frame.height) / Float(metrics.cellH)
        let center = V3(
            Float(origin.x - frame.minX) * x - metrics.originX / Float(metrics.cellW),
            Float(frame.maxY - origin.y) * y - metrics.originY / Float(metrics.cellH), focalPoints * y)
        return (center, x / y)
    }
}
