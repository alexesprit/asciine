import simd

/// Session-only solar trajectory override for scene diagnostics.
/// Defaults match Ocean Drive's production solar path (60° azimuth, 64° peak elevation).
struct OceanDriveSolarPath: Equatable {
    static let defaultAzimuthDegrees: Float = 60
    static let defaultPeakElevationDegrees: Float = 64

    var azimuthDegrees: Float = defaultAzimuthDegrees
    var peakElevationDegrees: Float = defaultPeakElevationDegrees
}

struct OceanDriveCelestial: Equatable {
    /// Lunar phase in [0, 1): 0 = New Moon, 0.25 = First Quarter, 0.5 = Full Moon, 0.75 = Last Quarter.
    var lunarPhase: Double
    /// Optional explicit lunar hour angle in radians (0 = nadir, pi/2 = rising, pi = culmination, 3pi/2 = setting).
    /// When nil, the Moon's orbital angle follows `sunAngle - lunarPhase * TAU`.
    var moonHourAngle: Float?

    init(lunarPhase: Double, moonHourAngle: Float? = nil) {
        self.lunarPhase = lunarPhase
        self.moonHourAngle = moonHourAngle
    }

    static let fullMoon = Self(lunarPhase: 0.5, moonHourAngle: nil)

    static func hourAngle(degrees: Float) -> Float {
        let wrapped = degrees.truncatingRemainder(dividingBy: 360)
        return (wrapped < 0 ? wrapped + 360 : wrapped) * Float.pi / 180
    }

    static func seeded(_ seed: UInt64) -> Self {
        var rng = RNG(seed ^ 0x6A09_E667_F3BC_C908)
        return Self(lunarPhase: Double(rng.uni()), moonHourAngle: nil)
    }

    func at(simulationSeconds: Double, cycleMode: Bool) -> Self {
        // Non-integer ratio to the 120s cycle (7.37 simulated days per lunar month) prevents daily repetition.
        let cyclesPerSecond = cycleMode ? (1.0 / (120.0 * 7.37)) : (1.0 / 1800.0)
        let phase = (lunarPhase + simulationSeconds * cyclesPerSecond).truncatingRemainder(dividingBy: 1.0)
        return Self(lunarPhase: phase < 0 ? phase + 1 : phase, moonHourAngle: moonHourAngle)
    }
}

struct OceanDriveEnvironment: Equatable {
    static let midnight = Self(seconds: 0)

    let daylight: Float
    let twilight: Float
    let morning: Float
    var daylightCompression: Float { daylight * daylight * daylight }
    var daylightGain: Float { 1 + 15 * daylightCompression }
    var cloudOpacity: Float { clamp01(cloudCoverage * (0.35 + 0.65 * cloudDensity)) }
    var tracePresentationLift: Float { lerp(1.0, 1.18, daylight * (1 - 0.55 * cloudOpacity)) }
    var roadLightExposure: Float { 0.8 / (1 + 15 * daylightCompression * (1 - 0.82 * ambientGloom)) }
    var vehicleSpotGain: Float { lerp(1, lerp(0.55, 1.45, ambientGloom), daylight) }

    // Independent celestial bodies
    let sunDirection: V3
    let sunElevation: Float
    let sunVisibility: Float
    let sunColor: V3
    let sunIntensity: Float

    let moonDirection: V3
    let moonElevation: Float
    let moonVisibility: Float
    let moonColor: V3
    let moonIntensity: Float
    let lunarPhase: Float
    let lunarIllumination: Float

    // Atmospheric summary carried into renderers and diagnostics
    let cloudCoverage: Float
    let cloudDensity: Float
    let haze: Float
    let rainIntensity: Float
    let wetness: Float
    let ambientGloom: Float
    let cloudDisplacement: SIMD2<Double>

    // Effective lighting & presentation fields
    let direction: V3
    let ambient: Float
    let ambientColor: V3
    let tint: V3
    let sunRasterStrength: Float
    let moonRasterStrength: Float
    let neon, windows, streetLamps, vehicleLamps: Float
    let roadLampsOn: Bool
    let windowOccupancy: Float
    let skyTop, skyBottom: V3
    let backingOpacity: Float

