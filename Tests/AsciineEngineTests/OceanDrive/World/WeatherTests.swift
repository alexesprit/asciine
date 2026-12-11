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

    @Test func atmosphereEvolvesContinuouslyWhenRainIsOffAndClockIsFixed() throws {
        let scene = try OceanDriveScene(
            cols: 64, rows: 32, cellAspect: 2, seed: 11, trafficEnabled: false,
            clock: .fixed(14 * 3600), weatherRates: WeatherRates(atmosphereScale: 6))
        scene.rainMode = .off
        var minCov: Float = 1, maxCov: Float = 0
        var minHaze: Float = 1, maxHaze: Float = 0
        var minSun: Float = 1, maxSun: Float = 0
        var distinctSkies = Set<SIMD3<Int>>()
        var previous = scene.environment
        for _ in 0..<480 {
            scene.advance(0.5)
            let env = scene.environment
            #expect(scene.weather.intensity == 0 && scene.weather.wetness == 0)
            #expect(abs(env.cloudCoverage - previous.cloudCoverage) < 0.20)
            #expect(abs(env.haze - previous.haze) < 0.16)
            minCov = min(minCov, env.cloudCoverage)
            maxCov = max(maxCov, env.cloudCoverage)
            minHaze = min(minHaze, env.haze)
            maxHaze = max(maxHaze, env.haze)
            minSun = min(minSun, env.sunIntensity)
            maxSun = max(maxSun, env.sunIntensity)
            distinctSkies.insert(SIMD3(Int(env.skyTop.x * 255), Int(env.skyTop.y * 255), Int(env.skyTop.z * 255)))
            previous = env
        }
        #expect(minCov < 0.25 && maxCov > 0.72)
        #expect(maxHaze - minHaze > 0.30)
        #expect(maxSun > minSun * 2.5)
        #expect(distinctSkies.count > 10)
    }

    @Test func cloudsBuildBeforeRainfallAndLingerDuringPostRainClearing() {
        var weather = OceanDriveWeather(seed: 7, mode: .dynamic)
        var preRainCloud: Float = 0
        var heavyRainCloud: Float = 0
        var heavyRainDensity: Float = 0
        var postRainWetCloudy = false
        for second in 1...180 {
            weather.advance(to: second * OceanDriveWeather.hz)
            if second == 54 {
                // Seed 7 dynamic shower begins right after second 54; clouds should already be building.
                #expect(weather.intensity == 0)
                preRainCloud = weather.cloudCoverage
            }
            if weather.intensity > 0.85 {
                heavyRainCloud = max(heavyRainCloud, weather.cloudCoverage)
                heavyRainDensity = max(heavyRainDensity, weather.cloudDensity)
            }
            if second > 110 && weather.intensity == 0 && weather.wetness > 0.3 && weather.cloudCoverage > 0.35 {
                postRainWetCloudy = true
            }
        }
        #expect(preRainCloud > 0.45)
        #expect(heavyRainCloud > 0.85 && heavyRainDensity > 0.75)
        #expect(postRainWetCloudy)
    }

    @Test func celestialLightingVariesByPhaseElevationAndWeather() throws {
        let midnight = 0.0
        let fullMoon = OceanDriveEnvironment(
            seconds: midnight, weather: .clear, celestial: OceanDriveCelestial(lunarPhase: 0.5))
        let partialMoon = OceanDriveEnvironment(
            seconds: midnight, weather: .clear,
            celestial: OceanDriveCelestial(lunarPhase: 0.25, moonHourAngle: .pi))
        let newMoon = OceanDriveEnvironment(
            seconds: midnight, weather: .clear,
            celestial: OceanDriveCelestial(lunarPhase: 0.0, moonHourAngle: .pi))
        let moonBelow = OceanDriveEnvironment(
            seconds: midnight, weather: .clear,
            celestial: OceanDriveCelestial(lunarPhase: 0.5, moonHourAngle: 0))
        let overcastFullMoon = OceanDriveEnvironment(
            seconds: midnight,
            weather: OceanDriveWeather(seed: 7, override: WeatherOverride(preset: .overcast)).atmosphere,
            celestial: OceanDriveCelestial(lunarPhase: 0.5))
        #expect(fullMoon.sunIntensity == 0)
        #expect(fullMoon.moonIntensity > 0.7)
        #expect(partialMoon.moonIntensity > 0.15 && partialMoon.moonIntensity < fullMoon.moonIntensity * 0.6)
        #expect(newMoon.moonIntensity == 0)
        #expect(moonBelow.moonIntensity == 0)
        #expect(overcastFullMoon.moonIntensity < fullMoon.moonIntensity * 0.25)

        // Twilight with both Sun and Moon above the horizon simultaneously.
        let twilightBoth = OceanDriveEnvironment(
            seconds: 17.5 * 3600, weather: .clear,
            celestial: OceanDriveCelestial(lunarPhase: 0.35, moonHourAngle: 0.75 * .pi))
        #expect(twilightBoth.sunIntensity > 0.1 && twilightBoth.moonIntensity > 0.1)

        // Lunar phase evolves independently and does not repeat every simulated day (120s cycle).
        let day1 = try OceanDriveScene(cols: 48, rows: 24, cellAspect: 2, seed: 7, trafficEnabled: false, clock: .cycle)
        let phase0 = day1.celestial.lunarPhase
        day1.advance(120)
        #expect(abs(day1.celestial.lunarPhase - phase0) > 0.05)
    }

    @Test func reframePreservesWeatherOverrideAndCelestialState() throws {
        let scene = try OceanDriveScene(
            cols: 64, rows: 32, cellAspect: 2, seed: 13, trafficEnabled: false,
            clock: .fixed(14 * 3600), weatherOverride: WeatherOverride(preset: .hazy),
            celestial: OceanDriveCelestial(lunarPhase: 0.3, moonHourAngle: .pi))
        scene.advance(10)
        let reframed = try #require(scene.reframed(cols: 96, rows: 48, cellAspect: 2) as? OceanDriveScene)
        #expect(reframed.weather.cloudCoverage == scene.weather.cloudCoverage)
        #expect(reframed.weather.haze == scene.weather.haze)
        #expect(reframed.weather.cloudDisplacement == scene.weather.cloudDisplacement)
        #expect(reframed.celestial == scene.celestial)
        #expect(reframed.environment == scene.environment)
    }

    @Test func skyFieldCloudsAndCelestialDisksMatchAtmosphere() {
        let noon = 14.0 * 3600
        let clearEnv = OceanDriveEnvironment(
            seconds: noon, weather: OceanDriveWeather(seed: 7, override: WeatherOverride(preset: .clear)).atmosphere)
        let partlyEnv = OceanDriveEnvironment(
            seconds: noon,
            weather: OceanDriveWeather(seed: 7, override: WeatherOverride(preset: .partlyCloudy)).atmosphere)
        let overcastEnv = OceanDriveEnvironment(
            seconds: noon,
            weather: OceanDriveWeather(seed: 7, override: WeatherOverride(preset: .overcast)).atmosphere)

        let clearSky = clearEnv.skyField()
        let partlySky = partlyEnv.skyField()
        let overcastSky = overcastEnv.skyField()
        #expect(clearSky.isEnabled && partlySky.isEnabled && overcastSky.isEnabled)
        #expect(clearSky.disk0ColorAndGlow.w > 0 && clearSky.disk1ColorAndPhase.w < 0)

        // Downward rays never intersect the virtual cloud plane.
        #expect(overcastSky.cloudDensity(origin: V3(0, 5, 0), direction: V3(0, -0.3, -1)) == 0)
        // Average cloud density across upper sky increases from clear -> partly cloudy -> overcast.
        let sampleDirs = (-3...3).map { i in norm(V3(Float(i) * 0.25, 0.24, -1)) }
        let clearAvg = sampleDirs.map { clearSky.cloudDensity(origin: V3(0, 5, 0), direction: $0) }.reduce(0, +)
        let partlyAvg = sampleDirs.map { partlySky.cloudDensity(origin: V3(0, 5, 0), direction: $0) }.reduce(0, +)
        let overcastAvg = sampleDirs.map { overcastSky.cloudDensity(origin: V3(0, 5, 0), direction: $0) }.reduce(0, +)
        #expect(partlyAvg > clearAvg + 0.05 && overcastAvg > partlyAvg + 0.5)

        // Pure cloud-offset drift is not a lighting cut, while a weather jump is.
        var drifted = partlySky
        drifted.cloudLayout.z += 25
        drifted.cloudLayout.w -= 14
        #expect(!drifted.hasSignificantChange(from: partlySky))
        #expect(overcastSky.hasSignificantChange(from: clearSky))

        // Phased Moon disk is enabled above horizon and disabled below horizon.
        let moonUp = OceanDriveEnvironment(
            seconds: 0, weather: .clear,
            celestial: OceanDriveCelestial(lunarPhase: 0.25, moonHourAngle: 100 * .pi / 180)
        ).skyField()
        let moonDown = OceanDriveEnvironment(
            seconds: 0, weather: .clear,
            celestial: OceanDriveCelestial(lunarPhase: 0.25, moonHourAngle: 0)
        ).skyField()
        #expect(moonUp.disk1ColorAndPhase.w >= 0 && moonUp.disk1ColorAndPhase.x > 0)
        #expect(moonDown.disk1ColorAndPhase.w < 0)
    }

    @Test func asciiSkyResolvesCloudsCelestialPhasesAndSparsityAcrossRegimes() throws {
        let origin = V3(4.5, 6.2, 20.2)
        let reservedRainGlyphs: Set<UInt8> = [ch("/"), ch("\\"), ch("|"), ch("'")]
        var skyRays: [V3] = []
        for row in 0..<18 {
            let elev = 0.04 + Float(row) * 0.018
            for col in -20...20 {
                skyRays.append(norm(V3(0.2 + Float(col) * 0.025, elev, -1)))
            }
        }

        func occupancy(_ preset: WeatherPreset, seconds: Double = 14 * 3600) -> (fraction: Float, glyphs: Set<UInt8>) {
            let env = OceanDriveEnvironment(
                seconds: seconds,
                weather: OceanDriveWeather(seed: 7, override: WeatherOverride(preset: preset)).atmosphere)
            let sky = env.skyField()
            var count = 0
            var glyphs = Set<UInt8>()
            for dir in skyRays {
                if let cell = ASCIISky.resolve(sky: sky, origin: origin, direction: dir) {
                    count += 1
                    glyphs.insert(cell.glyph)
                    #expect(!reservedRainGlyphs.contains(cell.glyph))
                    #expect((cell.glyph & explicitGlyphBit) == 0)
                }
            }
            return (Float(count) / Float(skyRays.count), glyphs)
        }

        let clear = occupancy(.clear)
        let partly = occupancy(.partlyCloudy)
        let overcast = occupancy(.overcast)
        let rain = occupancy(.heavyRain)
        #expect(clear.fraction < 0.05)
        #expect(partly.fraction > 0.15 && partly.fraction < 0.90)
        // Overcast and heavy rain must convey cloud texture without filling the sky wall-to-wall.
        #expect(overcast.fraction > 0.15 && overcast.fraction < 0.78)
        #expect(rain.fraction > 0.15 && rain.fraction < 0.80)
        #expect(!overcast.glyphs.contains(ch("@")) && !rain.glyphs.contains(ch("@")))

        // Lunar phases: full Moon produces more lit ASCII cells than crescent, and New Moon produces none.
        func moonCells(phase: Double, preset: WeatherPreset = .clear) -> Int {
            let env = OceanDriveEnvironment(
                seconds: 0,
                weather: OceanDriveWeather(seed: 7, override: WeatherOverride(preset: preset)).atmosphere,
                celestial: OceanDriveCelestial(lunarPhase: phase, moonHourAngle: 102 * .pi / 180))
            let sky = env.skyField()
            let center = env.moonDirection
            let right = norm(simd_cross(V3(0, 1, 0), center))
            let up = simd_cross(center, right)
            var hits = 0
            for dy in -6...6 {
                for dx in -6...6 {
                    let dir = norm(center + right * (Float(dx) * 0.012) + up * (Float(dy) * 0.012))
                    if ASCIISky.resolve(sky: sky, origin: origin, direction: dir) != nil { hits += 1 }
                }
            }
            return hits
        }
        let fullCount = moonCells(phase: 0.5)
        let quarterCount = moonCells(phase: 0.25)
        let newCount = moonCells(phase: 0.0)
        #expect(fullCount > quarterCount && quarterCount > 5)
        #expect(newCount == 0)
        // Physical cloud opacity occludes the Moon behind heavy overcast.
        let occludedFull = moonCells(phase: 0.5, preset: .heavyRain)
        #expect(occludedFull < fullCount)

        // Temporal stability during slow movement: adjacent 0.1s frames change only a tiny fraction
        // of sky cells, and changed cloud cells step gradually rather than flickering abruptly.
        let rampOrder = Array(" .,-~:=+*".utf8)
        let driftScene = try OceanDriveScene(
            cols: 96, rows: 30, cellAspect: 2, seed: 7, trafficEnabled: false,
            clock: .fixed(14 * 3600), weatherOverride: WeatherOverride(preset: .partlyCloudy))
        func sampleSkyRowGrid(_ env: OceanDriveEnvironment) -> [Int] {
            let sky = env.skyField()
            return skyRays.map { dir in
                guard let cell = ASCIISky.resolve(sky: sky, origin: origin, direction: dir) else { return 0 }
                return rampOrder.firstIndex(of: cell.glyph) ?? 0
            }
        }
        var previous = sampleSkyRowGrid(driftScene.environment)
        var maxChangedFraction: Float = 0
        var maxJump = 0
        for _ in 0..<20 {
            driftScene.advance(0.1)
            let current = sampleSkyRowGrid(driftScene.environment)
            var changed = 0
            for (a, b) in zip(previous, current) where a != b {
                changed += 1
                maxJump = max(maxJump, abs(a - b))
            }
            maxChangedFraction = max(maxChangedFraction, Float(changed) / Float(previous.count))
            previous = current
        }
        #expect(maxChangedFraction < 0.03)
        #expect(maxJump <= 1)
    }

    @Test func atmosphericHazeAndCloudShadowParametersScaleCoherently() {
        let noon = 14.0 * 3600
        func env(_ preset: WeatherPreset) -> OceanDriveEnvironment {
            OceanDriveEnvironment(
                seconds: noon, weather: OceanDriveWeather(seed: 7, override: WeatherOverride(preset: preset)).atmosphere
            )
        }
        let clear = env(.clear)
        let partly = env(.partlyCloudy)
        let hazy = env(.hazy)
        let rain = env(.heavyRain)
        #expect(clear.hazeDensity == 0 && clear.traceAtmosphere(toneCompression: 1) == .none)
        #expect(partly.hazeDensity > 0 && hazy.hazeDensity > partly.hazeDensity && rain.hazeDensity >= hazy.hazeDensity)
        #expect(hazy.hazeMaxOpacity > partly.hazeMaxOpacity && rain.hazeMaxOpacity > hazy.hazeMaxOpacity)
        #expect(clear.cloudShadowStrength == 0 && partly.cloudShadowStrength > 0.4)

        // Tone-compression inversion lifts linear haze color above display haze color at midday.
        let linearHaze = hazy.traceAtmosphere(toneCompression: hazy.daylightCompression)
        #expect(linearHaze.hazeColor.x > hazy.hazeColor.x * 1.5)

        // Cloud transmittance reduces direct light when clouds and shadow strength are present.
        let cloudSky = partly.skyField(cloudShadowStrength: 0.9)
        let noShadowSky = partly.skyField(cloudShadowStrength: 0)
        let sampleTrans = (-4...4).map { i in
            cloudSky.cloudTransmittance(point: V3(Float(i) * 20, 0, -25), lightDirection: partly.sunDirection)
        }
        #expect(sampleTrans.min()! < 0.85 && sampleTrans.max()! <= 1.0)
        #expect(noShadowSky.cloudTransmittance(point: .zero, lightDirection: partly.sunDirection) == 1)
        #expect(cloudSky.cloudTransmittance(point: .zero, lightDirection: V3(0, -0.5, 0)) == 1)
    }

    @Test func artificialLightingRespondsSmoothlyToDaytimeStormsWithHysteresis() {
        let noon = 14.0 * 3600
        func env(_ preset: WeatherPreset, seconds: Double = noon) -> OceanDriveEnvironment {
            OceanDriveEnvironment(
                seconds: seconds,
                weather: OceanDriveWeather(seed: 7, override: WeatherOverride(preset: preset)).atmosphere)
        }
        let clearDay = env(.clear)
        let overcastDay = env(.overcast)
        let stormDay = env(.heavyRain)
        let clearNight = env(.clear, seconds: 0)

        // Heavy rain and dark overcast at fixed 14:00 brighten all artificial lighting channels smoothly.
        #expect(clearDay.ambientGloom == 0 && overcastDay.ambientGloom > 0.3 && stormDay.ambientGloom > 0.9)
        #expect(overcastDay.vehicleLamps > clearDay.vehicleLamps && stormDay.vehicleLamps > overcastDay.vehicleLamps)
        #expect(overcastDay.streetLamps > clearDay.streetLamps && stormDay.streetLamps > overcastDay.streetLamps)
        #expect(overcastDay.neon > clearDay.neon && stormDay.neon > overcastDay.neon)
        #expect(overcastDay.windows > clearDay.windows && stormDay.windows > overcastDay.windows)
        #expect(stormDay.windowOccupancy > clearDay.windowOccupancy + 0.1)
        #expect(stormDay.roadLightExposure > clearDay.roadLightExposure * 2.5)
        #expect(stormDay.vehicleSpotGain > clearDay.vehicleSpotGain * 2.0)

        // Clear midnight preserves baseline vehicleLamps = 1.0 and late-night window occupancy drop.
        #expect(clearNight.vehicleLamps == 1)
        let lateNight = env(.clear, seconds: 3.75 * 3600)
        #expect(clearNight.windowOccupancy > lateNight.windowOccupancy * 2.5)

        // Hysteresis: dynamic weather evolves ambientGloom smoothly without rapid per-second jumps or flicker.
        var weather = OceanDriveWeather(seed: 19, mode: .dynamic, rates: WeatherRates(atmosphereScale: 2))
        var previous = weather.ambientGloom
        var maxStepPerSecond: Float = 0
        var signFlips = 0
        var lastDir = 0
        for second in 1...240 {
            weather.advance(to: second * OceanDriveWeather.hz)
            let delta = weather.ambientGloom - previous
            maxStepPerSecond = max(maxStepPerSecond, abs(delta))
            let dir = delta > 0.001 ? 1 : (delta < -0.001 ? -1 : 0)
            if dir != 0 && lastDir != 0 && dir != lastDir { signFlips += 1 }
            if dir != 0 { lastDir = dir }
            previous = weather.ambientGloom
        }
        #expect(maxStepPerSecond <= 0.15)
        #expect(signFlips <= 12)

        // Heavy daytime storm gloom also activates curb street lamps while clear midday keeps them off.
        #expect(!clearDay.roadLampsOn)
        #expect(stormDay.roadLampsOn)
    }

    @Test func liveConfigureAppliesAndClearsDiagnosticOverridesWithoutResettingTimeline() throws {
        let scene = try OceanDriveScene(
            cols: 64, rows: 32, cellAspect: 2, seed: 7, trafficEnabled: false, clock: .fixed(14 * 3600))
        scene.advance(5)
        scene.configure(
            SceneOptions(
                rain: .dynamic, clock: .fixed(14 * 3600),
                weatherOverride: WeatherOverride(preset: .heavyRain), weatherSpeed: 4,
                celestial: OceanDriveCelestial(lunarPhase: 0.25, moonHourAngle: 100 * .pi / 180)))
        #expect(scene.weather.cloudCoverage > 0.9 && scene.weather.intensity > 0.9)
        #expect(scene.weather.rates.atmosphereScale == 4)
        #expect(abs(scene.celestial.lunarPhase - 0.25) < 0.001)
        #expect(scene.environment.ambientGloom > 0.9 && scene.environment.roadLampsOn)

        // Clearing overrides resumes dynamic evolution from current state rather than resetting the scene.
        scene.configure(SceneOptions(rain: .dynamic, clock: .fixed(14 * 3600)))
        #expect(scene.weather.override == nil)
        #expect(scene.weather.rates.atmosphereScale == 1)
        #expect(scene.celestial.moonHourAngle == nil)
        #expect(abs(scene.celestial.lunarPhase - 0.25) < 0.001)
    }
    @Test func changingAtmosphereSpeedKeepsItsPositionAndLeavesPrecipitationTimeAlone() {
        let hz = OceanDriveWeather.hz
        let rates = WeatherRates(cloudTransitionPerSecond: 120, hazeTransitionPerSecond: 120)
        var normal = OceanDriveWeather(seed: 19, rates: rates)
        normal.advance(to: 80 * hz)
        var faster = normal
        faster.rates.atmosphereScale = 8
        #expect(faster.atmosphere == normal.atmosphere)
        faster.advance(to: 81 * hz)
        normal.advance(to: 88 * hz)
        #expect(abs(faster.cloudCoverage - normal.cloudCoverage) < 1e-6)
        #expect(abs(faster.cloudDensity - normal.cloudDensity) < 1e-6)
        #expect(abs(faster.haze - normal.haze) < 1e-6)

        var rain = OceanDriveWeather(seed: 19, mode: .dynamic)
        rain.advance(to: 40 * hz)
        var fasterClouds = rain
        fasterClouds.rates.atmosphereScale = 8
        fasterClouds.advance(to: 100 * hz)
        rain.advance(to: 100 * hz)
        #expect(fasterClouds.births == rain.births)
        #expect(fasterClouds.wetness == rain.wetness)
        #expect(fasterClouds.cloudDisplacement != rain.cloudDisplacement)
    }

    @Test func phaseAndAngleOverridesOperateIndependently() throws {
        let scene = try OceanDriveScene(
            cols: 48, rows: 24, cellAspect: 2, seed: 11, trafficEnabled: false, clock: .cycle)
        let natural = scene.celestial
        scene.configureMoon(phase: nil, angle: .pi)
        scene.advance(6)
        #expect(scene.celestial.moonHourAngle == .pi)
        #expect(scene.celestial.lunarPhase == natural.at(simulationSeconds: 6, cycleMode: true).lunarPhase)
        scene.configureEnvironment(SceneOptions(clock: .cycle, weatherOverride: WeatherOverride(preset: .hazy)))
        scene.configureMoon(phase: nil, angle: .pi)
        scene.advance(4)
        #expect(scene.celestial.lunarPhase == natural.at(simulationSeconds: 10, cycleMode: true).lunarPhase)

        scene.configureMoon(phase: 0.25, angle: .pi)
        scene.advance(2)
        #expect(scene.celestial == OceanDriveCelestial(lunarPhase: 0.25, moonHourAngle: .pi))
        scene.configureMoon(phase: 0.25, angle: nil)
        let direction = scene.environment.moonDirection
        scene.advance(2)
        #expect(scene.celestial.lunarPhase == 0.25)
        #expect(scene.environment.moonDirection != direction)

        let reframed = try #require(scene.reframed(cols: 64, rows: 32, cellAspect: 2) as? OceanDriveScene)
        reframed.configureMoon(phase: nil, angle: nil)
        #expect(reframed.celestial.lunarPhase == 0.25)
        reframed.advance(2)
        #expect(
            reframed.celestial.lunarPhase
                == OceanDriveCelestial(lunarPhase: 0.25)
                .at(simulationSeconds: 2, cycleMode: true).lunarPhase)
    }

    @Test func invisibleMoonMovementDoesNotInvalidateStaticLighting() {
        let first = OceanDriveEnvironment(seconds: 0, celestial: .init(lunarPhase: 0.5, moonHourAngle: 0))
        let second = OceanDriveEnvironment(seconds: 0, celestial: .init(lunarPhase: 0.5, moonHourAngle: .pi / 4))
        #expect(first.moonRasterStrength == 0 && second.moonRasterStrength == 0)
        #expect(first.moonDirection != second.moonDirection)
        #expect(!second.needsCPURelight(comparedTo: first))
        let lit = OceanDriveEnvironment(seconds: 0, celestial: .init(lunarPhase: 0.5, moonHourAngle: .pi))
        #expect(lit.needsCPURelight(comparedTo: second))
    }

}
