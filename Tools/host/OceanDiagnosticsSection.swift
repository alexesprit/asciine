import AppKit
import ScreenSaver

/// Environment diagnostics embedded inside the standalone development sidebar.
/// Lives exclusively in the standalone development host and never modifies persisted user settings.
package final class OceanDiagnosticsSection: NSObject {
    private let presets: [(id: String, values: [String: Double])]
    private let solarDefaults: (azimuth: Double, elevation: Double)?
    private var customBasePreset: Int?
    private var unlistedLaunchPreset: String?
    private static let defaultsSelector = NSSelectorFromString("oceanDiagnosticDefaults")

    package static let applySelector = NSSelectorFromString("applyOceanDiagnostics:")
    private static let summarySelector = NSSelectorFromString("oceanDiagnosticSummary")

    private weak var saverView: ScreenSaverView?
    package let containerView: NSStackView

    // Sun
    private let sunAzimuthSlider = NSSlider(
        value: 0, minValue: 0, maxValue: 90, target: nil, action: nil)
    private let sunAzimuthValue = NSTextField(labelWithString: "")
    private let sunPeakElevationSlider = NSSlider(
        value: 15, minValue: 15, maxValue: 85, target: nil, action: nil)
    private let sunPeakElevationValue = NSTextField(labelWithString: "")

    // Weather
    private let rainPopup = NSPopUpButton()
    private let weatherPopup = NSPopUpButton()
    private let speedSlider = NSSlider(value: 1, minValue: 0.5, maxValue: 10, target: nil, action: nil)
    private let speedValue = NSTextField(labelWithString: "1.0×")
    private let cloudsSlider = NSSlider(value: 0, minValue: 0, maxValue: 1, target: nil, action: nil)
    private let cloudsValue = NSTextField(labelWithString: "0.00")
    private let densitySlider = NSSlider(value: 0, minValue: 0, maxValue: 1, target: nil, action: nil)
    private let densityValue = NSTextField(labelWithString: "0.00")
    private let hazeSlider = NSSlider(value: 0, minValue: 0, maxValue: 1, target: nil, action: nil)
    private let hazeValue = NSTextField(labelWithString: "0.00")
    private let rainSlider = NSSlider(value: 0, minValue: 0, maxValue: 1, target: nil, action: nil)
    private let rainValue = NSTextField(labelWithString: "0.00")
    private let wetnessSlider = NSSlider(value: 0, minValue: 0, maxValue: 1, target: nil, action: nil)
    private let wetnessValue = NSTextField(labelWithString: "0.00")

    // Moon
    private let moonPhaseCheck = NSButton(checkboxWithTitle: "Phase", target: nil, action: nil)
    private let moonPhaseSlider = NSSlider(value: 0.50, minValue: 0, maxValue: 1, target: nil, action: nil)
    private let moonPhaseValue = NSTextField(labelWithString: "Full")
    private let moonAngleCheck = NSButton(checkboxWithTitle: "Angle", target: nil, action: nil)
    private let moonAngleSlider = NSSlider(value: 100, minValue: 0, maxValue: 360, target: nil, action: nil)
    private let moonAngleValue = NSTextField(labelWithString: "100°")

    // Diagnostics
    private let summaryLabel = NSTextField(wrappingLabelWithString: "")

    package init(saverView: ScreenSaverView, initial: HostDiagnosticLaunch, sidebarWidth: CGFloat) {
        self.saverView = saverView
        let defaults =
            saverView.responds(to: Self.defaultsSelector)
            ? saverView.perform(Self.defaultsSelector)?.takeUnretainedValue() as? [String: Any] : nil
        presets = (defaults?["presets"] as? [[String: Any]] ?? []).compactMap { preset in
            guard let id = preset["id"] as? String, let values = preset["values"] as? [String: NSNumber] else {
                return nil
            }
            return (id, values.mapValues(\.doubleValue))
        }
        if let azimuth = defaults?["sunAzimuthDegrees"] as? NSNumber,
            let elevation = defaults?["sunPeakElevationDegrees"] as? NSNumber
        {
            solarDefaults = (azimuth.doubleValue, elevation.doubleValue)
        } else {
            solarDefaults = nil
        }
        containerView = NSStackView()
        super.init()
        resetSolarSliders()
        if let initialPreset = presets.firstIndex(where: { $0.id == "partly-cloudy" }) {
            loadSliders(from: initialPreset)
        }
        buildUI(sidebarWidth: sidebarWidth)
        applyLaunchDefaults(initial)
        refresh()
    }

    package func pushDiagnostics() {
        applyDiagnosticPayload(buildPayload(), to: saverView, selector: Self.applySelector)
        refresh()
    }

    private func buildUI(sidebarWidth: CGFloat) {
        let innerWidth = sidebarWidth - 32
        let heading = NSTextField(labelWithString: "OCEAN DRIVE DIAGNOSTICS")
        heading.font = .systemFont(ofSize: 11, weight: .semibold)
        heading.textColor = .secondaryLabelColor

        let note = NSTextField(wrappingLabelWithString: "Session-only overrides; never saved or restart scene.")
        note.font = .systemFont(ofSize: 10.5)
        note.textColor = .tertiaryLabelColor
        note.preferredMaxLayoutWidth = innerWidth

        // Weather
        rainPopup.controlSize = .small
        rainPopup.font = .systemFont(ofSize: 11.5)
        rainPopup.addItems(withTitles: ["Saved", "Off", "On", "Dynamic"])
        rainPopup.target = self
        rainPopup.action = #selector(controlChanged)

        weatherPopup.controlSize = .small
        weatherPopup.font = .systemFont(ofSize: 11.5)
        weatherPopup.addItems(
            withTitles: ["Dynamic"]
                + presets.map {
                    $0.id == "post-rain" ? "Post-Rain" : $0.id.replacingOccurrences(of: "-", with: " ").capitalized
                } + ["Custom"])
        weatherPopup.target = self
        weatherPopup.action = #selector(weatherPresetChanged)

        for slider in [
            sunAzimuthSlider, sunPeakElevationSlider,
            speedSlider, cloudsSlider, densitySlider, hazeSlider, rainSlider, wetnessSlider,
        ] {
            slider.controlSize = .small
            slider.isContinuous = true
            slider.target = self
        }
        sunAzimuthSlider.action = #selector(controlChanged)
        sunPeakElevationSlider.action = #selector(controlChanged)
        speedSlider.action = #selector(controlChanged)
        for slider in [cloudsSlider, densitySlider, hazeSlider, rainSlider, wetnessSlider] {
            slider.action = #selector(atmosphereSliderChanged)
        }

        // Moon
        moonPhaseCheck.controlSize = .small
        moonPhaseCheck.font = .systemFont(ofSize: 11)
        moonPhaseCheck.target = self
        moonPhaseCheck.action = #selector(controlChanged)
        moonPhaseSlider.controlSize = .small
        moonPhaseSlider.isContinuous = true
        moonPhaseSlider.target = self
        moonPhaseSlider.action = #selector(moonPhaseSliderChanged)

        moonAngleCheck.controlSize = .small
        moonAngleCheck.font = .systemFont(ofSize: 11)
        moonAngleCheck.target = self
        moonAngleCheck.action = #selector(controlChanged)
        moonAngleSlider.controlSize = .small
        moonAngleSlider.isContinuous = true
        moonAngleSlider.target = self
        moonAngleSlider.action = #selector(moonAngleSliderChanged)

        let inSkyButton = NSButton(title: "Moon in Sky", target: self, action: #selector(setMoonInSky))
        inSkyButton.bezelStyle = .rounded
        inSkyButton.controlSize = .small

        // Diagnostics
        let resetButton = NSButton(title: "Reset", target: self, action: #selector(resetAll))
        resetButton.bezelStyle = .rounded
        resetButton.controlSize = .small

        summaryLabel.font = .monospacedSystemFont(ofSize: 10, weight: .regular)
        summaryLabel.textColor = .secondaryLabelColor
        summaryLabel.preferredMaxLayoutWidth = innerWidth

        var dividers: [NSBox] = []
        func sectionDivider() -> NSBox {
            let box = NSBox()
            box.boxType = .separator
            dividers.append(box)
            return box
        }

        let controls: [NSView] = [
            heading,
            note,
            sectionHeading("SUN"),
            sliderRow("Azimuth", sunAzimuthSlider, sunAzimuthValue),
            sliderRow("Peak Elev", sunPeakElevationSlider, sunPeakElevationValue),
            sectionDivider(),
            sectionHeading("WEATHER"),
            labeledRow("Rain Mode", rainPopup),
            labeledRow("Weather", weatherPopup),
            sliderRow("Atmo Speed", speedSlider, speedValue),
            sliderRow("Clouds", cloudsSlider, cloudsValue),
            sliderRow("Density", densitySlider, densityValue),
            sliderRow("Haze", hazeSlider, hazeValue),
            sliderRow("Rain", rainSlider, rainValue),
            sliderRow("Wetness", wetnessSlider, wetnessValue),
            sectionDivider(),
            sectionHeading("MOON"),
            checkboxSliderRow(moonPhaseCheck, moonPhaseSlider, moonPhaseValue),
            checkboxSliderRow(moonAngleCheck, moonAngleSlider, moonAngleValue),
            inSkyButton,
            sectionDivider(),
            sectionHeading("DIAGNOSTICS"),
            resetButton,
            summaryLabel,
        ]
        for control in controls { containerView.addArrangedSubview(control) }
        configureDiagnosticStack(containerView)
        NSLayoutConstraint.activate(
            [summaryLabel.widthAnchor.constraint(equalToConstant: innerWidth)]
                + dividers.map { $0.widthAnchor.constraint(equalToConstant: innerWidth) })
        updateControlStates()
    }

    private func applyLaunchDefaults(_ initial: HostDiagnosticLaunch) {
        if let rain = initial.rainMode {
            let names = ["off", "on", "dynamic"]
            if let index = names.firstIndex(of: rain) { rainPopup.selectItem(at: index + 1) }
        }
        if let speed = initial.validatedWeatherSpeed {
            speedSlider.minValue = min(speedSlider.minValue, Double(speed))
            speedSlider.maxValue = max(speedSlider.maxValue, Double(speed))
            speedSlider.doubleValue = Double(speed)
        }
        if let presetID = initial.weatherPreset {
            if let index = presets.firstIndex(where: { $0.id == presetID }) {
                weatherPopup.selectItem(at: index + 1)
                loadSliders(from: index)
            } else if presets.isEmpty {
                unlistedLaunchPreset = presetID
            }
        }
        if let phase = initial.moonPhase {
            moonPhaseCheck.state = .on
            moonPhaseSlider.doubleValue = Double(phase)
        }
        if let angle = initial.moonAngleDegrees {
            moonAngleCheck.state = .on
            let wrapped = angle.truncatingRemainder(dividingBy: 360)
            moonAngleSlider.doubleValue = Double(wrapped < 0 ? wrapped + 360 : wrapped)
        }
        updateControlStates()
    }

    private var weatherSliders: [(key: String, slider: NSSlider)] {
        [
            ("cloudCoverage", cloudsSlider), ("cloudDensity", densitySlider), ("haze", hazeSlider),
            ("rainIntensity", rainSlider), ("wetness", wetnessSlider),
        ]
    }

    private func loadSliders(from index: Int) {
        for (key, slider) in weatherSliders {
            if let value = presets[index].values[key] { slider.doubleValue = value }
        }
        customBasePreset = index
    }

    private func resetSolarSliders() {
        sunAzimuthSlider.isEnabled = solarDefaults != nil
        sunPeakElevationSlider.isEnabled = solarDefaults != nil
        guard let solarDefaults else { return }
        sunAzimuthSlider.doubleValue = solarDefaults.azimuth
        sunPeakElevationSlider.doubleValue = solarDefaults.elevation
    }

    private func updateControlStates() {
        sunAzimuthValue.stringValue = String(format: "%.0f°", sunAzimuthSlider.doubleValue)
        sunPeakElevationValue.stringValue = String(format: "%.0f°", sunPeakElevationSlider.doubleValue)

        speedValue.stringValue = String(format: "%.1f×", speedSlider.doubleValue)
        let manualAtmo = weatherPopup.indexOfSelectedItem > 0
        for slider in [cloudsSlider, densitySlider, hazeSlider, rainSlider, wetnessSlider] {
            slider.isEnabled = manualAtmo
        }
        cloudsValue.stringValue = String(format: "%.2f", cloudsSlider.doubleValue)
        densityValue.stringValue = String(format: "%.2f", densitySlider.doubleValue)
        hazeValue.stringValue = String(format: "%.2f", hazeSlider.doubleValue)
        rainValue.stringValue = String(format: "%.2f", rainSlider.doubleValue)
        wetnessValue.stringValue = String(format: "%.2f", wetnessSlider.doubleValue)

        moonPhaseSlider.isEnabled = moonPhaseCheck.state == .on
        moonPhaseValue.stringValue = Self.phaseShortLabel(moonPhaseSlider.doubleValue)
        moonAngleSlider.isEnabled = moonAngleCheck.state == .on
        moonAngleValue.stringValue = String(format: "%.0f°", moonAngleSlider.doubleValue)
    }

    private static func phaseShortLabel(_ phase: Double) -> String {
        switch phase {
        case ..<0.06, 0.94...: return "New"
        case 0.06..<0.20: return "Cresc"
        case 0.20..<0.31: return "1st Qtr"
        case 0.31..<0.44: return "Gibb"
        case 0.44..<0.56: return "Full"
        case 0.56..<0.69: return "Gibb"
        case 0.69..<0.80: return "3rd Qtr"
        default: return "Cresc"
        }
    }

    @objc private func controlChanged() {
        updateControlStates()
        pushDiagnostics()
    }

    @objc private func weatherPresetChanged() {
        unlistedLaunchPreset = nil
        let index = weatherPopup.indexOfSelectedItem
        if index >= 1 && index <= presets.count {
            loadSliders(from: index - 1)
        } else if index == 0 {
            customBasePreset = nil
        }
        updateControlStates()
        pushDiagnostics()
    }

    @objc private func atmosphereSliderChanged() {
        weatherPopup.selectItem(at: presets.count + 1)
        updateControlStates()
        pushDiagnostics()
    }

    @objc private func moonPhaseSliderChanged() {
        moonPhaseCheck.state = .on
        updateControlStates()
        pushDiagnostics()
    }

    @objc private func moonAngleSliderChanged() {
        moonAngleCheck.state = .on
        updateControlStates()
        pushDiagnostics()
    }

    @objc private func setMoonInSky() {
        moonAngleCheck.state = .on
        moonAngleSlider.doubleValue = 100
        updateControlStates()
        pushDiagnostics()
    }

    @objc private func resetAll() {
        resetSolarSliders()
        if let initialPreset = presets.firstIndex(where: { $0.id == "partly-cloudy" }) {
            loadSliders(from: initialPreset)
        }
        customBasePreset = nil
        unlistedLaunchPreset = nil
        rainPopup.selectItem(at: 0)
        weatherPopup.selectItem(at: 0)
        speedSlider.doubleValue = 1
        moonPhaseCheck.state = .off
        moonAngleCheck.state = .off
        updateControlStates()
        pushDiagnostics()
    }

    private func buildPayload() -> NSDictionary? {
        var dict: [String: Any] = [:]
        if let solarDefaults, abs(sunAzimuthSlider.doubleValue - solarDefaults.azimuth) > 0.25 {
            dict["sunAzimuthDegrees"] = NSNumber(value: sunAzimuthSlider.doubleValue)
        }
        if let solarDefaults, abs(sunPeakElevationSlider.doubleValue - solarDefaults.elevation) > 0.25 {
            dict["sunPeakElevationDegrees"] = NSNumber(value: sunPeakElevationSlider.doubleValue)
        }
        let rainModes = ["off", "on", "dynamic"]
        let rainIdx = rainPopup.indexOfSelectedItem
        if rainIdx >= 1 && rainIdx <= rainModes.count {
            dict["rainMode"] = rainModes[rainIdx - 1]
        }
        if speedSlider.doubleValue != 1 {
            dict["weatherSpeed"] = NSNumber(value: speedSlider.doubleValue)
        }
        dict["weatherPreset"] = unlistedLaunchPreset
        let weatherIdx = weatherPopup.indexOfSelectedItem
        if weatherIdx >= 1 && weatherIdx <= presets.count {
            dict["weatherPreset"] = presets[weatherIdx - 1].id
        } else if weatherIdx == presets.count + 1 {
            let base = customBasePreset.map { presets[$0] }
            dict["weatherPreset"] = base?.id
            for (key, slider) in weatherSliders where slider.doubleValue != base?.values[key] {
                dict[key] = NSNumber(value: slider.doubleValue)
            }
        }
        if moonPhaseCheck.state == .on {
            dict["moonPhase"] = NSNumber(value: moonPhaseSlider.doubleValue)
        }
        if moonAngleCheck.state == .on {
            dict["moonAngleDegrees"] = NSNumber(value: moonAngleSlider.doubleValue)
        }
        return dict.isEmpty ? nil : dict as NSDictionary
    }

    func refresh() {
        let ocean = diagnosticSummary(from: saverView, selector: Self.summarySelector)
        containerView.isHidden = ocean == nil
        summaryLabel.stringValue = ocean ?? ""
    }
}