    // Stage 3: analytical atmospheric haze and spatial cloud-shadow parameters
    let hazeColor: V3
    let hazeDensity: Float
    let hazeMaxOpacity: Float
    let hazeEmissionKeep: Float
    let cloudShadowStrength: Float

    private static let sunAzimuth = OceanDriveSolarPath.defaultAzimuthDegrees * Float.pi / 180
    private static let sunColatitude = (90 - OceanDriveSolarPath.defaultPeakElevationDegrees) * Float.pi / 180
    private static let sunEast = V3(cos(sunAzimuth), 0, -sin(sunAzimuth))
    private static let sunSouth = V3(sin(sunAzimuth), 0, cos(sunAzimuth))
    private static let sunPeak = V3(0, cos(sunColatitude), 0) + sunSouth * sin(sunColatitude)

    private static let moonEast = V3(cos(68 * Float.pi / 180), 0, -sin(68 * Float.pi / 180))
    private static let moonSouth = V3(sin(68 * Float.pi / 180), 0, cos(68 * Float.pi / 180))
    private static let moonPeak = V3(0, cos(14 * Float.pi / 180), 0) + moonSouth * sin(14 * Float.pi / 180)

    init(
        seconds: Double, weather: OceanDriveWeather.Atmosphere = .clear,
        celestial: OceanDriveCelestial = .fullMoon,
        solarPath: OceanDriveSolarPath? = nil
    ) {
        let sunAngle = Float(seconds / 86400 * 2 * Double.pi)
        let sunDir: V3
        if let solarPath {
            let azRad = clampf(solarPath.azimuthDegrees, 0, 90) * Float.pi / 180
            let elevRad = clampf(solarPath.peakElevationDegrees, 15, 85) * Float.pi / 180
            let east = V3(cos(azRad), 0, -sin(azRad))
            let south = V3(sin(azRad), 0, cos(azRad))
            let peak = V3(0, sin(elevRad), 0) + south * cos(elevRad)
            sunDir = norm(sin(sunAngle) * east + (-cos(sunAngle)) * peak)
        } else {
            sunDir = norm(sin(sunAngle) * Self.sunEast + (-cos(sunAngle)) * Self.sunPeak)
        }
        sunDirection = sunDir
        sunElevation = sunDir.y
        sunVisibility = smooth(-0.04, 0.14, sunElevation)

        let wrappedPhase = Float(
            (celestial.lunarPhase.truncatingRemainder(dividingBy: 1) + 1)
                .truncatingRemainder(dividingBy: 1))
        lunarPhase = wrappedPhase
        let moonAngle = celestial.moonHourAngle ?? (sunAngle - wrappedPhase * TAU)
        let moonDir = norm(sin(moonAngle) * Self.moonEast + (-cos(moonAngle)) * Self.moonPeak)
        moonDirection = moonDir
        moonElevation = moonDir.y
        moonVisibility = smooth(-0.03, 0.12, moonElevation)

        cloudCoverage = weather.cloudCoverage
        cloudDensity = weather.cloudDensity
        haze = weather.haze
        rainIntensity = weather.rainIntensity
        wetness = weather.wetness
        ambientGloom = weather.ambientGloom
        cloudDisplacement = weather.cloudDisplacement

        daylight = smooth(-0.22, 0.38, sunElevation)
        twilight = 1 - smooth(0, 0.44, abs(sunElevation))
        let morningFactor = smooth(-1, 1, sin(sunAngle))
        morning = morningFactor
        let cloudOpacity = clamp01(cloudCoverage * (0.35 + 0.65 * cloudDensity))
        let cloudTransmission = pow(max(0.05, 1 - 0.88 * cloudOpacity), 1.6)
        let directTransmission = max(
            0.04, cloudTransmission * (1 - 0.28 * haze) * (1 - 0.35 * rainIntensity))

        // Solar direct color and intensity
        let clearSunColor = lerp(
            lerp(V3(1.0, 0.56, 0.36), V3(1.0, 0.78, 0.56), morningFactor),
            V3(1.0, 0.97, 0.92),
            smooth(0.05, 0.42, sunElevation))
        sunColor = lerp(clearSunColor, V3(0.86, 0.90, 0.96), cloudOpacity * 0.45 + haze * 0.20)
        sunIntensity = sunVisibility * directTransmission

        // Lunar direct color and phase-modulated intensity
        let litFraction = 0.5 * (1 - cos(wrappedPhase * TAU))
        lunarIllumination = pow(clamp01(litFraction), 1.35)
        let clearMoonColor = lerp(V3(0.86, 0.84, 0.88), V3(0.74, 0.84, 1.0), smooth(0.05, 0.35, moonElevation))
        moonColor = lerp(clearMoonColor, V3(0.70, 0.76, 0.86), cloudOpacity * 0.4 + haze * 0.25)
        moonIntensity = moonVisibility * lunarIllumination * directTransmission

        // Smoothly blended dominant direction for legacy/diagnostic single-vector callers.
        let upperSun = norm(V3(sunDir.x, max(0.12, sunDir.y), sunDir.z))
        let upperMoon = norm(V3(moonDir.x, max(0.12, moonDir.y), moonDir.z))
        let blended = lerp(upperMoon, upperSun, daylight)
        let arch = 1 - abs(2 * daylight - 1)
        direction = norm(blended + V3(0, 0.65 * arch, 0), V3(0, 1, 0))

        // Visible sky colors: clear -> hazy -> overcast -> rainy, preserving day/twilight/night character.
        let moonSkyLift = (1 - daylight) * moonVisibility * lunarIllumination * (1 - 0.65 * cloudOpacity)
        let clearTop = lerp(
            lerp(rgb(10, 13, 30) + rgb(9, 14, 28) * moonSkyLift, rgb(34, 92, 168), daylight),
            rgb(44, 42, 82), twilight)
        let clearBottom = lerp(
            lerp(rgb(24, 22, 42) + rgb(18, 22, 34) * moonSkyLift, rgb(104, 158, 198), daylight),
            lerp(rgb(132, 62, 74), rgb(156, 94, 68), morningFactor), twilight)

        let hazyTop = lerp(
            lerp(rgb(20, 23, 38) + rgb(10, 12, 20) * moonSkyLift, rgb(108, 134, 158), daylight),
            rgb(88, 74, 94), twilight)
        let hazyBottom = lerp(
            lerp(rgb(36, 34, 48) + rgb(14, 16, 22) * moonSkyLift, rgb(164, 170, 166), daylight),
            lerp(rgb(142, 92, 90), rgb(166, 118, 92), morningFactor), twilight)

        let overcastTop = lerp(
            lerp(rgb(15, 18, 28), rgb(96, 110, 128), daylight),
            rgb(56, 54, 68), twilight)
        let overcastBottom = lerp(
            lerp(rgb(28, 30, 40), rgb(132, 140, 148), daylight),
            lerp(rgb(84, 64, 72), rgb(96, 76, 70), morningFactor), twilight)

        let stormDarken = 1 - 0.24 * rainIntensity * (0.4 + 0.6 * daylight)
        let withHazeTop = lerp(clearTop, hazyTop, haze * 0.78)
        let withHazeBottom = lerp(clearBottom, hazyBottom, haze * 0.85)
        skyTop = lerp(withHazeTop, overcastTop, cloudOpacity * 0.92) * stormDarken
        skyBottom = lerp(withHazeBottom, overcastBottom, cloudOpacity * 0.92) * stormDarken

        backingOpacity = 0.84 * max(daylight, twilight) * (1 - 0.12 * rainIntensity)

        // Analytical distance haze: crystal-clear when haze <= 0.08, strengthening with humidity and rainfall.
        let effectiveHaze = clamp01(haze * 0.78 + rainIntensity * 0.45)
        let hazeCurve = smooth(0.08, 0.95, effectiveHaze)
        hazeDensity = hazeCurve * lerp(0.018, 0.024, rainIntensity)
        hazeMaxOpacity = hazeCurve * lerp(0.58, 0.68, rainIntensity)
        hazeEmissionKeep = 0.76
        let clearHazeTint = lerp(skyBottom, skyTop, 0.22)
        hazeColor = lerp(clearHazeTint, skyBottom, 0.45)

        // Local moving cloud shadows are strongest under broken clouds and softer under uniform overcast.
        cloudShadowStrength =
            smooth(0.12, 0.35, cloudCoverage)
            * lerp(0.88, 0.35, smooth(0.72, 0.96, cloudCoverage))
            * (0.45 + 0.55 * cloudDensity)

        // Diffuse environmental illumination: overcast increases relative diffuse share while moderating total day light.
        let nightBaseAmbient: Float = 0.16 + 0.12 * moonSkyLift
        let clearDayAmbient: Float = 0.42
        let overcastDayAmbient: Float = 0.50 * (1 - 0.24 * rainIntensity) * (1 - 0.16 * cloudDensity * cloudCoverage)
        let dayAmbient = lerp(clearDayAmbient, overcastDayAmbient, cloudOpacity) + 0.04 * haze * (1 - cloudOpacity)
        let baseAmbient = lerp(nightBaseAmbient, dayAmbient, daylight)
        ambient = baseAmbient

        let clearDiffuseTint = lerp(
            lerp(V3(0.76, 0.82, 0.96), V3(0.95, 0.97, 1.0), daylight),
            lerp(V3(1.0, 0.72, 0.64), V3(1.0, 0.86, 0.74), morningFactor), twilight)
        let hazyDiffuseTint = lerp(V3(0.84, 0.86, 0.92), V3(0.98, 0.95, 0.90), daylight)
        let overcastDiffuseTint = lerp(V3(0.74, 0.78, 0.86), V3(0.84, 0.88, 0.93), daylight)
        let diffuseTint = lerp(
            lerp(clearDiffuseTint, hazyDiffuseTint, haze * 0.55),
            overcastDiffuseTint, cloudOpacity * 0.85)
        tint = diffuseTint
        ambientColor = diffuseTint * baseAmbient

        // Raster directional strengths (coherently scaled with weather and celestial visibility).
        sunRasterStrength = 0.60 * sunIntensity
        moonRasterStrength = 0.34 * moonIntensity * (1 - 0.75 * daylight)

        // Stage 4: weather-responsive artificial lighting with smooth atmospheric gloom hysteresis.
        // Clear conditions preserve civil-time curves (including clear-midnight vehicleLamps = 1.0);
        // heavy overcast and rain brighten headlights, street lamps, neon, and windows even in daylight.
        neon = lerp(1 + 0.12 * ambientGloom, lerp(0.54, 0.94, ambientGloom), daylight)
        windows = lerp(0.87 + 0.08 * ambientGloom, lerp(0.43, 0.84, ambientGloom), daylight)
        streetLamps = lerp(1 + 0.10 * ambientGloom, lerp(0.32, 0.92, ambientGloom), daylight)
        vehicleLamps = lerp(1, lerp(0.48, 0.96, ambientGloom), daylight)
        let wrapped = (seconds.truncatingRemainder(dividingBy: 86400) + 86400).truncatingRemainder(dividingBy: 86400)
        // Dusk-to-dawn operation follows 06:00/18:00 horizon crossings, plus heavy daytime storm gloom.
        roadLampsOn = wrapped < 6 * 3600 || wrapped >= 18 * 3600 || ambientGloom >= 0.55
        let hour = Float(wrapped / 3600)
        let dist = min(abs(hour - 3.75), 24 - abs(hour - 3.75))
        let sleepDip = exp(-(dist * dist) / (2.2 * 2.2))
        let rawOccupancy = clamp01(1 - 0.78 * sleepDip - 0.45 * daylight * (1 - 0.55 * ambientGloom))
        windowOccupancy = ambientGloom > 0 ? (rawOccupancy * 50).rounded() / 50 : rawOccupancy
    }

