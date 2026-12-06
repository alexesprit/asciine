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
