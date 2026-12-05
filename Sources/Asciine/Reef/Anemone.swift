import Foundation
import simd

/// A sea anemone: arms are chains of points that sway in the surge, make
/// room for the fish and then ease back to where they grew.
final class Anemone {
    static let nodes = 12
    static let ramp: [UInt8] = Array(".:;io08".utf8)

    struct Arm {
        var root: V3
        var link: Float
        var rad: Float
        var bright: Float
        var ph1: Float, ph2: Float, f1: Float, f2: Float
        var rest: [V3]
        var pos: [V3]
        var prev: [V3]
        /// how far the fish has bent each point away from where it rests: it
        /// eases off over a few seconds, it does not spring back
        var bend: [V3]
    }

    var arms: [Arm] = []
    let rx: Float
    let rz: Float

    init(rx: Float, rz: Float, count: Int, rng: inout RNG) {
        self.rx = rx
        self.rz = rz
        let n = Anemone.nodes
        for i in 0..<count {
            let lon = Float(i) * 2.39996 + rng.range(-0.25, 0.25)
            let lat = 0.06 + 1.12 * ((Float(i) + 0.5) / Float(count)).squareRoot() + rng.range(-0.05, 0.05)
            let root = V3(rx * sin(lat) * cos(lon), 0.05 + 0.3 * cos(lat), rz * sin(lat) * sin(lon))
            let tilt = lat * 0.5
            let dir = norm(V3(sin(tilt) * cos(lon) * 1.15, cos(tilt), sin(tilt) * sin(lon)))
            let outward = norm(V3(cos(lon), 0, sin(lon)), V3(1, 0, 0))
            let len = rng.range(0.72, 1.18)
            let curl = rng.range(-0.1, 0.3)
            var rest = [V3]()
            for k in 0..<n {
                let u = Float(k) / Float(n - 1)
                rest.append(
                    root + dir * (len * u) + outward * (curl * len * u * u) - V3(0, 0.2 * abs(curl) * len * u * u, 0))
            }
            arms.append(
                Arm(
                    root: root,
                    link: len / Float(n - 1),
                    rad: rng.range(0.06, 0.085),
                    bright: rng.range(0.78, 1.0),
                    ph1: rng.range(0, TAU), ph2: rng.range(0, TAU),
                    f1: rng.range(0.5, 1.1), f2: rng.range(0.4, 0.9),
                    rest: rest, pos: rest, prev: rest,
                    bend: [V3](repeating: .zero, count: n)))
        }
    }

    func step(dt: Float, t: Float, fish: Fish) {
        let n = Anemone.nodes
        for a in 0..<arms.count {
            let root = arms[a].root
            let link = arms[a].link
            let rad = arms[a].rad
            let ph1 = arms[a].ph1, ph2 = arms[a].ph2
            let f1 = arms[a].f1, f2 = arms[a].f2
            for k in 1..<n {
                let u = Float(k) / Float(n - 1)
                // the surge: a slow wave that crosses the whole animal
                let s1 = sin(0.55 * t + root.x * 1.3 + root.z * 0.7 - 1.6 * u)
                let s2 = cos(0.43 * t + root.x * 0.9 - 1.3 * u + 1.0)
                let surge = V3(s1, 0.15 * s2, 0.6 * s2) * (0.17 * pow(u, 1.3))
                // and each arm feels about on its own
                let w1 = sin(t * f1 + ph1 - 2.2 * u)
                let w2 = cos(t * f2 + ph2 - 2.0 * u)
                let own = V3(w1, 0.3 * w1 * w2, w2) * (0.055 * u)
                // Soft arms in water: once bent they drift back slowly and
                // do not swing past where they rest. The bend fades on its
                // own; the arm only follows it.
                var bend = arms[a].bend[k] * exp(-dt / lerp(1.8, 2.8, u))
                var p = arms[a].pos[k]
                // water dragged along by the fish
                let fd = p - fish.pos
                let near = exp(-simd_length_squared(fd) / 0.2)
                bend += fish.vel * (near * u * 0.8 * dt)
                let target = arms[a].rest[k] + surge + own + bend

                let v = (p - arms[a].prev[k]) * 0.9
                arms[a].prev[k] = p
                p += v + (target - p) * lerp(0.11, 0.03, u)
                if let q = fish.pushOut(p, margin: rad) {
                    // pushed aside, and it stays aside for a while
                    let moved = (q - p) * 0.6
                    p += moved
                    bend += moved
                }
                // pressed down, it lies on the sand, not in it
                if p.y < rad {
                    bend.y += rad - p.y
                    p.y = rad
                }
                let bl = simd_length(bend)
                if bl > 0.9 { bend *= 0.9 / bl }
                arms[a].bend[k] = bend
                arms[a].pos[k] = p
            }
            // links keep their length
            for k in 1..<n {
                let d = arms[a].pos[k] - arms[a].pos[k - 1]
                arms[a].pos[k] = arms[a].pos[k - 1] + norm(d) * link
            }
        }
    }
}
