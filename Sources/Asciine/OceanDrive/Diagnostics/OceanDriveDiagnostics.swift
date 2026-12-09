import Foundation

struct OceanDriveDiagnosticOverrides {
    private static let weatherFields: [(String, WritableKeyPath<WeatherOverride, Float?>)] = [
        ("cloudCoverage", \.cloudCoverage), ("cloudDensity", \.cloudDensity), ("haze", \.haze),
        ("rainIntensity", \.rainIntensity), ("wetness", \.wetness),
    ]

    private var rain: RainMode?
    private var weatherOverride: WeatherOverride?
    private var weatherSpeed: Float?
    private(set) var lunarPhase: Double?
    private(set) var moonHourAngle: Float?
    private(set) var solarPath: OceanDriveSolarPath?

    init?(_ payload: NSDictionary?) {
        guard let dict = payload as? [String: Any], !dict.isEmpty else { return nil }
        if let rawRain = dict["rainMode"] as? String { rain = RainMode(rawValue: rawRain) }
        weatherSpeed = OceanDriveWeatherSpeed.validated((dict["weatherSpeed"] as? NSNumber)?.floatValue)
        var weatherOverride: WeatherOverride?
        if let rawPreset = dict["weatherPreset"] as? String, let preset = WeatherPreset(rawValue: rawPreset) {
            weatherOverride = WeatherOverride(preset: preset)
        }
        func number(_ key: String) -> Float? {
            guard let v = (dict[key] as? NSNumber)?.floatValue, v.isFinite else { return nil }
            return v
        }
        for (key, field) in Self.weatherFields {
            guard let value = number(key) else { continue }
            var override = weatherOverride ?? WeatherOverride()
            override[keyPath: field] = clamp01(value)
            weatherOverride = override
        }
        self.weatherOverride = weatherOverride
        lunarPhase = number("moonPhase").map { Double(clamp01($0)) }
        moonHourAngle = number("moonAngleDegrees").map(OceanDriveCelestial.hourAngle(degrees:))
        let sunAzimuth = number("sunAzimuthDegrees")
        let sunPeakElevation = number("sunPeakElevationDegrees")
        if sunAzimuth != nil || sunPeakElevation != nil {
            solarPath = OceanDriveSolarPath(
                azimuthDegrees: clampf(sunAzimuth ?? OceanDriveSolarPath.defaultAzimuthDegrees, 0, 90),
                peakElevationDegrees: clampf(
                    sunPeakElevation ?? OceanDriveSolarPath.defaultPeakElevationDegrees, 15, 85))
        }
    }

    func options(overriding base: SceneOptions) -> SceneOptions {
        SceneOptions(
            rain: rain ?? base.rain, clock: base.clock,
            environment: ProcessInfo.processInfo.environment,
            weatherOverride: weatherOverride, weatherSpeed: weatherSpeed ?? base.weatherSpeed)
    }

    static var defaults: NSDictionary {
        [
            "presets": WeatherPreset.allCases.map { preset -> [String: Any] in
                let values = WeatherOverride(preset: preset)
                var fields: [String: NSNumber] = [:]
                for (key, field) in weatherFields {
                    fields[key] = values[keyPath: field].map(NSNumber.init(value:))
                }
                return ["id": preset.rawValue, "values": fields]
            },
            "sunAzimuthDegrees": NSNumber(value: OceanDriveSolarPath.defaultAzimuthDegrees),
            "sunPeakElevationDegrees": NSNumber(value: OceanDriveSolarPath.defaultPeakElevationDegrees),
        ]
    }
}

extension OceanDriveScene: DevelopmentClockScene {
    func selectDiagnosticClock(_ clock: SceneClock, unfreezing: Bool, speed _: Float) {
        if unfreezing { civilTimeFrozen = false }
        self.clock = clock
    }

    func configureClock(frozen: Bool, speed: Float) {
        civilTimeFrozen = frozen
        clockSpeed = speed
    }

    func applyDevelopmentDiagnostics(_ overrides: OceanDriveDiagnosticOverrides?) {
        solarPathOverride = overrides?.solarPath
        configureMoon(phase: overrides?.lunarPhase, angle: overrides?.moonHourAngle)
    }

    var diagnosticSummary: String { environment.diagnosticSummary }
}
