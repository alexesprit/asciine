import Foundation
import simd

final class ReefWorld {
    static let ticksPerSecond = 60.0
    private(set) var time: Float = 0
    private(set) var elapsedTicks = 0
    struct Palette {
        let light = V3(0.30, 0.37, 0.52)
        let sand = V3(0.56, 0.58, 0.68)
        var crevice: V3 { sand * AnemoneCrevice.tintMultiplier }
        let coral = rgb(226, 62, 84)
        let coralTip = rgb(236, 96, 60)
        let anemone = rgb(142, 85, 124)
        let anemoneTip = rgb(247, 177, 182)
    }

    let palette = Palette()
    let fish = Fish()
    let anemone: Anemone
    private(set) var clam: ReefClam
    struct Snow { var p: V3; var ph: Float; var sp: Float; var drift: Float }
    struct Bubble {
        let id: UInt64
        var p: V3
        let v, ph: Float
        var size, delay: Float
    }
    struct Coral { var segs: [(a: V3, b: V3)]; var tips: [V3]; var ph: Float; var tint: V3 }

    private var rng: RNG
    private(set) var snow: [Snow] = []
    private(set) var bubbles: [Bubble] = []
    private(set) var corals: [Coral] = []
    private var nextBurst: Float = 5
    private var nextBubbleID: UInt64 = 0
    private var pendingTicks: Double = 0
    private let visW: Float
    private let topY: Float
    var waterSurfaceY: Float { topY + 0.3 }
    private let bounds: SwimBounds
    init(width: Float, height: Float, top: Float, eye: V3, landscape: Bool, seed: UInt64) {
        rng = RNG(seed)
        visW = width
        topY = top
        let rx = clampf(visW * 0.24, 0.7, 1.1)
        anemone = Anemone(rx: rx, rz: 0.7, count: Int(36 * rx / 0.9), rng: &rng)
        bounds = SwimBounds(
            halfW: min(visW * 0.5, 3.8), top: min(topY, 3.6), eye: eye,
            yLo: 0.30, zLo: -0.7, zHi: 1.1, home: rx, homeZ: anemone.rz)
        clam = ReefClam(hinge: V3(min(visW * 0.265, rx + 0.27), 0.04, 0.48))

        for _ in 0..<Int(70 * max(visW, height) / 2.7) {
            snow.append(
                Snow(
                    p: V3(rng.range(-visW, visW), rng.range(0.05, topY + 0.3), rng.range(-3, 3.2)),
                    ph: rng.range(0, TAU), sp: rng.range(0.4, 1.6), drift: rng.range(0.6, 1.4)))
        }

        buildReef(landscape: landscape)

        fish.pos = V3(rx * 0.9, 1.5, 0.6)
        // let the arms settle before the first frame
        for _ in 0..<90 { tick(1 / Float(Self.ticksPerSecond)) }
    }

    private func buildReef(landscape: Bool) {
        let spots: [Float] = landscape ? [-1, 1, -1.75] : [-1, 1]
        for side in spots {
            let x = side * (anemone.rx + rng.range(0.45, 0.8))
            if abs(x) > visW * 0.5 + 0.2 { continue }
            corals.append(makeCoral(at: V3(x, 0, rng.range(-0.3, 0.3)), height: rng.range(0.42, 0.66)))
        }
    }

    private func makeCoral(at base: V3, height: Float) -> Coral {
        var c = Coral(
            segs: [], tips: [], ph: rng.range(0, TAU),
            tint: lerp(palette.coral, palette.coralTip, rng.uni()))
        func grow(_ p: V3, _ ang: Float, _ len: Float, _ depth: Int) {
            let q = p + V3(sin(ang), cos(ang), rng.range(-0.12, 0.12)) * len
            c.segs.append((p, q))
            if depth == 0 {
                c.tips.append(q)
                return
            }
            let kids = rng.uni() < 0.25 ? 3 : 2
            for k in 0..<kids {
                let spread = (Float(k) / Float(kids - 1) - 0.5) * 1.1
                grow(q, ang * 0.75 + spread + rng.range(-0.2, 0.2), len * rng.range(0.62, 0.8), depth - 1)
            }
        }
        grow(base, rng.range(-0.15, 0.15), height * 0.3, 3)
        return c
    }

    // MARK: simulation

    func scatterFish() {
        fish.scatter(in: bounds, rng: &rng)
    }

    func advance(_ dt: Float) {
        pendingTicks += Double(max(dt, 0)) * Self.ticksPerSecond
        while pendingTicks >= 1 {
            pendingTicks -= 1
            elapsedTicks += 1
            tick(1 / Float(Self.ticksPerSecond))
        }
    }

    private func addBubble(at position: V3, velocity: Float, phase: Float, size: Float, delay: Float) {
        bubbles.append(Bubble(id: nextBubbleID, p: position, v: velocity, ph: phase, size: size, delay: delay))
        nextBubbleID += 1
    }

    private func tick(_ h: Float) {
        time += h
        fish.update(dt: h, t: time, rng: &rng, bounds: bounds)
        anemone.step(dt: h, t: time, fish: fish)
        if clam.step(h, near: fish.pos + fish.F * (Fish.L * 0.35)) {
            for i in 0..<3 {
                let spread = Float(i - 1)
                addBubble(
                    at: clam.mouth + V3(0.10 * spread, 0, 0), velocity: 0.42 + 0.05 * spread,
                    phase: 2 * Float(i), size: 0.25 + 0.10 * Float(i), delay: 0.06 * Float(i))
            }
        }

        for i in 0..<snow.count {
            var s = snow[i]
            s.p.x += (0.03 * s.drift + 0.015 * sin(time * 0.2 + s.ph)) * h
            s.p.y += (-0.012 + 0.01 * sin(time * 0.31 + s.ph * 2)) * h
            if s.p.x > visW { s.p.x -= 2 * visW }
            if s.p.y < 0.03 { s.p.y = waterSurfaceY }
            snow[i] = s
        }

        if time >= nextBurst {
            nextBurst = time + rng.range(6, 15)
            let o = V3(rng.range(-bounds.halfW, bounds.halfW) * 0.9, 0.05, rng.range(-0.6, 1.4))
            var delay: Float = 0
            for _ in 0..<(4 + rng.int(6)) {
                addBubble(
                    at: o + V3(rng.range(-0.05, 0.05), 0, rng.range(-0.05, 0.05)),
                    velocity: rng.range(0.28, 0.5), phase: rng.range(0, TAU), size: rng.range(0.15, 0.8), delay: delay)
                delay += rng.range(0.1, 0.45)
            }
        }
        var k = 0
        while k < bubbles.count {
            if bubbles[k].delay > 0 {
                bubbles[k].delay -= h
            } else {
                bubbles[k].p.y += bubbles[k].v * h
                bubbles[k].p.x += 0.07 * sin(time * 3.1 + bubbles[k].ph) * h
                bubbles[k].size += 0.06 * h
            }
            if bubbles[k].p.y > waterSurfaceY {
                bubbles.remove(at: k)
            } else {
                k += 1
            }
        }
    }
}
