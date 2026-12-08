import AppKit
import ScreenSaver

#if SWIFT_PACKAGE
import AsciineEngine
#endif

package struct HostDiagnosticLaunch {
    package var timeOfDay: SceneClock?
    package var rainMode: String?
    package var weatherPreset: String?
    package var weatherSpeed: Float?
    package var moonPhase: Float?
    package var moonAngleDegrees: Float?

    package init(
        timeOfDay: SceneClock? = nil,
        rainMode: String? = nil,
        weatherPreset: String? = nil,
        weatherSpeed: Float? = nil,
        moonPhase: Float? = nil,
        moonAngleDegrees: Float? = nil
    ) {
        self.timeOfDay = timeOfDay
        self.rainMode = rainMode
        self.weatherPreset = weatherPreset
        self.weatherSpeed = weatherSpeed
        self.moonPhase = moonPhase
        self.moonAngleDegrees = moonAngleDegrees
    }

    package func apply(to saverView: ScreenSaverView) {
        if let timeOfDay {
            applyDiagnosticPayload(
                ["timeOfDay": timeOfDay.argument] as NSDictionary, to: saverView,
                selector: CivilTimeDiagnosticsSection.applySelector)
        }
        if let payload = oceanPayload() {
            applyDiagnosticPayload(payload, to: saverView, selector: OceanDiagnosticsSection.applySelector)
        }
    }

    private func oceanPayload() -> NSDictionary? {
        var dict: [String: Any] = [:]
        if let rainMode { dict["rainMode"] = rainMode }
        if let weatherPreset { dict["weatherPreset"] = weatherPreset }
        if let weatherSpeed = validatedWeatherSpeed { dict["weatherSpeed"] = NSNumber(value: weatherSpeed) }
        if let moonPhase { dict["moonPhase"] = NSNumber(value: moonPhase) }
        if let moonAngleDegrees { dict["moonAngleDegrees"] = NSNumber(value: moonAngleDegrees) }
        return dict.isEmpty ? nil : dict as NSDictionary
    }

    var validatedWeatherSpeed: Float? {
        guard let weatherSpeed, weatherSpeed.isFinite, weatherSpeed > 0, weatherSpeed <= 100 else { return nil }
        return weatherSpeed
    }
}
