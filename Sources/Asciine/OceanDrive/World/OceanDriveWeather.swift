import simd

package enum RainMode: String, CaseIterable {
    case off, on, dynamic

    package init(saved: Any?) {
        if let raw = saved as? String, let mode = Self(rawValue: raw) {
            self = mode
        } else {
            self = (saved as? Bool) == true ? .on : .off
        }
    }
}

enum WeatherPreset: String, CaseIterable {
    case clear
    case partlyCloudy = "partly-cloudy"
    case hazy
    case overcast
    case lightRain = "light-rain"
    case heavyRain = "heavy-rain"
    case postRain = "post-rain"
}

struct WeatherOverride: Equatable {
    var cloudCoverage: Float?
    var cloudDensity: Float?
    var haze: Float?
    var rainIntensity: Float?
    var wetness: Float?
    var windSpeed: Float?

    init(
        cloudCoverage: Float? = nil, cloudDensity: Float? = nil, haze: Float? = nil,
        rainIntensity: Float? = nil, wetness: Float? = nil, windSpeed: Float? = nil
    ) {
        self.cloudCoverage = cloudCoverage.map(clamp01)
        self.cloudDensity = cloudDensity.map(clamp01)
        self.haze = haze.map(clamp01)
        self.rainIntensity = rainIntensity.map(clamp01)
        self.wetness = wetness.map(clamp01)
        self.windSpeed = windSpeed.map { max(0, $0) }
    }

    init(preset: WeatherPreset) {
        switch preset {
        case .clear:
            self.init(
                cloudCoverage: 0.06, cloudDensity: 0.12, haze: 0.08, rainIntensity: 0, wetness: 0, windSpeed: 0.55)
        case .partlyCloudy:
            self.init(
                cloudCoverage: 0.44, cloudDensity: 0.45, haze: 0.20, rainIntensity: 0, wetness: 0, windSpeed: 0.85)
        case .hazy:
            self.init(
                cloudCoverage: 0.28, cloudDensity: 0.30, haze: 0.82, rainIntensity: 0, wetness: 0, windSpeed: 0.40)
        case .overcast:
            self.init(
                cloudCoverage: 0.92, cloudDensity: 0.78, haze: 0.42, rainIntensity: 0, wetness: 0, windSpeed: 1.05)
        case .lightRain:
            self.init(
                cloudCoverage: 0.84, cloudDensity: 0.72, haze: 0.54, rainIntensity: 0.32, wetness: 0.65, windSpeed: 1.25
            )
        case .heavyRain:
            self.init(
                cloudCoverage: 0.98, cloudDensity: 0.95, haze: 0.76, rainIntensity: 0.94, wetness: 0.96, windSpeed: 1.85
            )
        case .postRain:
            self.init(
                cloudCoverage: 0.42, cloudDensity: 0.42, haze: 0.32, rainIntensity: 0, wetness: 0.78, windSpeed: 0.75)
        }
    }
}

struct WeatherRates {
    var variationSeconds: Float = 48
    var episodeSeconds: Float = 102
    var transitionPerSecond: Float = 0.13
    var wettingPerSecond: Float = 0.075
    var dryingPerSecond: Float = 0.013
    var cloudTransitionPerSecond: Float = 0.055
    var hazeTransitionPerSecond: Float = 0.045
    var atmosphereScale: Float = 1
}

/// Fixed simulation ticks and a finite history of birth conditions. No per-drop state.
struct OceanDriveWeather {
    static let hz = 60
    static let fallSpeedMultiplier = 2
    // Shorter-lived streaks need proportionally more births to keep the same density.
    static let birthTicks = hz / (2 * fallSpeedMultiplier)
    static let historyCount = 4

    struct Birth: Equatable {
        let tick: Int
        let intensity: Float
        let displacement: SIMD2<Double>
    }

    struct Atmosphere: Equatable {
        static let clear = Self(
            cloudCoverage: 0.06, cloudDensity: 0.12, haze: 0.08, rainIntensity: 0, wetness: 0,
            wind: SIMD2(0.5, 0), cloudDisplacement: .zero, ambientGloom: 0)

        let cloudCoverage: Float
        let cloudDensity: Float
        let haze: Float
        let rainIntensity: Float
        let wetness: Float
        let wind: SIMD2<Float>
        let cloudDisplacement: SIMD2<Double>
        let ambientGloom: Float
    }

