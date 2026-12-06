import Foundation
import simd
import Testing

@testable import AsciineEngine

struct SceneTimeTests {

    @Test func liveGapCapsOceanButSpheresConsumesElapsedTime() throws {
        var civil = Date(timeIntervalSince1970: 0)
        let scene = OceanDriveScene(cols: 32, rows: 16, cellAspect: 2, seed: 7, now: { civil })
        scene.clock = .local
        let before = scene.environment
        civil.addTimeInterval(12 * 3600)
        scene.advanceLive(elapsed: 12 * 3600)
        guard scene.weather.tick == 6, scene.traffic.tick == 6, scene.environment != before,
            !scene.needsRestart
        else { throw VerificationFailure("A live gap replayed history or kept stale civil lighting") }
        scene.advance(60)
        guard scene.weather.tick == 3606, scene.traffic.tick == 3606 else {
            throw VerificationFailure("Offline replay lost ticks")
        }
        let spheres = SpheresIndependentScene(cols: 32, rows: 16, cellAspect: 2)
        spheres.advanceLive(elapsed: 7 * 3600)
        guard spheres.time == 7 * 3600, spheres.needsRestart else {
            throw VerificationFailure("Float clock rollover was lost")
        }
    }
}

extension SceneTimeTests {
    @Test func sharedLiveDeliveryDiscardsBacklogAndOfflineSeekRemainsExact() throws {
        var delivery = ScheduledTicks()
        let stepped = SteppedWorld()
        let gap = delivery.consume(21_600)
        stepped.advanceLive(by: try #require(gap))
        #expect(stepped.tick == 6)
        #expect(delivery.consume(21_600) == nil)
        #expect(delivery.consume(21_599) == nil)
        let next = delivery.consume(21_601)
        stepped.advanceLive(by: try #require(next))
        #expect(stepped.tick == 7)
        stepped.seek(to: 21_602)
        #expect(stepped.tick == 21_602)
    }
}

private final class SteppedWorld: SharedWorld {
    private(set) var tick = 0

    func seek(to tick: Int) { self.tick = tick }
    func makeView(display _: DisplayRegion, metrics _: GridMetrics) -> RenderScene {
        fatalError("Scheduled tick fixture has no display")
    }
}
