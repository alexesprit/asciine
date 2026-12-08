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

struct WeatherRates {
    var variationSeconds: Float = 48
    var episodeSeconds: Float = 102
    var transitionPerSecond: Float = 0.13
    var wettingPerSecond: Float = 0.075
    var dryingPerSecond: Float = 0.013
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

    var mode: RainMode
    let seed: UInt32
    private let phases: SIMD4<Float>
    private let rates: WeatherRates
    private(set) var tick = 0
    private(set) var intensity: Float = 0
    private(set) var wetness: Float = 0
    private(set) var wind = SIMD2<Float>.zero  // horizontal world velocity, metres/second
    private(set) var displacement = SIMD2<Double>.zero
    private(set) var births: [Birth] = []
    private(set) var hasDrops = false

    init(seed: UInt64, mode: RainMode = .off, rates: WeatherRates = WeatherRates()) {
        precondition(rates.variationSeconds.isFinite && rates.variationSeconds >= 1)
        precondition(rates.episodeSeconds.isFinite && rates.episodeSeconds >= 1)
        precondition(
            [rates.transitionPerSecond, rates.wettingPerSecond, rates.dryingPerSecond].allSatisfy {
                $0.isFinite && $0 > 0
            })
        self.mode = mode
        self.rates = rates
        self.seed = UInt32(truncatingIfNeeded: seed ^ (seed >> 32))
        var rng = RNG(seed)
        phases = SIMD4(rng.uni(), rng.uni(), rng.uni(), rng.uni())
        // Seed live drops for a scene opened in the middle of a shower.
        tick = -2 * Self.hz
        intensity = target(at: Float(tick) / Float(Self.hz))
        wetness = 0.55 * intensity
        advance(to: 0)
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

    mutating func advance(to targetTick: Int) {
        let dt = 1 / Float(Self.hz)
        while tick < targetTick {
            tick += 1
            let t = Float(tick) * dt
            let target = target(at: t)
            let step = rates.transitionPerSecond * dt
            intensity += max(-step, min(step, target - intensity))
            let dry = 1 - intensity
            wetness = clamp01(
                wetness + dt
                    * (rates.wettingPerSecond * intensity * (1 - wetness)
                        - rates.dryingPerSecond * dry * dry * dry))
            let heading = 1.3 * sin(t * 0.043 + TAU * phases.y) + TAU * phases.w
            let pulse = smooth(0.60, 1, sin(t * 0.21 + TAU * phases.x))
            let speed = 0.46 + 0.32 * sin(t * 0.115 + TAU * phases.z) + 0.65 * intensity + 0.9 * pulse
            wind = SIMD2(cos(heading), sin(heading)) * speed
            displacement += SIMD2<Double>(wind) * Double(dt)
            if tick.isMultiple(of: Self.birthTicks) {
                if births.count == Self.historyCount { births.removeFirst() }
                births.append(Birth(tick: tick, intensity: intensity, displacement: displacement))
                hasDrops = births.contains { $0.intensity > 0 }
            }
        }
    }
}