    var mode: RainMode
    var override: WeatherOverride? {
        didSet {
            if let override {
                if let c = override.cloudCoverage { cloudCoverage = c }
                if let d = override.cloudDensity { cloudDensity = d }
                if let h = override.haze { haze = h }
                if let r = override.rainIntensity { intensity = r }
                if let w = override.wetness { wetness = w }
                ambientGloom = Self.gloomTarget(
                    coverage: cloudCoverage, density: cloudDensity, haze: haze, rain: intensity)
            }
        }
    }
    let seed: UInt32
    private let phases: SIMD4<Float>
    private let atmospherePhases: SIMD4<Float>
    var rates: WeatherRates {
        didSet {
            if oldValue.atmosphereScale != rates.atmosphereScale {
                atmosphereTickOffset +=
                    Double(tick) * (Double(oldValue.atmosphereScale) - Double(rates.atmosphereScale))
            }
        }
    }
    private var atmosphereTickOffset = 0.0
    private(set) var tick = 0
    private(set) var intensity: Float = 0
    private(set) var wetness: Float = 0
    private(set) var cloudCoverage: Float = 0.06
    private(set) var cloudDensity: Float = 0.12
    private(set) var haze: Float = 0.08
    private(set) var ambientGloom: Float = 0
    private(set) var wind = SIMD2<Float>.zero  // horizontal world velocity, metres/second
    private(set) var displacement = SIMD2<Double>.zero
    private(set) var cloudDisplacement = SIMD2<Double>.zero
    private(set) var births: [Birth] = []
    private(set) var hasDrops = false

    var atmosphere: Atmosphere {
        Atmosphere(
            cloudCoverage: cloudCoverage, cloudDensity: cloudDensity, haze: haze,
            rainIntensity: intensity, wetness: wetness, wind: wind, cloudDisplacement: cloudDisplacement,
            ambientGloom: ambientGloom)
    }

    init(
        seed: UInt64, mode: RainMode = .off, rates: WeatherRates = WeatherRates(),
        override: WeatherOverride? = nil
    ) {
        precondition(rates.variationSeconds.isFinite && rates.variationSeconds >= 1)
        precondition(rates.episodeSeconds.isFinite && rates.episodeSeconds >= 1)
        precondition(rates.atmosphereScale.isFinite && rates.atmosphereScale > 0)
        precondition(
            [
                rates.transitionPerSecond, rates.wettingPerSecond, rates.dryingPerSecond,
                rates.cloudTransitionPerSecond, rates.hazeTransitionPerSecond,
            ].allSatisfy { $0.isFinite && $0 > 0 })
        self.mode = mode
        self.rates = rates
        self.override = override
        self.seed = UInt32(truncatingIfNeeded: seed ^ (seed >> 32))
        var rng = RNG(seed)
        phases = SIMD4(rng.uni(), rng.uni(), rng.uni(), rng.uni())
        atmospherePhases = SIMD4(rng.uni(), rng.uni(), rng.uni(), rng.uni())
        // Seed live drops and atmospheric state for a scene opened mid-weather.
        tick = -2 * Self.hz
        let startTime = Float(tick) / Float(Self.hz)
        let startRain = override?.rainIntensity ?? target(at: startTime)
        intensity = startRain
        wetness = override?.wetness ?? (0.55 * startRain)
        let startAtmo = atmosphereTargets(
            at: startTime, atmosphericTime: startTime * rates.atmosphereScale, rainNow: startRain)
        cloudCoverage = override?.cloudCoverage ?? startAtmo.coverage
        cloudDensity = override?.cloudDensity ?? startAtmo.density
        haze = override?.haze ?? startAtmo.haze
        ambientGloom = Self.gloomTarget(
            coverage: cloudCoverage, density: cloudDensity, haze: haze, rain: intensity)
        advance(to: 0)
    }

    static func gloomTarget(coverage: Float, density: Float, haze: Float, rain: Float) -> Float {
        let cloudOpacity = clamp01(coverage * (0.35 + 0.65 * density))
        return clamp01(
            smooth(0.45, 0.96, cloudOpacity) * 0.65
                + smooth(0.05, 0.70, rain) * 0.62
                + smooth(0.45, 0.95, haze) * 0.22)
    }

