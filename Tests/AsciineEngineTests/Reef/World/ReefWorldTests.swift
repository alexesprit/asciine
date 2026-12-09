import Foundation
import simd
import Testing

@testable import AsciineEngine

struct ReefWorldTests {

    @Test func liveFishStartsVaryBySeedAndScatterOnce() {
        let live = ReefScene(cols: 120, rows: 64, cellAspect: 2, seed: 7, clock: .fixed(43_200))
        let replay = ReefScene(cols: 120, rows: 64, cellAspect: 2, seed: 7, clock: .fixed(43_200))
        let other = ReefScene(cols: 120, rows: 64, cellAspect: 2, seed: 9, clock: .fixed(43_200))
        let fixedStart = live.world.fish.pos
        for scene in [live, replay, other] { scene.advanceLive(elapsed: 0) }
        let spawn = live.world.fish.pos
        #expect(spawn != fixedStart && spawn != other.world.fish.pos)
        #expect(spawn == replay.world.fish.pos && live.world.fish.yaw == replay.world.fish.yaw)
        live.advanceLive(elapsed: 0)
        #expect(spawn == live.world.fish.pos)
    }

    @Test func offlineReefMatchesIndividualSteps() throws {
        let batched = ReefScene(cols: 120, rows: 64, cellAspect: 2, seed: 7, clock: .fixed(43_200))
        let individual = ReefScene(cols: 120, rows: 64, cellAspect: 2, seed: 7, clock: .fixed(43_200))
        batched.advance(4)
        for _ in 0..<240 { individual.advance(1 / 60) }
        guard batched.time == individual.time, batched.world.fish.pos == individual.world.fish.pos,
            batched.cam == individual.cam
        else { throw VerificationFailure("Offline Reef replay changed with step partition") }
    }

    @Test func clamReactsOnceAndReopensAfterTheFishPasses() {
        let scene = ReefScene(cols: 120, rows: 64, cellAspect: 2, seed: 7, clock: .fixed(43_200))
        let world = scene.world
        world.fish.pos = world.clam.mouth
        let before = world.bubbles.count
        scene.advance(1 / 60)
        #expect(world.bubbles.count == before + 3)
        var clam = world.clam
        var extraSnaps = 0
        for _ in 0..<30 {
            if clam.step(1 / 60, near: clam.mouth) { extraSnaps += 1 }
        }
        #expect(clam.opening == 0)
        for _ in 0..<360 {
            if clam.step(1 / 60, near: clam.mouth) { extraSnaps += 1 }
        }
        #expect(extraSnaps == 0)
        #expect(clam.opening == 1)
        let departed = clam.step(1 / 60, near: clam.mouth + V3(2, 0, 0))
        let returned = clam.step(1 / 60, near: clam.mouth)
        #expect(!departed && returned)
    }
}

extension ReefWorldTests {
    @Test(arguments: [false, true]) func reefLifeRemainsBoundedAcrossHabitats(portrait: Bool) throws {
        let scene = ReefScene(cols: portrait ? 72 : 220, rows: 64, cellAspect: 2, seed: 7, clock: .fixed(43_200))
        let world = scene.world
        let roots = world.anemone.arms.map(\.root)
        let snowCount = world.snow.count
        var liveBubbles = Set<Float>(), expiredBubble = false
        for second in 1...150 {
            scene.advance(1)
            let fish = world.fish
            try #require(abs(fish.pos.x) < 3.8 && (0.28...3.6).contains(fish.pos.y), "elapsed \(second)")
            try #require((-0.9...2.5).contains(fish.pos.z) && (0...1).contains(fish.speed), "elapsed \(second)")
            try #require(abs(simd_length(fish.F) - 1) < 0.00001 && abs(simd_dot(fish.F, fish.U)) < 0.00001)
            try #require(simd_distance(simd_cross(fish.F, fish.U), fish.S) < 0.00001)
            try #require(world.snow.count == snowCount)
            try #require(world.bubbles.count <= 54 && world.bubbles.allSatisfy { $0.p.y >= 0.05 && $0.p.y.isFinite })
            let newBubbles = Set(world.bubbles.map(\.ph))
            expiredBubble = expiredBubble || !liveBubbles.subtracting(newBubbles).isEmpty
            liveBubbles = newBubbles
            for (arm, root) in zip(world.anemone.arms, roots) {
                try #require(arm.pos.first == root)
                try #require(
                    arm.links.indices.allSatisfy { k in
                        abs(simd_distance(arm.pos[k], arm.pos[k + 1]) - arm.links[k]) < 0.00001
                    })
            }
        }
        #expect(expiredBubble)
    }

    @Test func fractionalTicksAccumulateAndNonpositiveInputsDoNotAdvance() {
        let scene = ReefScene(cols: 120, rows: 64, cellAspect: 2, seed: 7, clock: .fixed(43_200))
        let start = scene.world.fish.pos
        scene.advance(0)
        scene.advance(-1)
        scene.advance(0.008)
        #expect(scene.world.fish.pos == start)
        scene.advance(0.009)
        let control = ReefScene(cols: 120, rows: 64, cellAspect: 2, seed: 7, clock: .fixed(43_200))
        control.advance(1 / 60)
        #expect(scene.world.fish.pos == control.world.fish.pos)
        #expect(scene.world.fish.pos != start)
    }
}

extension ReefWorldTests {
    @Test func drawingReefDoesNotConsumeSimulationStateOrFutureRandomness() {
        let drawn = ReefScene(cols: 80, rows: 40, cellAspect: 2, seed: 7, clock: .fixed(43_200))
        let control = ReefScene(cols: 80, rows: 40, cellAspect: 2, seed: 7, clock: .fixed(43_200))
        drawn.advance(17)
        control.advance(17)
        let cpu = drawn.makeCPU()
        for _ in 0..<3 { _ = cpu.render(measure: false, profile: nil) }
        let a = drawn.world, b = control.world
        for dt: Float in [0, 7, 30] {
            drawn.advance(dt)
            control.advance(dt)
            #expect(a.fish.pos == b.fish.pos && a.fish.vel == b.fish.vel && a.fish.phase == b.fish.phase)
            #expect(a.anemone.arms.map(\.pos) == b.anemone.arms.map(\.pos))
            #expect(a.snow.map(\.p) == b.snow.map(\.p))
            #expect(a.bubbles.map(\.p) == b.bubbles.map(\.p) && a.bubbles.map(\.ph) == b.bubbles.map(\.ph))
        }
        #expect(drawn.reframed(cols: 40, rows: 80, cellAspect: 2) == nil)
    }
}
