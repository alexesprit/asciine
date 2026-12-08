import AppKit
import ScreenSaver

final class AquariumDiagnosticsSection: NSObject {
    private static let applySelector = NSSelectorFromString("applyAquariumDiagnostics:")
    private static let defaultsSelector = NSSelectorFromString("aquariumDiagnosticDefaults")
    private static let summarySelector = NSSelectorFromString("aquariumDiagnosticSummary")
    private static let techniqueSelector = NSSelectorFromString("renderedTechnique")
    let containerView = NSStackView()
    private weak var saverView: ScreenSaverView?
    private let summary = NSTextField(wrappingLabelWithString: "")
    private let traceControls = NSStackView()
    private let waterOptics = NSButton(checkboxWithTitle: "Water optics", target: nil, action: nil)
    private let sandRamp = NSButton(checkboxWithTitle: "Light-responsive sand", target: nil, action: nil)
    private var controls: [(key: String, slider: NSSlider, value: NSTextField)] = []

    init(saverView: ScreenSaverView, sidebarWidth: CGFloat) {
        self.saverView = saverView
        super.init()
        let heading = sectionHeading("AQUARIUM DIAGNOSTICS")
        let note = NSTextField(labelWithString: "Session-only multipliers")
        note.font = .systemFont(ofSize: 10.5)
        note.textColor = .tertiaryLabelColor

        traceControls.orientation = .vertical
        traceControls.alignment = .leading
        traceControls.spacing = 6
        traceControls.addArrangedSubview(sectionHeading("PATH TRACING"))
        traceControls.addArrangedSubview(slider("Direct light", key: "directional", maximum: 4))
        traceControls.addArrangedSubview(slider("Sky light", key: "sky"))
        traceControls.addArrangedSubview(slider("Exposure", key: "exposure", minimum: 0.1, continuous: false))
        waterOptics.controlSize = .small
        waterOptics.target = self
        waterOptics.action = #selector(controlChanged)
        waterOptics.toolTip = "Apply water absorption, scattering, refraction, and caustics"
        traceControls.addArrangedSubview(waterOptics)
        traceControls.addArrangedSubview(slider("Scattering", key: "scattering", continuous: false))
        traceControls.addArrangedSubview(slider("Waves", key: "waves", help: "Caustic wave amplitude"))
        traceControls.addArrangedSubview(
            slider("Key side", key: "keySide", help: "Key X offset; 1 is the authored direction"))
        traceControls.addArrangedSubview(slider("Arm body", key: "anemoneBody", help: "Tentacle body reflectance"))
        traceControls.addArrangedSubview(slider("Arm tips", key: "anemoneTip", help: "Tentacle tip reflectance"))
        traceControls.addArrangedSubview(slider("Sand", key: "sand", maximum: 4, help: "Diffuse reflectance"))
        traceControls.addArrangedSubview(
            slider("Fish G/B", key: "fishChroma", help: "Warm pigment green/blue reflectance"))
        traceControls.addArrangedSubview(
            slider("Sand warmth", key: "sandWarmth", help: "Warm sand pigment blend"))
        sandRamp.controlSize = .small
        sandRamp.target = self
        sandRamp.action = #selector(controlChanged)
        traceControls.addArrangedSubview(sandRamp)
        let reset = NSButton(title: "Reset Aquarium", target: self, action: #selector(resetOverrides))
        reset.bezelStyle = .rounded
        reset.controlSize = .small
        summary.font = .monospacedSystemFont(ofSize: 10, weight: .regular)
        summary.textColor = .secondaryLabelColor
        summary.preferredMaxLayoutWidth = sidebarWidth - 32
        summary.widthAnchor.constraint(equalToConstant: sidebarWidth - 32).isActive = true
        configureDiagnosticStack(containerView)
        for row in [
            heading, note, traceControls, sectionHeading("PRESENTATION"),
            slider("Backdrop", key: "background", help: "Water gradient brightness"),
            slider("Turquoise", key: "waterPalette", help: "Turquoise palette blend"),
            slider("Variation", key: "backgroundVariation", maximum: 1, help: "Path-traced backdrop variation"),
            slider("Glow", key: "glow"), reset, summary,
        ] as [NSView] {
            containerView.addArrangedSubview(row)
        }
        resetOverrides()
    }

    private func slider(
        _ title: String, key: String, minimum: Double = 0, maximum: Double = 2, continuous: Bool = true,
        help: String? = nil
    ) -> NSStackView {
        let slider = NSSlider(
            value: 1, minValue: minimum, maxValue: maximum, target: self, action: #selector(controlChanged))
        slider.controlSize = .small
        slider.isContinuous = continuous
        slider.setAccessibilityLabel(help ?? title)
        slider.toolTip = help
        let value = NSTextField(labelWithString: "1.00×")
        controls.append((key, slider, value))
        return sliderRow(title, slider, value)
    }

    func refresh() {
        let state = diagnosticSummary(from: saverView, selector: Self.summarySelector)
        containerView.isHidden = state == nil
        summary.stringValue = state ?? ""
        let tracing = diagnosticSummary(from: saverView, selector: Self.techniqueSelector) == "path-tracing"
        traceControls.isHidden = !tracing
        controls.first { $0.key == "backgroundVariation" }?.slider.isEnabled = tracing
        controls.first { $0.key == "waterPalette" }?.slider.isEnabled = tracing
    }

    @objc private func controlChanged() {
        let waterEnabled = waterOptics.state == .on
        var payload: [String: Any] = ["sandRamp": sandRamp.state == .on, "waterOptics": waterEnabled]
        for (key, slider, readout) in controls {
            let value = slider.doubleValue
            readout.stringValue = String(format: "%.2f×", value)
            payload[key] = value
            if key == "scattering" || key == "waves" { slider.isEnabled = waterEnabled }
        }
        applyDiagnosticPayload(payload as NSDictionary, to: saverView, selector: Self.applySelector)
        refresh()
    }

    @objc private func resetOverrides() {
        guard let saverView, saverView.responds(to: Self.defaultsSelector),
            let defaults = saverView.perform(Self.defaultsSelector)?.takeUnretainedValue() as? [String: Double]
        else { return }
        sandRamp.state = defaults["sandRamp"] == 1 ? .on : .off
        waterOptics.state = defaults["waterOptics"] == 1 ? .on : .off
        for (key, slider, _) in controls {
            slider.doubleValue = defaults[key] ?? 1
        }
        controlChanged()
    }
}
