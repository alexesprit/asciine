import Foundation
import simd

/// A sea anemone: arms are chains of points that sway in the surge, make
/// room for the fish and then ease back to where they grew.
final class Anemone {
    static let nodes = 12
    static let sides = 8
    static let tipLength: Float = 1.08
    static let ramp: [UInt8] = Array(".:;io08".utf8)

    struct Arm {
        let root: V3
        let links: [Float]
        /// Radius and light response at each node. Both rasterizers use these samples.
        let profile: [SIMD2<Float>]
        let ph1: Float, ph2: Float, f1: Float, f2: Float
        let rest: [V3]
        var pos: [V3]
        var prev: [V3]
        /// how far the fish has bent each point away from where it rests: it
        /// eases off over a few seconds, it does not spring back
        var bend: [V3]
    }

    var arms: [Arm] = []
    let rx: Float
    let rz: Float
    let base: AnemoneBase
    let crevice: [AnemoneBase.Vertex]

    init(rx: Float, rz: Float, count: Int, rng: inout RNG) {
        self.rx = rx
        self.rz = rz
        base = AnemoneBase(rx: rx, rz: rz)
        crevice = AnemoneCrevice.vertices(rx: rx)
        let n = Anemone.nodes
        // The extra shape draws have their own stream, preserving the rest of the Reef's seed sequence.
        var source = rng
        var bulbs = RNG(source.next())
        var orientations = RNG(source.next())
        let lengthVariation: Float = 1.2
        let shaftScale: Float = 0.66
        let bulbScale: Float = 0.78
        for i in 0..<count {
            // Keep the orientation stream's three draws per arm for seeded poses.
            _ = orientations.next()
            let leanVariation = orientations.range(0.42, 1.53)
            _ = orientations.next()
            let angle = Float(i) * 2.39996 + rng.range(-0.19, 0.19)
            let radius = 0.95 * ((Float(i) + 0.5) / Float(count)).squareRoot() + rng.range(-0.04, 0.04)
            let root = base.discPoint(radius: radius, angle: angle) - V3(0, AnemoneBase.rootInset, 0)
            let outward = V3(cos(angle), 0, sin(angle))
            let sideways = V3(-outward.z, 0, outward.x)
            let sampledLength = rng.range(0.68, 1.13)
            let length = (sampledLength + (sampledLength - 0.905) * (lengthVariation - 1)) * 1.13
            let curl = rng.range(-0.23, 0.36)
            let thickness = rng.range(0.058, 0.083)
            let brightness = rng.range(0.80, 1.04)
            let bulbAt = bulbs.range(0.72, 0.87)
            let bulbWidth = bulbs.range(0.13, 0.19)
            let bulbSize = bulbs.range(0.81, 1.39)
            let lean = smooth(0.25, 1, radius)
            let radialTilt = 0.12 + 0.69 * lean + bulbs.range(-0.17, 0.16)
            let tilt = radialTilt * 0.85 * leanVariation
            let twist = bulbs.range(-0.26, 0.26)
            let direction = V3(0, cos(tilt), 0) + outward * sin(tilt)
            let curve = outward * (curl - 0.10 * lean) + sideways * twist - V3(0, lean * (0.22 + 0.45 * curl), 0)

            var rest: [V3] = []
            var profile: [SIMD2<Float>] = []
            for k in 0..<n {
                let u = Float(k) / Float(n - 1)
                let arc = u * u
                rest.append(root + length * (direction * u + curve * arc))
                let q = (u - bulbAt) / bulbWidth
                let elongated = q / 1.47
                let swell = exp(-elongated * elongated)
                let taper = 1 - 0.33 * smooth(0.89, 1, u)
                let shaft = 1 - 0.35 * u
                let contour = shaft + bulbSize * swell
                let radius = contour + (shaftScale - 1) * shaft * (1 - swell) + (bulbScale - 1) * contour * swell
                let r = thickness * radius * taper
                let light = brightness * (0.44 + 0.19 * smooth(0.05, 0.76, u) + 0.34 * exp(-q * q))
                profile.append(SIMD2(r, light))
            }
            arms.append(
                Arm(
                    root: root,
                    links: (1..<n).map { simd_distance(rest[$0], rest[$0 - 1]) },
                    profile: profile,
                    ph1: rng.range(0, TAU), ph2: rng.range(0, TAU),
                    f1: rng.range(0.5, 1.1), f2: rng.range(0.4, 0.9),
                    rest: rest, pos: rest, prev: rest,
                    bend: [V3](repeating: .zero, count: n)))
        }
    }

    func step(dt: Float, t: Float, fish: Fish) {
        let n = Anemone.nodes
        let coast = exp(-dt / 0.05)
        for a in 0..<arms.count {
            let root = arms[a].root
            let links = arms[a].links
            let profile = arms[a].profile
            let ph1 = arms[a].ph1, ph2 = arms[a].ph2
            let f1 = arms[a].f1, f2 = arms[a].f2
            for k in 1..<n {
                let u = Float(k) / Float(n - 1)
                let margin = profile[k].x * (k == n - 1 ? Self.tipLength : 1)
                // the surge: a slow wave that crosses the whole animal
                let s1 = sin(0.55 * t + root.x * 1.3 + root.z * 0.7 - 1.6 * u)
                let s2 = cos(0.43 * t + root.x * 0.9 - 1.3 * u + 1.0)
                let surge = V3(s1, 0.15 * s2, 0.6 * s2) * (0.17 * pow(u, 1.3))
                // and each arm feels about on its own
                let w1 = sin(t * f1 + ph1 - 2.2 * u)
                let w2 = cos(t * f2 + ph2 - 2.0 * u)
                let own = V3(w1, 0.3 * w1 * w2, w2) * (0.055 * u)
                // Keep the collision-induced bend separate from the position follower.
                var bend = arms[a].bend[k] * exp(-dt / lerp(0.7, 1.1, u))
                var p = arms[a].pos[k]
                // water dragged along by the fish
                let fd = p - fish.pos
                let near = exp(-simd_length_squared(fd) / 0.2)
                bend += fish.vel * (near * u * 0.8 * dt)
                let target = arms[a].rest[k] + surge + own + bend

                // Adapted from Anton Osenenko's ASCII Reef PR #18 (5e2b8a6).
                let follow = exp(-dt / lerp(0.15, 0.45, u))
                let v = (p - arms[a].prev[k]) * (follow * coast)
                arms[a].prev[k] = p
                p += v + (target - p) * ((1 - follow) * (1 - coast))
                let previous = arms[a].pos[k - 1]
                let link = links[k - 1]
                p = previous + norm(p - previous) * link
                if let q = fish.pushOut(p, margin: margin) {
                    let moved = (q - p) * 0.85
                    bend += moved
                    p = previous + norm(p + moved - previous) * link
                }
                if p.y < margin {
                    bend.y += margin - p.y
                    // Slide along the sand while preserving the link's reach.
                    let rise = margin - previous.y
                    let span = max(link * link - rise * rise, 0).squareRoot()
                    let horizontal = norm(V3(p.x - previous.x, 0, p.z - previous.z), V3(1, 0, 0))
                    p = previous + horizontal * span + V3(0, rise, 0)
                    p.y = margin
                }
                let bl = simd_length(bend)
                if bl > 0.9 { bend *= 0.9 / bl }
                arms[a].bend[k] = bend
                arms[a].pos[k] = p
            }
        }
    }
}
