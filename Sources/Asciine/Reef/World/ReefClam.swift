import simd

struct ReefClam {
    let hinge: V3
    private(set) var opening: Float = 1
    private var armed = true
    private var hold: Float = 0

    var mouth: V3 { hinge + V3(0, 0.02, 0.46) }

    init(hinge: V3) {
        self.hinge = hinge
    }

    /// A fish must leave the clam's neighborhood before it can startle it again.
    mutating func step(_ dt: Float, near fish: V3) -> Bool {
        let distance = simd_distance_squared(mouth, fish)
        if distance > 1.55 * 1.55 { armed = true }
        let snaps = armed && opening >= 0.75 && distance < 1.05 * 1.05
        if snaps {
            armed = false
            hold = 2.5
        }
        if hold > 0 {
            hold -= dt
            opening = max(0, opening - dt * 8)
        } else {
            opening = min(1, opening + dt * 0.30)
        }
        return snaps
    }
}
