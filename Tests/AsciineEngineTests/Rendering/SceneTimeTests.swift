import Foundation
import simd
import Testing

@testable import AsciineEngine

struct SceneTimeTests {

    @Test func liveGapCapsOceanButSpheresConsumesElapsedTime() throws {
        let calendar = Calendar.autoupdatingCurrent
        let midnight = calendar.startOfDay(for: Date(timeIntervalSince1970: 1_700_000_000))
        let noon = try #require(calendar.date(bySettingHour: 12, minute: 0, second: 0, of: midnight))
        var civil = midnight
        let scene = OceanDriveScene(cols: 32, rows: 16, cellAspect: 2, seed: 7, clock: .local, now: { civil })
        let night = OceanDriveScene(cols: 32, rows: 16, cellAspect: 2, seed: 7, clock: .local, now: { midnight })
        #expect(scene.traffic.cars == night.traffic.cars)
        let before = scene.environment
        civil = noon
        scene.advanceLive(elapsed: 12 * 3600)
        night.advanceLive(elapsed: 12 * 3600)
        guard scene.weather.tick == 6, scene.traffic.tick == 6, scene.environment != before,
            !scene.needsRestart
        else { throw VerificationFailure("A live gap replayed history or kept stale civil lighting") }
        scene.advance(60)
        night.advance(60)
        guard scene.weather.tick == 3606, scene.traffic.tick == 3606 else {
            throw VerificationFailure("Offline replay lost ticks")
        }
        #expect(scene.traffic.tick == night.traffic.tick)
        let noonTrip = try #require(scene.traffic.cars.map(\.id).max())
        let nightTrip = try #require(night.traffic.cars.map(\.id).max())
        #expect(noonTrip > nightTrip)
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
