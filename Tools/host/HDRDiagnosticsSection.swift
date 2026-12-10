import AppKit
import ScreenSaver

/// Sidebar section for the HDR/EDR experiment: enable/disable, intensity gain,
/// and a live summary of the requested/effective mode and display EDR headroom.
final class HDRDiagnosticsSection: NSObject, DevelopmentDiagnosticSection {
    private static let applySelector = NSSelectorFromString("applyHDRDiagnostics:")
    private static let diagnosticsSelector = NSSelectorFromString("hdrDiagnostics")
    private weak var saverView: ScreenSaverView?
    private let enable = NSButton(checkboxWithTitle: "HDR / EDR output", target: nil, action: nil)
    private let gain = NSSlider(value: 1, minValue: 0, maxValue: 4, target: nil, action: nil)
    private let gainReadout = NSTextField(labelWithString: "1.00×")
    private let summary = NSTextField(wrappingLabelWithString: "")
    let containerView = NSStackView()

    init(saverView: ScreenSaverView) {
        self.saverView = saverView
        super.init()
        let heading = sectionHeading("HDR / EDR")

        enable.controlSize = .small
        enable.target = self
        enable.action = #selector(update)
        enable.setAccessibilityLabel("Enable extended dynamic range output")

        gain.controlSize = .small
        gain.isContinuous = true
        gain.widthAnchor.constraint(equalToConstant: 138).isActive = true
        gain.target = self
        gain.action = #selector(update)
        gainReadout.font = .monospacedDigitSystemFont(ofSize: 10.5, weight: .regular)
        let gainRow = makeSliderRow(left: gain, readout: gainReadout)

        configureDiagnosticStack(containerView)
        summary.font = .systemFont(ofSize: 10)
        summary.textColor = .secondaryLabelColor
        summary.widthAnchor.constraint(equalToConstant: 260).isActive = true
        for row in [heading, enable, gainRow, summary] as [NSView] {
            containerView.addArrangedSubview(row)
        }
        containerView.isHidden = !saverView.responds(to: Self.applySelector)
        refresh()
    }

    private func makeSliderRow(left slider: NSSlider, readout: NSTextField) -> NSStackView {
        let label = NSTextField(labelWithString: "Intensity")
        label.font = .systemFont(ofSize: 11)
        label.alignment = .right
        label.translatesAutoresizingMaskIntoConstraints = false
        label.widthAnchor.constraint(equalToConstant: 64).isActive = true
        readout.alignment = .right
        readout.translatesAutoresizingMaskIntoConstraints = false
        readout.widthAnchor.constraint(equalToConstant: 50).isActive = true
        let row = NSStackView(views: [label, slider, readout])
        row.orientation = .horizontal
        row.spacing = 6
        return row
    }

    private func diagnostics() -> [String: Any]? {
        diagnosticValue(from: saverView, selector: Self.diagnosticsSelector)
    }

    func refresh() {
        guard let values = diagnostics() else { return }
        if let enabled = values["enabled"] as? NSNumber { enable.state = enabled.boolValue ? .on : .off }
        if let gain = values["gain"] as? NSNumber { self.gain.doubleValue = gain.doubleValue }
        gainReadout.stringValue = String(format: "%.2f×", gain.doubleValue)
        summary.stringValue = values["summary"] as? String ?? ""
    }

    @objc private func update() {
        gainReadout.stringValue = String(format: "%.2f×", gain.doubleValue)
        let payload: [String: Any] = [
            "enabled": enable.state == .on,
            "gain": gain.doubleValue,
        ]
        guard saverView?.responds(to: Self.applySelector) == true else { return }
        applyDiagnosticPayload(payload as NSDictionary, to: saverView, selector: Self.applySelector)
        refresh()
    }
}
