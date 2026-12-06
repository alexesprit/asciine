import Foundation
import simd

struct SwimBounds {
    var halfW: Float  // half the width of the view at the anemone's depth
    var top: Float  // height of the top edge of the view there
    var eye: V3  // where the camera is
    var yLo: Float  // as low as the fish goes: its belly all but on the sand
    var zLo: Float
    var zHi: Float
    var home: Float  // half width of the anemone
    var homeZ: Float  // and half its depth

    /// As high as the fish can be at this depth and still be in view whole.
    func ceiling(_ z: Float) -> Float {
        let k = max(eye.z - z, 1) / eye.z
        return max(eye.y + (top - eye.y) * k - 0.66, yLo + 0.45)
    }

    /// Pull a point back to where the whole fish is still in view: the
    /// nearer it comes, the less room there is.
    func fit(_ p: V3, side: Float = 0.9) -> V3 {
        let k = max(eye.z - p.z, 1) / eye.z
        let xr = max(halfW * k - side, 0.3)
        return V3(min(max(p.x, -xr), xr), min(max(p.y, yLo), ceiling(p.z)), p.z)
    }

    /// As low as the fish goes at a place. Over the anemone that is higher:
    /// the arms get out of its way, the crown they grow from cannot.
    func bed(_ x: Float, _ z: Float) -> Float {
        let ex = x / home, ez = z / homeZ
        return yLo + max(0.77 - yLo, 0) * smooth(1.3, 0.5, (ex * ex + ez * ez).squareRoot())
    }

    /// Bring a point at the top of the range down to a height to swim at,
    /// anywhere from the bottom of the range up, for a random `u` in 0..<1.
    /// The two ends come up more often than the middle: the fish spends
    /// most of its time on the way from one height to another as it is.
    func level(_ p: V3, _ u: Float) -> V3 {
        let share = 0.5 - 0.5 * cos(.pi * u)
        return V3(p.x, lerp(bed(p.x, p.z), p.y, share), p.z)
    }
}

/// A clownfish: a bending body of revolution plus fins made of single rays.
final class Fish {
    /// Body length in world units.
    static let L: Float = 1.2

    var pos = V3(0.9, 1.35, 0.35)
    var vel = V3.zero
    var yaw: Float = .pi
    var pitch: Float = 0
    var roll: Float = 0
    var yawRate: Float = 0
    var bend: Float = 0
    var speed: Float = 0.25
    var effort: Float = 0.4
    var hz: Float = 1.2
    var phase: Float = 0
    var pect: Float = 0
    var F = V3(-1, 0, 0), U = V3(0, 1, 0), S = V3(0, 0, -1)

    private enum Leg { case cruise, toRest, resting, approach, gazing }

    private var target = V3(-0.8, 1.2, 0.3)
    private var leg = Leg.cruise
    private var legCount = 0
    private var sinceApproach = 0
    private var restLeft: Float = 0
    private var legEffort: Float = 0.6
    private var legTime: Float = 0

    func scatter(in bounds: SwimBounds, rng: inout RNG) {
        let z = rng.range(bounds.zLo, bounds.zHi)
        let width = bounds.fit(V3(bounds.halfW, 0, z)).x
        pos = bounds.level(V3(rng.range(-width, width), bounds.ceiling(z), z), rng.range(0.2, 0.8))
        leg = .cruise
        legCount = 1
        sinceApproach = rng.int(4)
        pickTarget(&rng, bounds)
        let direction = target - pos
        yaw = atan2(direction.z, direction.x)
        pitch = 0
        roll = 0
        yawRate = 0
        bend = 0
        phase = rng.range(0, TAU)
        F = V3(cos(yaw), 0, sin(yaw))
        U = V3(0, 1, 0)
        S = simd_cross(F, U)
        vel = F * speed
    }

    private func pickTarget(_ rng: inout RNG, _ b: SwimBounds) {
        legCount += 1
        sinceApproach += 1
        legTime = 0
        restLeft = rng.range(3.5, 9)

        if leg == .gazing {
            // done looking: turn round and go back in among the arms
            let side: Float = pos.x > 0 ? -1 : 1
            target = V3(side * rng.range(0.1, 0.6) * b.home, rng.range(1.1, 1.5), rng.range(0.2, 0.8))
            leg = .cruise
            legEffort = rng.range(0.45, 0.6)
            return
        }

        // Now and then swim straight up to the glass and have a look at
        // whoever is out there.
        if legCount == 1 || (sinceApproach > 4 && rng.uni() < 0.25) {
            sinceApproach = 0
            let x = rng.range(-0.22, 0.22)
            // as close as it can come and still turn round inside the view
            let z = min(rng.range(2.0, 2.35), b.eye.z * (1 - 0.86 / b.halfW))
            // a third of the way up from eye level, so the whole face fits
            let k = (b.eye.z - z) / b.eye.z
            let y = b.eye.y + (b.top - b.eye.y) * k * rng.range(0.3, 0.4)
            target = b.fit(V3(x, 0, z), side: 0.5)
            target.y = y
            leg = .approach
            legEffort = rng.range(0.4, 0.55)
            return
        }

        var best = target
        var rest = false
        for _ in 0..<14 {
            let r = rng.uni()
            var t: V3
            var isRest = false
            if r < 0.2 {
                // a quiet place among the arms
                t = V3(rng.range(-0.6, 0.6) * b.home, rng.range(1.05, 1.35), rng.range(0.35, 0.85))
                isRest = true
            } else if r < 0.68 {
                // around and above the anemone
                t = V3(rng.range(-1.2, 1.2) * b.home, rng.range(1.1, 1.9), rng.range(0.0, 1.05))
            } else {
                // out into open water
                t = V3(rng.range(-b.halfW, b.halfW), rng.range(1.1, b.top), rng.range(b.zLo, b.zHi))
            }
            t = b.fit(t)
            // All three kinds of place start about as high as a wide
            // screen has room for, so `fit` used to bring nearly every one
            // down to that one height, and there the fish stayed. What comes
            // out of `fit` is the top of the range now.
            t = b.level(t, rng.uni())
            best = t
            rest = isRest
            let d = t - pos
            let hl = (d.x * d.x + d.z * d.z).squareRoot()
            if simd_length(d) > 0.8 && abs(d.x) > 0.6 * hl { break }
        }
        target = best
        leg = rest ? .toRest : .cruise
        legEffort = rest ? rng.range(0.35, 0.5) : rng.range(0.42, 0.85)
    }