    /// Builds the shared procedural sky dome, virtual horizontal cloud layer, and Sun/Moon disks.
    func skyField(
        exposure: Float = 1, diskRadianceScale: Float = 1, cloudShadowStrength: Float = 0, nightFill: V3 = .zero
    ) -> SkyField {
        let cloudOpacity = self.cloudOpacity
        let moonLift = (1 - daylight) * moonVisibility * lunarIllumination * (1 - 0.55 * cloudOpacity)

        // Horizon glow combines warm twilight scattering and humid daytime horizon mist.
        let twilightGlowColor = lerp(rgb(196, 84, 64), rgb(214, 128, 72), morning)
        let twilightGlow = twilight * (1 - 0.62 * cloudOpacity) * (1 - 0.55 * rainIntensity) * 0.44
        let hazeGlowColor = rgb(192, 198, 192)
        let hazeGlow = haze * daylight * (1 - 0.45 * cloudOpacity) * 0.24
        let glowStrength = twilightGlow + hazeGlow
        let glowColor =
            glowStrength > 0.001
            ? (twilightGlowColor * twilightGlow + hazeGlowColor * hazeGlow) / glowStrength : .zero

        // Cloud appearance: bright sunlit cumulus -> darker storm undersides, warm twilight rims, moonlit night banks.
        let stormWeight = clamp01(rainIntensity * 0.85 + max(0, cloudOpacity - 0.65) * 0.85)
        let dayLit = lerp(rgb(238, 242, 246), rgb(118, 128, 142), stormWeight)
        let dayShadow = lerp(rgb(142, 160, 184), rgb(58, 66, 82), stormWeight)
        let nightLit = rgb(24, 28, 44) + rgb(36, 44, 68) * moonLift
        let nightShadow = rgb(11, 14, 24) + rgb(14, 18, 30) * moonLift
        let twilightLit = lerp(
            lerp(rgb(218, 112, 98), rgb(232, 152, 96), morning),
            rgb(88, 78, 92), stormWeight)
        let twilightShadow = lerp(rgb(64, 58, 86), rgb(38, 38, 52), stormWeight)

        let cloudLit = lerp(lerp(nightLit, dayLit, daylight), twilightLit, twilight)
        let cloudShadow = lerp(lerp(nightShadow, dayShadow, daylight), twilightShadow, twilight)
        let silverLining =
            lerp(0.06, 0.40, max(daylight, twilight)) * (1 - 0.65 * rainIntensity) * (1 - 0.45 * cloudOpacity)

        // Disk 0: Sun (~2.4 deg angular radius for clear ASCII-resolution visibility).
        let sunDiskVis = smooth(-0.02, 0.08, sunElevation)
        let sunDiskScale = sunDiskVis * (1 - 0.45 * rainIntensity) * exposure * diskRadianceScale
        let sunDiskColor = sunDiskVis > 0.001 ? sunColor * (1.55 * sunDiskScale) : .zero
        let sunHalo = sunDiskVis > 0.001 ? lerp(0.28, 0.52, haze) * sunDiskVis : 0

        // Disk 1: Phased Moon (~2.7 deg angular radius so crescent/quarter/full phases read cleanly).
        let moonDiskVis = smooth(-0.02, 0.08, moonElevation)
        let moonDayFade = lerp(1.0, 0.24, daylight)
        let moonDiskScale = moonDiskVis * moonDayFade * (1 - 0.55 * rainIntensity) * exposure * diskRadianceScale
        let moonDiskColor = moonDiskVis > 0.001 ? moonColor * (1.28 * moonDiskScale) : .zero
        let moonPhaseParam: Float = moonDiskVis > 0.001 ? lunarPhase : -1

        let driftScale = 2.6
        return SkyField(
            skyLow: SIMD4(skyBottom * exposure + nightFill * 0.65, 1),
            skyHigh: SIMD4(skyTop * exposure + nightFill, 0.42),
            horizonTint: SIMD4(glowColor * exposure, glowStrength),
            cloudLayout: SIMD4(
                105, 1 / 96, Float(cloudDisplacement.x * driftScale), Float(cloudDisplacement.y * driftScale)),
            cloudShape: SIMD4(cloudCoverage, cloudDensity, 0.13, cloudShadowStrength),
            cloudLitColor: SIMD4(cloudLit * exposure, silverLining),
            cloudShadowColor: SIMD4(cloudShadow * exposure, 0),
            disk0DirAndCos: SIMD4(sunDirection, cos(2.4 * Float.pi / 180)),
            disk0ColorAndGlow: SIMD4(sunDiskColor, sunHalo),
            disk1DirAndCos: SIMD4(moonDirection, cos(2.7 * Float.pi / 180)),
            disk1ColorAndPhase: SIMD4(moonDiskColor, moonPhaseParam))
    }