    private func target(at time: Float) -> Float {
        if mode == .off { return 0 }
        let angle = TAU * (time / rates.variationSeconds + phases.x)
        let wave = 0.5 + 0.42 * sin(angle) + 0.08 * sin(angle * 0.56 + phases.y * TAU)
        if mode == .on { return 0.13 + 0.87 * smooth(0.12, 0.88, wave) }
        let cycles = time / rates.episodeSeconds + phases.z
        let cycle = floor(cycles)
        let phase = cycles - cycle
        let episode = hash01(Int(cycle), Int(seed))
        let end = 0.60 + 0.18 * episode
        let envelope = smooth(0, 0.18, phase) * (1 - smooth(end - 0.20, end, phase))
        let swell = 0.5 + 0.5 * cos(TAU * (3 * phase / end - 0.95 + 0.14 * (episode - 0.5)))
        return envelope * (0.43 + 0.57 * smooth(0.08, 0.90, 0.80 * swell + 0.20 * wave))
    }

    private func regimeSample(index: Int) -> SIMD3<Float> {
        let s = Int(seed)
        let pick = hash01(index &* 3 &+ 11, s ^ 0x517C_C1B7)
        let detail = hash01(index &* 7 &+ 29, s ^ 0x2F6E_2B1F)
        let moisture = hash01(index &* 13 &+ 47, s ^ 0x1B87_3593)
        // Four natural dry/atmospheric regimes: clear, partly cloudy, humid/hazy, dry overcast.
        if pick < 0.28 {
            return SIMD3(lerp(0.04, 0.18, detail), lerp(0.10, 0.26, detail), lerp(0.06, 0.22, moisture))
        } else if pick < 0.56 {
            return SIMD3(lerp(0.30, 0.58, detail), lerp(0.34, 0.58, detail), lerp(0.14, 0.34, moisture))
        } else if pick < 0.78 {
            return SIMD3(lerp(0.20, 0.52, detail), lerp(0.28, 0.48, detail), lerp(0.56, 0.84, moisture))
        } else {
            return SIMD3(lerp(0.76, 0.95, detail), lerp(0.60, 0.84, detail), lerp(0.34, 0.58, moisture))
        }
    }

    private func atmosphereTargets(at time: Float, atmosphericTime at: Float, rainNow: Float)
        -> (coverage: Float, density: Float, haze: Float)
    {
        // Smooth aperiodic progression across hashed weather regimes (~110s average) + incommensurate waves.
        let scaled = at / 108 + atmospherePhases.x * 7
        let knot = Int(floor(scaled))
        let frac = scaled - floor(scaled)
        let blend = frac * frac * (3 - 2 * frac)
        let a = regimeSample(index: knot)
        let b = regimeSample(index: knot + 1)
        let base = lerp(a, b, blend)
        let macroWave =
            0.08 * sin(at * (TAU / 241) + atmospherePhases.y * TAU)
            + 0.06 * sin(at * (TAU / 389) + atmospherePhases.z * TAU)
        let hazeWave = 0.07 * sin(at * (TAU / 307) + atmospherePhases.w * TAU)
        var coverage = clamp01(base.x + macroWave)
        var density = clamp01(base.y + macroWave * 0.9)
        var targetHaze = clamp01(base.z + hazeWave)

        // Couple cloud build-up ahead of rain, heavy-rain overcast, and post-rain cloud persistence.
        let rainAhead = mode == .off ? 0 : max(target(at: time + 18), target(at: time + 9))
        let rainBehind = mode == .off ? 0 : max(target(at: time - 14), target(at: time - 26) * 0.7)
        let stormBuild = max(rainNow, rainAhead * 0.92)
        if stormBuild > 0 {
            // Allow occasional lighter sun-shower breaks during mild rain, but keep heavy rain overcast.
            let sunShowerBreak = (1 - smooth(0.18, 0.52, rainNow)) * smooth(0.72, 0.95, 1 - base.x) * 0.24
            let minCoverage = clamp01(lerp(0.54, 0.96, smooth(0.02, 0.65, stormBuild)) - sunShowerBreak)
            let minDensity = clamp01(lerp(0.45, 0.94, smooth(0.02, 0.75, stormBuild)) - sunShowerBreak * 0.7)
            coverage = max(coverage, minCoverage)
            density = max(density, minDensity)
            let rainHaze = lerp(0.32, 0.78, smooth(0.05, 0.90, max(rainNow, stormBuild * 0.7)))
            targetHaze = max(targetHaze, rainHaze)
        }
        if rainBehind > 0.05 {
            let linger = smooth(0.05, 0.65, rainBehind)
            coverage = max(coverage, lerp(0.38, 0.72, linger))
            density = max(density, lerp(0.34, 0.64, linger))
            targetHaze = max(targetHaze, lerp(0.26, 0.48, linger))
        }
        return (coverage, density, targetHaze)
    }