    func update(dt: Float, t: Float, rng: inout RNG, bounds b: SwimBounds) {
        legTime += dt
        var to = target - pos
        var dist = simd_length(to)

        switch leg {
        case .resting, .gazing:
            restLeft -= dt
            if restLeft <= 0 { pickTarget(&rng, b) }
        case .toRest:
            if dist < 0.26 { leg = .resting } else if legTime > 24 { pickTarget(&rng, b) }
        case .approach:
            if dist < 0.3 || legTime > 20 {
                leg = .gazing
                restLeft = rng.range(3.5, 6)
            }
        case .cruise:
            if dist < 0.34 || legTime > 22 { pickTarget(&rng, b) }
        }
        let resting = leg == .resting || leg == .gazing
        to = target - pos
        dist = simd_length(to)

        let hl = max((to.x * to.x + to.z * to.z).squareRoot(), 1e-4)
        var wantYaw = atan2(to.z, to.x)
        var wantPitch = clampf(atan2(to.y, hl), -0.42, 0.42) * 0.7
        var wantEffort = clampf(0.3 + dist * 0.22, 0.3, legEffort)
        // ease off well before the glass
        if leg == .approach { wantEffort = clampf(0.08 + dist * 0.32, 0.08, legEffort) }
        if leg == .resting {
            // hang side-on, looking around a little
            let look = 0.3 * sin(t * 0.23) + 0.12 * sin(t * 0.61)
            wantYaw = cos(yaw) >= 0 ? look : .pi + look
            wantPitch = 0.07 * sin(t * 0.47)
            wantEffort = 0.05
        } else if leg == .gazing {
            // face the eye, turning the head a little from side to side
            let e = b.eye - pos
            wantYaw = atan2(e.z, e.x) + 0.2 * sin(t * 0.8) + 0.06 * sin(t * 1.9)
            wantPitch = -0.05 + 0.05 * sin(t * 0.47)
            wantEffort = 0.05
        }

        let dyaw = wrapAngle(wantYaw - yaw)
        let maxTurn: Float = resting ? 0.5 : 0.6 + 1.1 * effort + (dist < 0.9 ? 0.8 : 0)
        let wantRate = clampf(dyaw * 1.8, -maxTurn, maxTurn)
        yawRate += (wantRate - yawRate) * min(1, dt * 2.5)
        yaw = wrapAngle(yaw + yawRate * dt)
        pitch += (wantPitch - pitch) * min(1, dt * 1.3)
        roll += (clampf(yawRate * 0.2, -0.28, 0.28) - roll) * min(1, dt * 2)
        bend += (yawRate - bend) * min(1, dt * 4)
        effort += (wantEffort - effort) * min(1, dt * 1.4)

        hz = 0.75 + 1.5 * effort
        phase += TAU * hz * dt
        if phase > 1000 * TAU { phase -= 1000 * TAU }
        pect += TAU * (0.8 + 0.6 * (1 - effort)) * dt
        if pect > 1000 * TAU { pect -= 1000 * TAU }

        // every sweep of the tail gives a push, twice per beat
        var want: Float = resting ? 0 : (0.12 + 0.8 * effort) * (1 - 0.55 * min(1, abs(dyaw) / 2.2))
        want *= 1 + 0.22 * sin(2 * phase)
        speed += (want - speed) * min(1, dt * 1.3)

        let cp = cos(pitch)
        F = V3(cp * cos(yaw), sin(pitch), cp * sin(yaw))
        let s0 = norm(simd_cross(F, V3(0, 1, 0)), V3(0, 0, 1))
        let u0 = simd_cross(s0, F)
        U = u0 * cos(roll) + s0 * sin(roll)
        S = s0 * cos(roll) - u0 * sin(roll)

        vel = F * speed
        pos += vel * dt
        if resting {
            pos += (target - pos) * min(1, dt * 0.2)
            pos.y += 0.03 * sin(t * 0.9) * dt
        }
        // and it rides up over the crown of the anemone, not through it:
        // the head and the tail have to clear it as well as the middle
        let reach = F * (0.45 * Fish.L)
        let head = pos + reach, tail = pos - reach
        let bed = max(b.bed(pos.x, pos.z), b.bed(head.x, head.z), b.bed(tail.x, tail.z))
        if pos.y < bed { pos.y += (bed - pos.y) * min(1, dt * 3) }
    }

    /// Is a world point inside the body? Returns where to push it to if so.
    func pushOut(_ p: V3, margin: Float) -> V3? {
        let d = p - pos
        let lx = simd_dot(d, F), ly = simd_dot(d, U), lz = simd_dot(d, S)
        let a = 0.54 * Fish.L + margin, b = 0.28 * Fish.L + margin, c = 0.17 * Fish.L + margin
        let q = (lx * lx) / (a * a) + (ly * ly) / (b * b) + (lz * lz) / (c * c)
        if q >= 1 || q < 1e-6 { return nil }
        let k = 1 / q.squareRoot()
        return pos + F * (lx * k) + U * (ly * k) + S * (lz * k)
    }
}
