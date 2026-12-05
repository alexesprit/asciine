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

/// The standalone capture driver supplies ticks directly. A live session samples
/// a monotonic epoch independently of display callbacks and skipped timer fires.
final class LiveWorld {
    let world: SharedWorld
    private var lastScheduledTick = 0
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

    func update(scheduledTick: Int) {
        guard scheduledTick > lastScheduledTick else { return }
        world.advanceLive(by: scheduledTick - lastScheduledTick)
        lastScheduledTick = scheduledTick
    }

    deinit { timer?.invalidate() }
}

struct GridMetrics {
    let cols, rows, cellW, cellH: Int
    let originX, originY: Float
    let targetSize: CGSize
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