    mutating func advance(to targetTick: Int) {
        let dt = 1 / Float(Self.hz)
        while tick < targetTick {
            tick += 1
            let t = Float(tick) * dt
            let rainGoal = override?.rainIntensity ?? target(at: t)
            let rainStep = rates.transitionPerSecond * dt
            if let fixedRain = override?.rainIntensity {
                intensity = fixedRain
            } else {
                intensity += max(-rainStep, min(rainStep, rainGoal - intensity))
            }
            if let fixedWetness = override?.wetness {
                wetness = fixedWetness
            } else {
                let dry = 1 - intensity
                wetness = clamp01(
                    wetness + dt
                        * (rates.wettingPerSecond * intensity * (1 - wetness)
                            - rates.dryingPerSecond * dry * dry * dry))
            }
            let atmosphericTime = Float(Double(tick) * Double(rates.atmosphereScale) + atmosphereTickOffset) * dt
            let atmoGoal = atmosphereTargets(at: t, atmosphericTime: atmosphericTime, rainNow: intensity)
            let cloudStep = rates.cloudTransitionPerSecond * rates.atmosphereScale * dt
            let hazeStep = rates.hazeTransitionPerSecond * rates.atmosphereScale * dt
            if let fixedCov = override?.cloudCoverage {
                cloudCoverage = fixedCov
            } else {
                cloudCoverage = clamp01(
                    cloudCoverage + max(-cloudStep, min(cloudStep, atmoGoal.coverage - cloudCoverage)))
            }
            if let fixedDen = override?.cloudDensity {
                cloudDensity = fixedDen
            } else {
                cloudDensity = clamp01(
                    cloudDensity + max(-cloudStep, min(cloudStep, atmoGoal.density - cloudDensity)))
            }
            if let fixedHaze = override?.haze {
                haze = fixedHaze
            } else {
                haze = clamp01(haze + max(-hazeStep, min(hazeStep, atmoGoal.haze - haze)))
            }
            // Asymmetric hysteresis slews atmospheric gloom smoothly so artificial lights never flicker.
            let targetGloom = Self.gloomTarget(
                coverage: cloudCoverage, density: cloudDensity, haze: haze, rain: intensity)
            let gloomDelta = targetGloom - ambientGloom
            if abs(gloomDelta) > 0.025 {
                let rate: Float = (gloomDelta > 0 ? 0.065 : 0.032) * rates.atmosphereScale
                let step = rate * dt
                ambientGloom = clamp01(ambientGloom + max(-step, min(step, gloomDelta)))
            }
            let heading = 1.3 * sin(t * 0.043 + TAU * phases.y) + TAU * phases.w
            let pulse = smooth(0.60, 1, sin(t * 0.21 + TAU * phases.x))
            let speed =
                override?.windSpeed
                ?? (0.46 + 0.32 * sin(t * 0.115 + TAU * phases.z) + 0.65 * intensity + 0.9 * pulse)
            wind = SIMD2(cos(heading), sin(heading)) * speed
            displacement += SIMD2<Double>(wind) * Double(dt)
            // Cloud advection scales gently with wind and atmosphere speed so clouds drift steadily.
            cloudDisplacement += SIMD2<Double>(wind) * Double(1.8 * rates.atmosphereScale * dt)
            if tick.isMultiple(of: Self.birthTicks) {
                if births.count == Self.historyCount { births.removeFirst() }
                births.append(Birth(tick: tick, intensity: intensity, displacement: displacement))
                hasDrops = births.contains { $0.intensity > 0 }
            }
        }
    }
}
