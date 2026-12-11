import Foundation
import Testing

@testable import AsciineEngine

struct OceanDriveContinuityTests {
    @Test func trafficWarmsUpAndAdmitsTripsAtTheSelectedTimeOfDay() throws {
        func street(at civilSeconds: Int) throws -> OceanDriveScene {
            let options = SceneOptions(clock: .fixed(civilSeconds))
            return try #require(
                SceneChoice.oceanDrive.make(cols: 48, rows: 24, cellAspect: 2, seed: 7, options: options)
                    as? OceanDriveScene)
        }
        let midnight = try street(at: 0)
        let morning = try street(at: 8 * 3600)
        let noon = try street(at: 12 * 3600)
        let evening = try street(at: 17 * 3600 + 30 * 60)
        #expect(midnight.traffic.cars.count < noon.traffic.cars.count)

        for scene in [midnight, morning, noon, evening] { scene.advance(240) }
        let quietTrip = try #require(midnight.traffic.cars.map(\.id).max())
        let normalTrip = try #require(noon.traffic.cars.map(\.id).max())
        let morningTrip = try #require(morning.traffic.cars.map(\.id).max())
        let eveningTrip = try #require(evening.traffic.cars.map(\.id).max())
        #expect(quietTrip < normalTrip && normalTrip < morningTrip && normalTrip < eveningTrip)
    }

    @Test func cycleTrafficMatchesAcrossAdvanceSizes() throws {
        let batched = try OceanDriveScene(cols: 48, rows: 24, cellAspect: 2, seed: 7, clock: .cycle)
        let stepped = try OceanDriveScene(cols: 48, rows: 24, cellAspect: 2, seed: 7, clock: .cycle)
        let midnight = try OceanDriveScene(cols: 48, rows: 24, cellAspect: 2, seed: 7, clock: .fixed(0))
        #expect(batched.traffic.cars == midnight.traffic.cars)
        batched.advance(125)
        for _ in 0..<125 { stepped.advance(1) }
        midnight.advance(125)
        expectSameState(batched, stepped)
        #expect(batched.traffic.cars != midnight.traffic.cars)
    }

    @Test func reframePreservesActiveWeatherTrafficAndFutureClockSamples() throws {
        let calendar = Calendar.autoupdatingCurrent
        let day = Date(timeIntervalSince1970: 1_700_000_000)
        let morning = calendar.startOfDay(for: day)
        let noon = try #require(calendar.date(bySettingHour: 12, minute: 0, second: 0, of: day))
        var date = morning
        let street = try OceanDriveScene(cols: 192, rows: 60, cellAspect: 2, seed: 17, clock: .fixed(0), now: { date })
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

    @Test func configurationAndCPUDrawsPreserveAuthoritativeState() throws {
        func street() throws -> OceanDriveScene {
            try OceanDriveScene(cols: 192, rows: 60, cellAspect: 2, seed: 7, clock: .fixed(0))
        }
        let drawn = try street(), control = try street()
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
        let injected = try OceanDriveScene(
            cols: 48, rows: 24, cellAspect: 2, seed: 7, traffic: model, trafficEnabled: false, clock: .fixed(0))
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
