import Foundation
import simd

/// Object space geometry stays fixed. Both backends can draw each sphere by
/// scaling and translating the same indexed unit sphere.
struct SphereMesh {
    struct Vertex {
        let position, normal: V3
    }
    let vertices: [Vertex]
    let indices: [UInt32]

    static let ground = SphereMesh(
        vertices: [V3(-9, 0, 3), V3(9, 0, 3), V3(9, 0, -10), V3(-9, 0, -10)].map {
            Vertex(position: $0, normal: V3(0, 1, 0))
        },
        indices: [0, 1, 2, 0, 2, 3])

    static let sphere: SphereMesh = {
        let slices = 24, stacks = 16
        var vertices = [Vertex(position: V3(0, 1, 0), normal: V3(0, 1, 0))]
        var indices: [UInt32] = []
        func ring(_ latitude: Int, _ longitude: Int) -> UInt32 {
            UInt32(1 + (latitude - 1) * slices + longitude % slices)
        }
        for latitude in 1..<stacks {
            let theta = Float(latitude) * .pi / Float(stacks)
            for longitude in 0..<slices {
                let phi = Float(longitude) * TAU / Float(slices)
                let p = V3(sin(theta) * cos(phi), cos(theta), sin(theta) * sin(phi))
                vertices.append(Vertex(position: p, normal: p))
            }
        }
        let bottom = UInt32(vertices.count)
        vertices.append(Vertex(position: V3(0, -1, 0), normal: V3(0, -1, 0)))
        for longitude in 0..<slices {
            let next = longitude + 1
            indices += [0, ring(1, next), ring(1, longitude)]
            for latitude in 1..<(stacks - 1) {
                let a = ring(latitude, longitude), b = ring(latitude, next)
                let c = ring(latitude + 1, longitude), d = ring(latitude + 1, next)
                indices += [a, b, c, b, d, c]
            }
            indices += [bottom, ring(stacks - 1, longitude), ring(stacks - 1, next)]
        }
        return SphereMesh(vertices: vertices, indices: indices)
    }()
}

class SphereScene {
    struct Ball {
        let center: V3
        let radius: Float
        let color: V3
    }

    static let balls = [
        Ball(center: V3(-1.55, 0.8, -0.4), radius: 0.8, color: rgb(241, 119, 77)),
        Ball(center: V3(0.45, 1.1, -1.2), radius: 1.1, color: rgb(79, 165, 232)),
        Ball(center: V3(1.65, 0.48, 0.85), radius: 0.48, color: rgb(228, 194, 83)),
    ]
    static let groundColor = rgb(104, 111, 126)
    static let light = norm(V3(-0.55, 0.8, 0.45))
    let cols, rows: Int
    let cam: Camera
    private let world: SphereWorld?
    var time: Float { world.map { Float($0.tick) / 60 } ?? 0 }

    init(cols: Int, rows: Int, cellAspect: Float, world: SphereWorld? = nil, projection: V3? = nil) {
        self.world = world
        self.cols = cols
        self.rows = rows
        let position = V3(0, 2.5, 6.5)
        let forward = norm(V3(0, 0.8, 0) - position)
        cam = Camera(
            pos: position, right: V3(1, 0, 0), up: simd_cross(V3(1, 0, 0), forward), fwd: forward,
            focal: projection?.z ?? min(Float(rows) * 1.45, Float(cols) / cellAspect), aspect: cellAspect,
            cx: projection?.x ?? (Float(cols) * 0.5), cy: projection?.y ?? (Float(rows) * 0.5),
            orthographic: world != nil)
    }

    func center(at index: Int) -> V3 {
        if let world { return world.centers[index] }
        let ball = Self.balls[index]
        return ball.center + V3(0.22 * sin(0.27 * time + ball.center.x), 0, 0)
    }
}

final class IndependentSpheres: SphereScene, IndependentScene {
    private var localTime: Float = 0
    override var time: Float { localTime }
    func advanceLive(elapsed: Double) { advance(Float(elapsed)) }
    func advance(_ dt: Float) { localTime += dt }
}

final class SphereWorld: SharedWorld {
    private static let pointsPerUnit: Float = 96
    private let origin: CGPoint
    private var route: [SIMD2<Float>] = []
    private var routeStart = 0
    private var offset = SIMD2<Float>.zero
    private var initialOffset = SIMD2<Float>.zero
    private var layout: DisplayLayout
    private(set) var centers = SphereScene.balls.map(\.center)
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
        for (index, ball) in SphereScene.balls.enumerated() {
            let phase = ball.center.x
            let base = ball.center + V3(7 * sin(time * 0.42 + phase), 4 * sin(time * 0.31 + phase), 0)
            centers[index] = base + (V3(offset.x, 0, 0) + up * offset.y) / Self.pointsPerUnit
        }
    }

    func makeView(display: DisplayRegion, renderer: SceneRenderer) -> RenderScene {
        let projection = display.gridProjection(renderer: renderer, origin: origin, focalPoints: Self.pointsPerUnit)
        return SphereScene(
            cols: renderer.cols, rows: renderer.rows, cellAspect: projection.aspect, world: self,
            projection: projection.centerAndFocal)
    }
}
