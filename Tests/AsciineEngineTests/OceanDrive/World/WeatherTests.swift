import Testing
import simd

@testable import AsciineEngine

struct WeatherTests {
    @Test func readsStoredRainModes() {
        #expect(RainMode(saved: false) == .off && RainMode(saved: true) == .on)
        #expect(RainMode(saved: "dynamic") == .dynamic && RainMode(saved: nil) == .off)
    }

    @Test(arguments: RainMode.allCases)
    func replaysWeatherAndBoundsStateForOneHour(mode: RainMode) throws {
        var frequent = OceanDriveWeather(seed: 7, mode: mode)
        var sparse = frequent
        var low: Float = 1, high: Float = 0
        var residualWetness = false
        for tick in 1...(OceanDriveWeather.hz * 3600) {
            let last = frequent
            frequent.advance(to: tick)
            try #require((0...1).contains(frequent.intensity) && (0...1).contains(frequent.wetness))
            try #require(abs(frequent.intensity - last.intensity) < 0.003)
            try #require(abs(frequent.wetness - last.wetness) < 0.002)
            try #require(simd_distance(frequent.wind, last.wind) < 0.02)
            try #require(frequent.births.count == OceanDriveWeather.historyCount)
            let oldest = try #require(frequent.births.first)
            try #require(tick - oldest.tick < OceanDriveWeather.birthTicks * OceanDriveWeather.historyCount)
            low = min(low, frequent.intensity)
            high = max(high, frequent.intensity)
            if !frequent.hasDrops && frequent.wetness > 0.1 { residualWetness = true }
            if tick.isMultiple(of: 149) {
                sparse.advance(to: tick)
                // Repeated consumers of the same published time cannot advance the weather.
                sparse.advance(to: tick)
                try #require(sparse.births == frequent.births && sparse.wind == frequent.wind)
                try #require(sparse.displacement == frequent.displacement && sparse.wetness == frequent.wetness)
            }
        }
        switch mode {
        case .off: try #require(high == 0 && frequent.wetness == 0)
        case .on: try #require(low > 0 && low < 0.2 && high > 0.85)
        case .dynamic: try #require(low == 0 && high > 0.85 && residualWetness)
        }
    }

    @Test func driesAfterRainIsTurnedOff() {
        var changing = OceanDriveWeather(seed: 9)
        changing.mode = .on
        changing.advance(to: 1)
        #expect(changing.intensity > 0 && changing.intensity < 0.01 && changing.wetness < 0.01)
        changing.advance(to: 60 * 100)
        let established = changing
        changing.mode = .off
        changing.advance(to: changing.tick + 1)
        #expect(changing.births == established.births && changing.intensity < established.intensity)
        changing.advance(to: 60 * 112)
        #expect(!changing.hasDrops && changing.intensity == 0 && changing.wetness > 0.1)
        let residual = changing.wetness
        changing.advance(to: 60 * 120)
        #expect(changing.wetness < residual && changing.wetness > 0)
        changing.advance(to: 60 * 240)
        #expect(changing.wetness == 0)
    }

    @Test func dynamicShowerSurgesTwiceBeforeDrying() {
        var weather = OceanDriveWeather(seed: 7, mode: .dynamic)
        let samples = [54, 63, 75, 87, 96, 108, 120].map { second in
            weather.advance(to: second * OceanDriveWeather.hz)
            return weather.intensity
        }
        #expect(samples[0] == 0 && samples[6] == 0)
        #expect(samples[1] > 0 && samples[1] < 0.3)
        #expect(samples[2] == 1 && samples[4] > 0.9)
        #expect((0.3...0.6).contains(samples[3]))
        #expect(samples[5] > 0 && samples[5] < 0.3)
    }

    @Test func keepsRainTrajectoriesWithinTiles() throws {
        // Every tile contributes at most one trajectory per live generation, regardless of session length.
        var storm = OceanDriveWeather(seed: 7, mode: .on)
        var minLength = Int.max, maxLength = 0
        var slowest = Int.max, fastest = 0
        for tick in stride(from: OceanDriveWeather.birthTicks, through: 7200, by: OceanDriveWeather.birthTicks) {
            storm.advance(to: tick)
            let birth = try #require(storm.births.last)
            let right = SIMD2<Float>(1, 0)
            let tile = SIMD2(48, 32)
            var start = storm
            start.advance(to: tick + 9)
            var end = start
            end.advance(to: tick + OceanDriveWeather.birthTicks)
            let first = RainGeneration(birth, weather: start, right: right)
            let next = RainGeneration(birth, weather: end, right: right)
            try #require(abs(first.sample.x - 0.30) < 0.0001)
            for x in 0..<20 {
                guard let a = first.drop(tileX: x, tileY: 1, tile: tile, seed: storm.seed),
                    let b = next.drop(tileX: x, tileY: 1, tile: tile, seed: storm.seed)
                else { continue }
                try #require(b.head >= a.head && b.head < tile.y && b.head - b.length + 1 >= 0)
                try #require((0..<tile.x).contains(b.x) && abs(b.x - a.x) <= 2 && b.light > 0)
                minLength = min(minLength, b.length)
                maxLength = max(maxLength, b.length)
                slowest = min(slowest, b.head - a.head)
                fastest = max(fastest, b.head - a.head)
            }
        }
        try #require(minLength == 1 && maxLength > 2 && fastest > slowest)
    }

    @Test func fasterWettingPreservesWind() {
        var established = OceanDriveWeather(seed: 9)
        established.mode = .on
        established.advance(to: 1)
        established.advance(to: 60 * 100)
        var fast = OceanDriveWeather(seed: 9, rates: WeatherRates(wettingPerSecond: 0.15))
        fast.mode = .on
        fast.advance(to: established.tick)
        #expect(fast.wetness > established.wetness && fast.wind == established.wind)
    }
}

extension WeatherTests {
    @Test func windIntegratesOneTickAndBirthHistoryRollsOver() {
        var weather = OceanDriveWeather(seed: 7, mode: .on)
        let before = weather.displacement
        weather.advance(to: 1)
        let expected = SIMD2<Double>(weather.wind) * Double(Float(1) / 60)
        #expect(abs(weather.displacement.x - before.x - expected.x) < 1e-12)
        #expect(abs(weather.displacement.y - before.y - expected.y) < 1e-12)
        weather.advance(to: 74)
        #expect(weather.births.map(\.tick) == [15, 30, 45, 60])
        weather.advance(to: 75)
        #expect(weather.births.map(\.tick) == [30, 45, 60, 75])
        #expect(weather.births.last?.displacement == weather.displacement)
    }
}