    /// Builds linear-radiance path-tracing atmosphere, inverting daytime tone compression so hazed
    /// distant geometry matches the display horizon color smoothly.
    func traceAtmosphere(toneCompression: Float) -> TraceAtmosphere {
        guard hazeDensity > 0, hazeMaxOpacity > 0 else { return .none }
        let peak = min(0.72, hazeColor.max())
        let scale =
            toneCompression > 0.001
            ? (1 + toneCompression) / max(0.28, 1 - toneCompression * peak)
            : 1
        return TraceAtmosphere(
            hazeColor: hazeColor * scale,
            hazeDensity: hazeDensity,
            hazeMaxOpacity: hazeMaxOpacity,
            hazeEmissionKeep: hazeEmissionKeep)
    }

    /// Evaluates the shaded raster color tint and scalar intensity for a surface normal.
    func rasterLight(normal: V3, twoSided: Bool) -> (tint: V3, intensity: Float) {
        let sunCos = simd_dot(normal, sunDirection)
        let sunDiff = twoSided ? abs(sunCos) : max(0, sunCos)
        let moonCos = simd_dot(normal, moonDirection)
        let moonDiff = twoSided ? abs(moonCos) : max(0, moonCos)
        let total =
            ambientColor + sunColor * (sunRasterStrength * sunDiff) + moonColor * (moonRasterStrength * moonDiff)
        let luma = max(0.001, simd_dot(total, V3(0.2126, 0.7152, 0.0722)))
        return (total / luma, luma)
    }

