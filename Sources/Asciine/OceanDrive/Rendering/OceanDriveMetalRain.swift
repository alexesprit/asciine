import simd

/// Birth samples shared by oceanDrive_resolve and the post-resolve trace_ocean_overlay.
struct OceanDriveMetalRain {
    let grid: SIMD3<UInt32>
    let splash: SIMD2<UInt32>
    var count: UInt32
    var samples = simd_float4x4()

    init(_ scene: OceanDriveScene, visible: Bool = true) {
        let weather = scene.weather
        let tile = RainGeneration.tile(rows: scene.rows, aspect: scene.cam.aspect)
        grid = SIMD3(weather.seed, UInt32(tile.x), UInt32(tile.y))
        splash = SIMD2(UInt32(truncatingIfNeeded: weather.tick), visible ? weather.intensity.bitPattern : 0)
        count = visible && weather.hasDrops ? UInt32(weather.births.count) : 0
        let right = SIMD2(scene.cam.right.x, scene.cam.right.z)
        for (index, birth) in weather.births.prefix(Int(count)).enumerated() {
            samples[index] = RainGeneration(birth, weather: weather, right: right).sample
        }
    }
}
