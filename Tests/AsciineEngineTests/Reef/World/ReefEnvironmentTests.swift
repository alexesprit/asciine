import Foundation
import simd
import Testing

@testable import AsciineEngine

struct ReefEnvironmentTests {
    private func reef(_ mode: SceneClock, now: @escaping () -> Date = Date.init) -> ReefScene {
        ReefScene(cols: 120, rows: 60, cellAspect: 2, seed: 7, clock: mode, now: now)
    }

    @Test func cycleUsesElapsedTimeAndWraps() {
        let single = reef(.cycle), partitioned = reef(.cycle)
        #expect(single.environment == ReefEnvironment.timed(seconds: 0))
        single.advance(30)
        for _ in 0..<60 { partitioned.advance(0.5) }
        #expect(single.environment == partitioned.environment)
        #expect(single.environment == ReefEnvironment.timed(seconds: 21_600))
        single.advance(90)
        #expect(single.environment == ReefEnvironment.timed(seconds: 0))
        let left = ReefEnvironment.timed(seconds: 86_399.9)
        let right = ReefEnvironment.timed(seconds: 0.1)
        #expect(simd_distance(left.traceKey, right.traceKey) < 0.0001)
        #expect(simd_distance(left.direction, right.direction) < 0.0001)
    }

    @Test func liveCycleUsesUncappedElapsedAfterInitialCallback() throws {
        let slow = reef(.cycle), fast = reef(.cycle)
        slow.advanceLive(elapsed: 1 / 30)
        fast.advanceLive(elapsed: 1 / 60)
        #expect(slow.environment == fast.environment)
        slow.advanceLive(elapsed: 30)
        for _ in 0..<60 { fast.advanceLive(elapsed: 0.5) }
        #expect(slow.environment == fast.environment)
        #expect(slow.environment == ReefEnvironment.timed(seconds: 21_600))
        #expect(slow.time < fast.time)
    }

    @Test func fixedAndLocalFollowConfiguredTime() throws {
        let dawn = try #require(Calendar.current.date(from: DateComponents(year: 2026, month: 2, day: 4, hour: 6)))
        var now = dawn
        let scene = reef(.fixed(0), now: { now })
        #expect(scene.environment == ReefEnvironment.timed(seconds: 0))
        scene.configure(SceneOptions(clock: .local))
        #expect(scene.environment == ReefEnvironment.timed(seconds: 21_600))
        now = dawn.addingTimeInterval(6 * 3600)
        scene.advance(1)
        #expect(scene.environment == ReefEnvironment.timed(seconds: 43_200))
        scene.configure(SceneOptions(clock: .fixed(64_800)))
        scene.advance(3)
        #expect(scene.environment == ReefEnvironment.timed(seconds: 64_800))
        #expect(scene.environmentRevision == 2)
        scene.configure(SceneOptions())
        #expect(scene.environment == ReefEnvironment.timed(seconds: 43_200))
        #expect(SceneClock(argument: "24:00") == nil)
    }

    @Test func civilFreezeAndCycleSpeedAreIndependentOfFishPlayback() {
        let scene = reef(.cycle)
        scene.advanceLive(elapsed: 1 / 60)
        scene.advanceLive(elapsed: 10, playbackRate: 4)
        #expect(scene.environment.seconds == 7_200)
        let beforeFreeze = scene.time
        scene.configureClock(frozen: true, speed: 2)
        scene.advanceLive(elapsed: 10, playbackRate: 4)
        #expect(scene.environment.seconds == 7_200)
        #expect(scene.time > beforeFreeze)
        scene.configureClock(frozen: false, speed: 2)
        scene.advanceLive(elapsed: 10, playbackRate: 1)
        #expect(scene.environment.seconds == 21_600)
    }

    @Test func waterVariationFollowsSimulationTicksIndependentlyOfTheSolarClock() {
        let fixed = reef(.fixed(43_200)), cycle = reef(.cycle)
        let initial = fixed.waterBackdrop
        let sampler = ReefWaterVariation(seed: 7)
        #expect(initial == sampler.sample(at: 0))
        #expect(initial != ReefWaterVariation(seed: 8).sample(at: 0))

        fixed.advance(60)
        for _ in 0..<120 { cycle.advance(0.5) }
        #expect(fixed.environment == cycle.environment)
        #expect(fixed.waterBackdrop != initial)
        #expect(fixed.waterBackdrop == sampler.sample(at: 60))
        #expect(fixed.waterBackdrop == cycle.waterBackdrop)

        fixed.advance(120)
        #expect(fixed.environment == cycle.environment)
        let later = fixed.waterBackdrop
        #expect(later != cycle.waterBackdrop)
        fixed.configure(SceneOptions(clock: .fixed(0)))
        #expect(later == fixed.waterBackdrop)
    }

    @Test func waterBlendIsContinuousAtTheSolarAndVariationBoundaries() {
        let sampler = ReefWaterVariation(seed: 7)
        let water = sampler.sample(at: 97)
        let next = sampler.sample(at: 97.001)
        let prior = sampler.sample(at: 96.999)
        #expect(abs(water.blueBias - next.blueBias) < 0.00001)
        #expect(abs(water.blueBias - prior.blueBias) < 0.00001)
        let before = ReefSunlit.style(environment: .timed(seconds: 86_399.9), water: prior)
        let after = ReefSunlit.style(environment: .timed(seconds: 0.1), water: next)
        #expect(simd_distance(before.top, after.top) < 0.00001)
        #expect(simd_distance(before.bottom, after.bottom) < 0.00001)
    }
}
