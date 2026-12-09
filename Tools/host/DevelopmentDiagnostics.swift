import AppKit
import ScreenSaver

protocol DevelopmentDiagnosticSection: AnyObject {
    var containerView: NSStackView { get }
    func refresh()
    func simulationDidRestart()
}

extension DevelopmentDiagnosticSection {
    func simulationDidRestart() {}
}

func applyDiagnosticPayload(_ payload: NSDictionary?, to view: ScreenSaverView?, selector: Selector) {
    guard let view, view.responds(to: selector) else { return }
    _ = view.perform(selector, with: payload)
}

func diagnosticValue<Value>(from view: ScreenSaverView?, selector: Selector) -> Value? {
    guard let view, view.responds(to: selector) else { return nil }
    return view.perform(selector)?.takeUnretainedValue() as? Value
}

func diagnosticSummary(from view: ScreenSaverView?, selector: Selector) -> String? {
    diagnosticValue(from: view, selector: selector)
}

func configureDiagnosticSummary(_ label: NSTextField, width: CGFloat) {
    label.font = .monospacedSystemFont(ofSize: 10, weight: .regular)
    label.textColor = .secondaryLabelColor
    label.preferredMaxLayoutWidth = width
}

func displayDiagnosticSummary(_ text: String?, in label: NSTextField, section: NSStackView) {
    section.isHidden = text == nil
    label.stringValue = text ?? ""
}

func configureDiagnosticStack(_ stack: NSStackView) {
    stack.orientation = .vertical
    stack.alignment = .leading
    stack.spacing = 6
    stack.edgeInsets = NSEdgeInsets(top: 12, left: 16, bottom: 12, right: 16)
}

func sectionHeading(_ title: String) -> NSTextField {
    let label = NSTextField(labelWithString: title)
    label.font = .systemFont(ofSize: 10.5, weight: .semibold)
    label.textColor = .secondaryLabelColor
    return label
}

func labeledRow(_ title: String, _ control: NSView) -> NSStackView {
    let label = NSTextField(labelWithString: title)
    label.font = .systemFont(ofSize: 11)
    label.alignment = .right
    label.translatesAutoresizingMaskIntoConstraints = false
    label.widthAnchor.constraint(equalToConstant: 64).isActive = true
    let row = NSStackView(views: [label, control])
    row.orientation = .horizontal
    row.spacing = 8
    return row
}

func sliderRow(_ title: String, _ slider: NSSlider, _ readout: NSTextField) -> NSStackView {
    let label = NSTextField(labelWithString: title)
    label.font = .systemFont(ofSize: 11)
    label.alignment = .right
    label.translatesAutoresizingMaskIntoConstraints = false
    label.widthAnchor.constraint(equalToConstant: 64).isActive = true
    return makeSliderRow(left: label, slider: slider, readout: readout)
}

func checkboxSliderRow(_ check: NSButton, _ slider: NSSlider, _ readout: NSTextField) -> NSStackView {
    check.translatesAutoresizingMaskIntoConstraints = false
    check.widthAnchor.constraint(equalToConstant: 64).isActive = true
    return makeSliderRow(left: check, slider: slider, readout: readout)
}

private func makeSliderRow(left: NSView, slider: NSSlider, readout: NSTextField) -> NSStackView {
    slider.translatesAutoresizingMaskIntoConstraints = false
    slider.widthAnchor.constraint(equalToConstant: 138).isActive = true
    readout.font = .monospacedDigitSystemFont(ofSize: 10.5, weight: .regular)
    readout.alignment = .right
    readout.translatesAutoresizingMaskIntoConstraints = false
    readout.widthAnchor.constraint(equalToConstant: 50).isActive = true
    let row = NSStackView(views: [left, slider, readout])
    row.orientation = .horizontal
    row.spacing = 6
    return row
}