    /// Returns true if raster vertex shading changed enough to warrant rebuilding cached CPU static triangles.
    func needsCPURelight(comparedTo other: OceanDriveEnvironment) -> Bool {
        let eps: Float = 0.0005
        let sunMoved =
            (sunRasterStrength > 0 || other.sunRasterStrength > 0)
            && (simd_distance(sunDirection, other.sunDirection) > eps || simd_distance(sunColor, other.sunColor) > eps)
        let moonMoved =
            (moonRasterStrength > 0 || other.moonRasterStrength > 0)
            && (simd_distance(moonDirection, other.moonDirection) > eps
                || simd_distance(moonColor, other.moonColor) > eps)
        return sunMoved || moonMoved
            || abs(sunRasterStrength - other.sunRasterStrength) > eps
            || abs(moonRasterStrength - other.moonRasterStrength) > eps
            || simd_distance(ambientColor, other.ambientColor) > eps
            || abs(neon - other.neon) > eps
            || abs(windows - other.windows) > eps
            || abs(streetLamps - other.streetLamps) > eps
            || abs(vehicleLamps - other.vehicleLamps) > eps
            || roadLampsOn != other.roadLampsOn
    }

    var diagnosticSummary: String {
        return String(
            format:
                "clouds=%.2f density=%.2f haze=%.2f rain=%.2f wet=%.2f gloom=%.2f sun=%.2f(elev=%.2f) moon=%.2f(phase=%.2f elev=%.2f) amb=%.2f",
            cloudCoverage, cloudDensity, haze, rainIntensity, wetness, ambientGloom, sunIntensity, sunElevation,
            moonIntensity, lunarPhase, moonElevation, ambient)
    }
}

/// Shared CPU/Metal raster resolve atmosphere parameters (64 bytes, matches `OceanDriveRasterAtmosphere` in `OceanDrive.metal`).
struct OceanDriveRasterAtmosphere {
    let sunDirAndWeight: SIMD4<Float>
    let moonDirAndWeight: SIMD4<Float>
    let hazeColorAndDensity: SIMD4<Float>
    let hazeMaxAndEmissionKeep: SIMD4<Float>

    init(_ env: OceanDriveEnvironment) {
        let sunShare = env.sunRasterStrength * 0.72
        let moonShare = env.moonRasterStrength * 0.72
        let denom = max(0.001, env.ambient + sunShare + moonShare)
        sunDirAndWeight = SIMD4(env.sunDirection, sunShare / denom)
        moonDirAndWeight = SIMD4(env.moonDirection, moonShare / denom)
        hazeColorAndDensity = SIMD4(env.hazeColor, env.hazeDensity)
        hazeMaxAndEmissionKeep = SIMD4(env.hazeMaxOpacity, env.hazeEmissionKeep, 0, 0)
    }
}
