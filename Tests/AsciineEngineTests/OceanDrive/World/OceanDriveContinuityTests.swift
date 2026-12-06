import Foundation
import Testing

@testable import AsciineEngine

struct OceanDriveContinuityTests {
    @Test func reframePreservesActiveWeatherTrafficAndFutureClockSamples() throws {
        let calendar = Calendar.autoupdatingCurrent
        let day = Date(timeIntervalSince1970: 1_700_000_000)
        let morning = calendar.startOfDay(for: day)
        let noon = try #require(calendar.date(bySettingHour: 12, minute: 0, second: 0, of: day))
        var date = morning
        let street = OceanDriveScene(cols: 192, rows: 60, cellAspect: 2, seed: 17, now: { date })
        street.configure(SceneOptions(rain: .on, clock: .local))
        street.advance(8)
        let resized = try #require(street.reframed(cols: 110, rows: 96, cellAspect: 1.5) as? OceanDriveScene)
        #expect(resized.cam != street.cam)
        #expect(!street.traffic.cars.isEmpty)
        #expect(street.weather.hasDrops && street.weather.wetness > 0)
        expectSameState(street, resized)
        let sampledEnvironment = resized.environment
        date = noon
        resized.advance(0)
        #expect(resized.environment == sampledEnvironment)
        for elapsed: Float in [0.125, 1, 5, 28] {
            street.advance(elapsed)
            resized.advance(elapsed)
            expectSameState(street, resized)
        }
        #expect(resized.environment != sampledEnvironment)
    }

    @Test func configurationAndCPUDrawsPreserveAuthoritativeState() {
        func street() -> OceanDriveScene {
            OceanDriveScene(cols: 192, rows: 60, cellAspect: 2, seed: 7)
        }
        let drawn = street(), control = street()
        drawn.advance(15)
        control.advance(15)
        let options = SceneOptions(rain: .dynamic, clock: .cycle)
        for scene in [drawn, control] {
            let cars = scene.traffic.cars
            let history = scene.weather.births
            let displacement = scene.weather.displacement
            scene.configure(options)
            #expect(scene.traffic.cars == cars)
            #expect(scene.weather.births == history)
            #expect(scene.weather.displacement == displacement)
        }
        let cpu = drawn.makeCPU()
        for _ in 0..<3 { _ = cpu.render(measure: false, profile: nil) }
        expectSameState(drawn, control)
        drawn.advance(23)
        control.advance(23)
        expectSameState(drawn, control)
    }

    @Test func disabledTrafficStaysDisabledWhileInjectedTrafficStillAdvances() throws {
        let options = SceneOptions(environment: ["ASCIINE_OCEAN_NO_TRAFFIC": "1"])
        let street = try #require(
            SceneChoice.oceanDrive.make(cols: 48, rows: 24, cellAspect: 2, seed: 7, options: options)
                as? OceanDriveScene)
        let resized = try #require(street.reframed(cols: 24, rows: 48, cellAspect: 2) as? OceanDriveScene)
        resized.advance(20)
        #expect(resized.weather.tick == 1200)
        #expect(resized.traffic.tick == 0)
        #expect(resized.traffic.cars.isEmpty)
        let model = OceanDriveTraffic(seed: 7, settings: OceanDriveGeometry.trafficSettings, warmupTicks: 1800)
        let injected = OceanDriveScene(
            cols: 48, rows: 24, cellAspect: 2, seed: 7, traffic: model, trafficEnabled: false)
        injected.advance(20)
        #expect(injected.traffic.tick == 1200)
        #expect(injected.traffic.cars != model.cars)
    }

    private func expectSameState(_ a: OceanDriveScene, _ b: OceanDriveScene, source: SourceLocation = #_sourceLocation)
    {
        #expect(a.traffic.tick == b.traffic.tick, sourceLocation: source)
        #expect(
            a.traffic.cars.sorted { $0.id < $1.id } == b.traffic.cars.sorted { $0.id < $1.id }, sourceLocation: source)
        #expect(a.weather.tick == b.weather.tick, sourceLocation: source)
        #expect(a.weather.mode == b.weather.mode && a.weather.intensity == b.weather.intensity, sourceLocation: source)
        #expect(
            a.weather.wetness == b.weather.wetness && a.weather.hasDrops == b.weather.hasDrops, sourceLocation: source)
        #expect(a.weather.births == b.weather.births && a.weather.wind == b.weather.wind, sourceLocation: source)
        #expect(a.weather.displacement == b.weather.displacement, sourceLocation: source)
        #expect(a.environment == b.environment && a.clock == b.clock, sourceLocation: source)
    }
}
