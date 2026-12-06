import Foundation
import simd
import Testing

@testable import AsciineEngine

struct ReefWorldTests {

    @Test func offlineReefMatchesIndividualSteps() throws {
        let batched = ReefScene(cols: 120, rows: 64, cellAspect: 2, seed: 7)
        let individual = ReefScene(cols: 120, rows: 64, cellAspect: 2, seed: 7)
        batched.advance(4)
        for _ in 0..<240 { individual.advance(1 / 60) }
        guard batched.time == individual.time, batched.world.fish.pos == individual.world.fish.pos,
            batched.cam == individual.cam
        else { throw VerificationFailure("Offline Reef replay changed with step partition") }
    }
}

extension ReefWorldTests {
    @Test(arguments: [false, true]) func reefLifeRemainsBoundedAcrossHabitats(portrait: Bool) throws {
        let scene = ReefScene(cols: portrait ? 72 : 220, rows: 64, cellAspect: 2, seed: 7)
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
                    zip(arm.pos, arm.pos.dropFirst()).allSatisfy {
                        abs(simd_distance($0, $1) - arm.link) < 0.00001
                    })
            }
        }
        #expect(expiredBubble)
    }

    @Test func fractionalTicksAccumulateAndNonpositiveInputsDoNotAdvance() {
        let scene = ReefScene(cols: 120, rows: 64, cellAspect: 2, seed: 7)
        let start = scene.world.fish.pos
        scene.advance(0)
        scene.advance(-1)
        scene.advance(0.008)
        #expect(scene.world.fish.pos == start)
        scene.advance(0.009)
        let control = ReefScene(cols: 120, rows: 64, cellAspect: 2, seed: 7)
        control.advance(1 / 60)
        #expect(scene.world.fish.pos == control.world.fish.pos)
        #expect(scene.world.fish.pos != start)
    }
}
