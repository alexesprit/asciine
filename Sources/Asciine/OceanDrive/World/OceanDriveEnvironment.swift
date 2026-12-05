import simd

struct OceanDriveEnvironment: Equatable {
    static let midnight = Self(seconds: 0)
    let direction: V3
    let ambient: Float
    let tint: V3
    let neon, windows, streetLamps, vehicleLamps: Float
    let skyTop, skyBottom: V3
    let backingOpacity: Float

    init(seconds: Double) {
        let angle = Float(seconds / 86400 * 2 * Double.pi)
        let elevation = -cos(angle)
        let day = smooth(-0.3, 0.45, elevation)
        let twilight = 1 - smooth(0, 0.48, abs(elevation))
        backingOpacity = 0.84 * max(day, twilight)
        let morning = smooth(-1, 1, sin(angle))
        let sun = norm(V3(sin(angle), max(0.08, elevation), 0.55))
        direction = lerp(V3(-0.42, 0.48, 0.76), sun, day)
        ambient = lerp(0.32, 0.55, day)
        tint = lerp(V3(repeating: 1), lerp(V3(1, 0.68, 0.59), V3(1, 0.85, 0.72), morning), twilight)
        neon = lerp(1, 0.54, day)
        windows = lerp(0.87, 0.43, day)
        streetLamps = lerp(1, 0.32, day)
        vehicleLamps = lerp(1, 0.48, day)
        skyTop = lerp(lerp(rgb(15, 18, 45), rgb(28, 63, 93), day), rgb(45, 41, 75), twilight)
        skyBottom = lerp(
            lerp(rgb(44, 35, 60), rgb(57, 84, 94), day),
            lerp(rgb(94, 48, 60), rgb(108, 68, 56), morning), twilight)
    }
}
