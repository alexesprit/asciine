import AppKit
import ScreenSaver

final class DevelopmentLightingSection: NSObject, DevelopmentDiagnosticSection {
    private enum Source: String, CaseIterable {
        case primary, secondary, environment
    }

    private static let applySelector = NSSelectorFromString("applyDevelopmentLighting:")
    private static let diagnosticsSelector = NSSelectorFromString("developmentLightingDiagnostics")
    private let sourcePicker = NSPopUpButton()
    private let enabled = NSButton(checkboxWithTitle: "Enabled", target: nil, action: nil)
    private let color = NSColorWell()
    private let skyLow = NSColorWell()
    private let skyHigh = NSColorWell()
    private let azimuth = NSSlider(value: 0, minValue: 0, maxValue: 360, target: nil, action: nil)
    private let elevation = NSSlider(value: 0, minValue: -90, maxValue: 90, target: nil, action: nil)
    private let intensity = NSSlider(value: 1, minValue: 0, maxValue: 16, target: nil, action: nil)
    private let azimuthValue = NSTextField(labelWithString: "")
    private let elevationValue = NSTextField(labelWithString: "")
    private let intensityValue = NSTextField(labelWithString: "")
    private let reset = NSButton(title: "Reset Lighting", target: nil, action: nil)
    private let status = NSTextField(wrappingLabelWithString: "")
    private lazy var directionalRows = [
        sliderRow("Azimuth", azimuth, azimuthValue),
        sliderRow("Elevation", elevation, elevationValue),
        labeledRow("Color", color),
    ]
    private lazy var environmentRows = [labeledRow("Sky Low", skyLow), labeledRow("Sky High", skyHigh)]
    private weak var saverView: ScreenSaverView?
    let containerView = NSStackView()

    init(saverView: ScreenSaverView) {
        self.saverView = saverView
        super.init()
        configureDiagnosticStack(containerView)
        sourcePicker.addItems(withTitles: ["Primary Directional", "Secondary Directional", "Environment"])
        sourcePicker.target = self
        sourcePicker.action = #selector(selectSource)
        sourcePicker.setAccessibilityLabel("Lighting source")
        enabled.setAccessibilityLabel("Lighting enabled")
        reset.target = self
        reset.action = #selector(resetLighting)
        for control in [sourcePicker, reset, enabled, color, skyLow, skyHigh, azimuth, elevation, intensity]
            as [NSControl]
        {
            control.controlSize = .small
        }
        for (control, label) in [
            (color, "Directional color"), (skyLow, "Sky low color"), (skyHigh, "Sky high color"),
            (azimuth, "Azimuth"), (elevation, "Elevation"), (intensity, "Intensity"),
        ] as [(NSControl, String)] {
            control.setAccessibilityLabel(label)
        }
        let inputs = [enabled, azimuth, elevation, intensity, color, skyLow, skyHigh] as [NSControl]
        for input in inputs {
            input.target = self
            input.action = #selector(updateLighting(_:))
        }
        for slider in [azimuth, elevation, intensity] { slider.isContinuous = true }
        if #available(macOS 14.0, *) {
            for well in [color, skyLow, skyHigh] { well.supportsAlpha = false }
        }
        status.font = .systemFont(ofSize: 10)
        status.textColor = .secondaryLabelColor
        status.widthAnchor.constraint(equalToConstant: 260).isActive = true
        for view in [sectionHeading("LIGHTING"), status, labeledRow("Source", sourcePicker), enabled] as [NSView] {
            containerView.addArrangedSubview(view)
        }
        for row in directionalRows + environmentRows { containerView.addArrangedSubview(row) }
        containerView.addArrangedSubview(sliderRow("Intensity", intensity, intensityValue))
        containerView.addArrangedSubview(reset)
        refresh()
    }

    private var source: Source { Source.allCases[max(0, sourcePicker.indexOfSelectedItem)] }

    func refresh() {
        let diagnostics: [String: Any]? = diagnosticValue(from: saverView, selector: Self.diagnosticsSelector)
        let sources = diagnostics?["sources"] as? [String: [String: Any]]
        containerView.isHidden = sources == nil
        guard let fields = sources?[source.rawValue] else {
            for well in [color, skyLow, skyHigh] where well.isActive { well.deactivate() }
            return
        }
        status.stringValue = diagnostics?["summary"] as? String ?? ""
        let active = diagnostics?["active"] as? Bool == true
        for control in [enabled, azimuth, elevation, intensity, color, skyLow, skyHigh] as [NSControl] {
            control.isEnabled = active
        }
        enabled.state = fields["enabled"] as? Bool == true ? .on : .off
        for row in directionalRows { row.isHidden = source == .environment }
        for row in environmentRows { row.isHidden = source != .environment }
        if source == .environment {
            displayColor(fields["skyLow"], in: skyLow)
            displayColor(fields["skyHigh"], in: skyHigh)
        } else {
            displayColor(fields["color"], in: color)
            displayValue(fields["azimuth"], slider: azimuth, readout: azimuthValue, format: "%.1f°")
            displayValue(fields["elevation"], slider: elevation, readout: elevationValue, format: "%.1f°")
        }
        displayValue(fields["intensity"], slider: intensity, readout: intensityValue, format: "%.2f×")
    }

    private func displayValue(_ field: Any?, slider: NSSlider, readout: NSTextField, format: String) {
        guard let value = (field as? NSNumber)?.doubleValue else { return }
        if slider.doubleValue != value { slider.doubleValue = value }
        readout.stringValue = String(format: format, value)
    }

    private func displayColor(_ field: Any?, in well: NSColorWell) {
        guard let rgb = field as? [NSNumber], rgb.count == 3 else { return }
        let next = NSColor(srgbRed: rgb[0].doubleValue, green: rgb[1].doubleValue, blue: rgb[2].doubleValue, alpha: 1)
        // Do not overwrite an open color panel on an unrelated diagnostics refresh.
        if let current = well.color.usingColorSpace(.sRGB),
            current.redComponent == next.redComponent,
            current.greenComponent == next.greenComponent,
            current.blueComponent == next.blueComponent
        {
            return
        }
        well.color = next
    }

    @objc private func selectSource() {
        for well in [color, skyLow, skyHigh] { well.deactivate() }
        refresh()
    }

    @objc private func resetLighting() { submit(["action": "reset"]) }

    @objc private func updateLighting(_ sender: NSControl) {
        let field: [String: Any]
        switch sender {
        case enabled: field = ["enabled": enabled.state == .on]
        case azimuth: field = ["azimuth": (azimuth.doubleValue * 2).rounded() / 2]
        case elevation: field = ["elevation": (elevation.doubleValue * 2).rounded() / 2]
        case intensity: field = ["intensity": (intensity.doubleValue * 20).rounded() / 20]
        case color, skyLow, skyHigh:
            guard let rgb = (sender as? NSColorWell)?.color.usingColorSpace(.sRGB) else { return }
            let key = sender === color ? "color" : sender === skyLow ? "skyLow" : "skyHigh"
            field = [key: [rgb.redComponent, rgb.greenComponent, rgb.blueComponent].map { min(1, max(0, $0)) }]
        default: return
        }
        submit([source.rawValue: field])
    }

    private func submit(_ fields: [String: Any]) {
        applyDiagnosticPayload(fields as NSDictionary, to: saverView, selector: Self.applySelector)
        refresh()
    }
}
