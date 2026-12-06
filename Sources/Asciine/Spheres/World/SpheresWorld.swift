import Foundation
import simd

final class SpheresWorld: SharedWorld {
    private static let pointsPerUnit: Float = 96
    private let origin: CGPoint
    private var route: [SIMD2<Float>] = []
    private var routeStart = 0
    private var offset = SIMD2<Float>.zero
    private var initialOffset = SIMD2<Float>.zero
    private var layout: DisplayLayout
    private(set) var centers = SphereBall.defaults.map(\.center)
    private(set) var tick = 0

    init(layout: DisplayLayout) {
        self.layout = layout
        let anchor = layout.displays[0].frame
        origin = CGPoint(x: anchor.midX, y: anchor.midY)
        rebuildRoute(layout)
        seek(to: 0)
    }

    func updateLayout(_ layout: DisplayLayout) {
        guard layout != self.layout else { return }
        self.layout = layout
        initialOffset = offset
        routeStart = tick
        rebuildRoute(layout)
    }

    private func rebuildRoute(_ layout: DisplayLayout) {
        route = layout.displays.map {
            SIMD2(Float($0.frame.midX - origin.x), Float($0.frame.midY - origin.y))
        }
    }

    // The analytical route evaluates any target tick in constant work.
    func advanceLive(by ticks: Int) { seek(to: tick + ticks) }

    func seek(to tick: Int) {
        self.tick = tick
        let elapsed = max(0, tick - routeStart)
        let segment = elapsed / 420
        let a = segment == 0 ? initialOffset : route[(segment - 1) % route.count]
        let b = route[segment % route.count]
        let fraction = Float(elapsed % 420) / 420
        offset = a + (b - a) * (fraction * fraction * (3 - 2 * fraction))
        let time = Float(tick) / 60
        let forward = norm(V3(0, -1.7, -6.5))
        let up = simd_cross(V3(1, 0, 0), forward)
        for (index, ball) in SphereBall.defaults.enumerated() {
            let phase = ball.center.x
            let base = ball.center + V3(7 * sin(time * 0.42 + phase), 4 * sin(time * 0.31 + phase), 0)
            centers[index] = base + (V3(offset.x, 0, 0) + up * offset.y) / Self.pointsPerUnit
        }
    }

    func makeView(display: DisplayRegion, metrics: GridMetrics) -> RenderScene {
        let projection = display.gridProjection(metrics: metrics, origin: origin, focalPoints: Self.pointsPerUnit)
        return SpheresScene(
            cols: metrics.cols, rows: metrics.rows, cellAspect: projection.aspect, world: self,
            projection: projection.centerAndFocal)
    }
}
