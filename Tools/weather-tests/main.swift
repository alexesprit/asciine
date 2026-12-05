import simd

precondition(RainMode(saved: false) == .off && RainMode(saved: true) == .on)
precondition(RainMode(saved: "dynamic") == .dynamic && RainMode(saved: nil) == .off)
for mode in RainMode.allCases {
    var frequent = OceanDriveWeather(seed: 7, mode: mode)
    var sparse = frequent
    var low: Float = 1, high: Float = 0
    var residualWetness = false
    for tick in 1...(OceanDriveWeather.hz * 3600) {
        let last = frequent
        frequent.advance(to: tick)
        precondition((0...1).contains(frequent.intensity) && (0...1).contains(frequent.wetness))
        precondition(abs(frequent.intensity - last.intensity) < 0.003)
        precondition(abs(frequent.wetness - last.wetness) < 0.002)
        precondition(simd_distance(frequent.wind, last.wind) < 0.02)
        precondition(frequent.births.count == OceanDriveWeather.historyCount)
        precondition(tick - frequent.births[0].tick < OceanDriveWeather.birthTicks * OceanDriveWeather.historyCount)
        low = min(low, frequent.intensity)
        high = max(high, frequent.intensity)
        if !frequent.hasDrops && frequent.wetness > 0.1 { residualWetness = true }
        if tick.isMultiple(of: 149) {
            sparse.advance(to: tick)
            // Repeated consumers of the same published time cannot advance the weather.
            sparse.advance(to: tick)
            precondition(sparse.births == frequent.births && sparse.wind == frequent.wind)
            precondition(sparse.displacement == frequent.displacement && sparse.wetness == frequent.wetness)
        }
    }
    switch mode {
    case .off: precondition(high == 0 && frequent.wetness == 0)
    case .on: precondition(low > 0 && low < 0.2 && high > 0.85)
    case .dynamic: precondition(low == 0 && high > 0.85 && residualWetness)
    }
}
var changing = OceanDriveWeather(seed: 9)
changing.mode = .on
changing.advance(to: 1)
precondition(changing.intensity > 0 && changing.intensity < 0.01 && changing.wetness < 0.01)
changing.advance(to: 60 * 100)
let established = changing
changing.mode = .off
changing.advance(to: changing.tick + 1)
precondition(changing.births == established.births && changing.intensity < established.intensity)
changing.advance(to: 60 * 112)
precondition(!changing.hasDrops && changing.intensity == 0 && changing.wetness > 0.1)
let residual = changing.wetness
changing.advance(to: 60 * 120)
precondition(changing.wetness < residual && changing.wetness > 0)
changing.advance(to: 60 * 240)
precondition(changing.wetness == 0)
print("Weather modes, migration, continuity, wetness, replay and one-hour resource bounds passed.")

// Every tile contributes at most one trajectory per live generation, regardless of session length.
var storm = OceanDriveWeather(seed: 7, mode: .on)
var minLength = Int.max, maxLength = 0
var slowest = Int.max, fastest = 0
for tick in stride(from: 30, through: 7200, by: 30) {
    storm.advance(to: tick)
    let birth = storm.births.last!
    let right = SIMD2<Float>(1, 0)
    let tile = SIMD2(48, 32)
    var start = storm
    start.advance(to: tick + 18)
    var end = start
    end.advance(to: tick + 30)
    let first = RainGeneration(birth, weather: start, right: right)
    let next = RainGeneration(birth, weather: end, right: right)
    for x in 0..<20 {
        guard let a = first.drop(tileX: x, tileY: 1, tile: tile, seed: storm.seed),
            let b = next.drop(tileX: x, tileY: 1, tile: tile, seed: storm.seed)
        else { continue }
        precondition(b.head >= a.head && b.head < tile.y && b.head - b.length + 1 >= 0)
        precondition((0..<tile.x).contains(b.x) && abs(b.x - a.x) <= 2 && b.light > 0)
        minLength = min(minLength, b.length)
        maxLength = max(maxLength, b.length)
        slowest = min(slowest, b.head - a.head)
        fastest = max(fastest, b.head - a.head)
    }
}
precondition(minLength == 1 && maxLength > 2 && fastest > slowest)
print("Particle speed, length, wind travel and tile bounds passed.")

var fast = OceanDriveWeather(seed: 9, rates: WeatherRates(wettingPerSecond: 0.15))
fast.mode = .on
fast.advance(to: established.tick)
precondition(fast.wetness > established.wetness && fast.wind == established.wind)
