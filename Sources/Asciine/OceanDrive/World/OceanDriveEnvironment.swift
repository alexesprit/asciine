import simd

struct OceanDriveEnvironment: Equatable {
    static let midnight = Self(seconds: 0)
    let daylight: Float
    var daylightCompression: Float { daylight * daylight * daylight }
    var daylightGain: Float { 1 + 15 * daylightCompression }
    let direction: V3
    let ambient: Float
    let tint: V3
    let neon, windows, streetLamps, vehicleLamps: Float
    let roadLampsOn: Bool
    let windowOccupancy: Float
    let skyTop, skyBottom: V3
    let backingOpacity: Float

    init(seconds: Double) {
        let angle = Float(seconds / 86400 * 2 * Double.pi)
        let elevation = -cos(angle)
        daylight = smooth(-0.3, 0.45, elevation)
        let twilight = 1 - smooth(0, 0.48, abs(elevation))
        backingOpacity = 0.84 * max(daylight, twilight)
        let morning = smooth(-1, 1, sin(angle))
        let sun = norm(V3(sin(angle), max(0.08, elevation), 0.55))
        direction = lerp(V3(-0.42, 0.48, 0.76), sun, daylight)
        ambient = lerp(0.32, 0.55, daylight)
        tint = lerp(V3(repeating: 1), lerp(V3(1, 0.68, 0.59), V3(1, 0.85, 0.72), morning), twilight)
        neon = lerp(1, 0.54, daylight)
        windows = lerp(0.87, 0.43, daylight)
        streetLamps = lerp(1, 0.32, daylight)
        vehicleLamps = lerp(1, 0.48, daylight)
        let wrapped = (seconds.truncatingRemainder(dividingBy: 86400) + 86400).truncatingRemainder(dividingBy: 86400)
        // Dusk-to-dawn operation follows this scene's 06:00 and 18:00 horizon crossings.
        roadLampsOn = wrapped < 6 * 3600 || wrapped >= 18 * 3600
        let hour = Float(wrapped / 3600)
        let dist = min(abs(hour - 3.75), 24 - abs(hour - 3.75))
        let sleepDip = exp(-(dist * dist) / (2.2 * 2.2))
        windowOccupancy = clamp01(1 - 0.78 * sleepDip - 0.45 * daylight)
        skyTop = lerp(lerp(rgb(15, 18, 45), rgb(28, 63, 93), daylight), rgb(45, 41, 75), twilight)
        skyBottom = lerp(
            lerp(rgb(44, 35, 60), rgb(57, 84, 94), daylight),
            lerp(rgb(94, 48, 60), rgb(108, 68, 56), morning), twilight)
    }
}
