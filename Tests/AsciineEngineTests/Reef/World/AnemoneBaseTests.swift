import Testing
import simd

@testable import AsciineEngine

struct AnemoneBaseTests {
    @Test(arguments: [Float(0.7), Float(1.1)])
    func bodyIsGroundedAndRootsMeetTheDisc(rx: Float) {
        var rng = RNG(7)
        let anemone = Anemone(rx: rx, rz: 0.7, count: 44, rng: &rng)
        let mesh = anemone.base
        #expect(mesh.vertices.contains { $0.position.y < 0 })
        let discHeight = mesh.vertices.map(\.position.y).max() ?? 0
        #expect((0.30...0.40).contains(discHeight))
        #expect(mesh.indices.allSatisfy { $0 < mesh.vertices.count })
        for vertex in mesh.vertices {
            #expect(abs(simd_length(vertex.normal) - 1) < 0.00001)
        }

        var disc: [(V3, V3, V3)] = []
        for i in stride(from: 0, to: mesh.indices.count, by: 3) {
            let a = mesh.vertices[Int(mesh.indices[i])]
            let b = mesh.vertices[Int(mesh.indices[i + 1])]
            let c = mesh.vertices[Int(mesh.indices[i + 2])]
            let normal = simd_cross(b.position - a.position, c.position - a.position)
            #expect(simd_dot(normal, a.normal) > 0)
            if normal.y > 0 { disc.append((a.position, b.position, c.position)) }
        }
        for arm in anemone.arms {
            let p = arm.root + V3(0, AnemoneBase.rootInset, 0)
            let onDisc = disc.contains { a, b, c in
                let normal = simd_cross(b - a, c - a)
                let edges = [simd_cross(b - a, p - a), simd_cross(c - b, p - b), simd_cross(a - c, p - c)]
                return abs(simd_dot(p - a, norm(normal))) < 0.0001
                    && edges.allSatisfy { simd_dot($0, normal) >= -0.000001 }
            }
            #expect(onDisc)
        }
    }

    @Test func sampledBulbsAreDeterministicAndStayGroundedUnderContact() {
        var rng = RNG(7)
        var repeatRNG = RNG(7)
        let anemone = Anemone(rx: 1, rz: 0.7, count: 44, rng: &rng)
        let duplicate = Anemone(rx: 1, rz: 0.7, count: 44, rng: &repeatRNG)
        let fish = Fish()
        for (arm, copy) in zip(anemone.arms, duplicate.arms) {
            #expect(arm.rest == copy.rest)
            #expect(arm.profile == copy.profile)
            #expect(arm.profile.count == Anemone.nodes)
            #expect(arm.links.count == Anemone.nodes - 1)
            #expect(arm.links.allSatisfy { $0.isFinite && $0 > 0 })
            #expect(arm.profile.allSatisfy { $0.x.isFinite && $0.y.isFinite && $0.x > 0 && $0.y > 0 })
            let widest = arm.profile.map(\.x).max() ?? 0
            #expect(widest > 1.35 * arm.profile[0].x)
            #expect(widest > 1.35 * arm.profile[Anemone.nodes - 1].x)
        }
        let dt: Float = 1 / 60
        for tick in 0..<180 {
            fish.pos = V3(1.35 - 0.015 * Float(tick), 0.6, 0.4)
            fish.vel = V3(-0.9, 0, 0)
            anemone.step(dt: dt, t: Float(tick) * dt, fish: fish)
            for arm in anemone.arms {
                #expect(arm.pos[0] == arm.root)
                for k in 1..<Anemone.nodes {
                    let p = arm.pos[k]
                    let floor = arm.profile[k].x * (k == Anemone.nodes - 1 ? Anemone.tipLength : 1)
                    #expect(p.x.isFinite && p.y.isFinite && p.z.isFinite)
                    #expect(p.y >= floor)
                }
            }
        }
        #expect(anemone.arms.contains { arm in arm.bend.contains { simd_length_squared($0) > 0.01 } })
    }

    @Test(arguments: [Float(0.7), Float(0.9), Float(1.1)], [UInt64(7), 2_770_075_649])
    func creviceClearsTheTentaclesAsTheyBend(rx: Float, seed: UInt64) throws {
        var rng = RNG(seed)
        let anemone = Anemone(rx: rx, rz: 0.7, count: Int(36 * rx / 0.9), rng: &rng)
        let rocks = anemone.crevice
        try #require(!rocks.isEmpty && rocks.count.isMultiple(of: 3))
        let height = rocks.map(\.position.y).max() ?? 0
        #expect(height <= 0.15 && rocks.contains { $0.position.y < 0 })
        let fish = Fish()
        let dt: Float = 1 / 60
        for tick in 0..<1200 {
            let t = Float(tick) * dt
            fish.pos = V3(1.35 * cos(t), 0.60, 0.48 + 0.19 * sin(t * 0.8))
            fish.vel = V3(-1.35 * sin(t), 0, 0.15 * cos(t * 0.8))
            anemone.step(dt: dt, t: t, fish: fish)
            guard tick.isMultiple(of: 3) else { continue }
            for arm in anemone.arms {
                for k in arm.pos.indices {
                    let p = arm.pos[k]
                    let radius = arm.profile[k].x * (k == Anemone.nodes - 1 ? Anemone.tipLength : 1)
                    let nodeTouches = touchesRock(p, radius: radius, rocks: rocks, height: height)
                    try #require(!nodeTouches, "tick \(tick), node \(k): \(p), radius \(radius)")
                    if k > 0 {
                        let midpoint = lerp(arm.pos[k - 1], p, 0.5)
                        let middleRadius = lerp(arm.profile[k - 1].x, arm.profile[k].x, 0.5)
                        let linkTouches = touchesRock(midpoint, radius: middleRadius, rocks: rocks, height: height)
                        try #require(!linkTouches, "tick \(tick), link \(k): \(midpoint), radius \(middleRadius)")
                    }
                }
            }
        }
    }

    private func touchesRock(_ p: V3, radius: Float, rocks: [AnemoneBase.Vertex], height: Float) -> Bool {
        guard p.y - radius <= height else { return false }
        let radiusSquared = radius * radius
        func distanceToEdge(_ a: V3, _ b: V3) -> Float {
            let edge = b - a
            let t = clamp01(simd_dot(p - a, edge) / simd_length_squared(edge))
            return simd_length_squared(p - (a + edge * t))
        }
        for i in stride(from: 0, to: rocks.count, by: 3) {
            let a = rocks[i].position, b = rocks[i + 1].position, c = rocks[i + 2].position
            let normal = rocks[i].normal
            let distance = simd_dot(p - a, normal)
            guard abs(distance) < radius else { continue }
            let onFace =
                simd_dot(simd_cross(b - a, p - a), normal) >= 0
                && simd_dot(simd_cross(c - b, p - b), normal) >= 0
                && simd_dot(simd_cross(a - c, p - c), normal) >= 0
            if onFace || min(distanceToEdge(a, b), distanceToEdge(b, c), distanceToEdge(c, a)) < radiusSquared {
                return true
            }
        }
        return false
    }
}
