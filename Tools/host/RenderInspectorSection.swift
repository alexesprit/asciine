import AppKit
import ScreenSaver

final class RenderInspectorSection: NSObject, DevelopmentDiagnosticSection {
    private static let applySelector = NSSelectorFromString("applyRenderInspection:")
    private static let stateSelector = NSSelectorFromString("renderInspectionDiagnostics")
    private weak var saverView: ScreenSaverView?
    private let picker = NSPopUpButton()
    private let exposure = NSSlider(value: 0, minValue: -8, maxValue: 8, target: nil, action: nil)
    private let depth = NSSlider(value: 2, minValue: 0, maxValue: 3, target: nil, action: nil)
    private let evReadout = NSTextField(labelWithString: "")
    private let depthReadout = NSTextField(labelWithString: "")
    private let summary = NSTextField(wrappingLabelWithString: "")
    private let explanation = NSTextField(wrappingLabelWithString: "")
    private lazy var exposureRow = sliderRow("Exposure", exposure, evReadout)
    private lazy var depthRow = sliderRow("Far depth", depth, depthReadout)
    let containerView = NSStackView()

    init(saverView: ScreenSaverView) {
        self.saverView = saverView
        super.init()
        configureDiagnosticStack(containerView)
        picker.widthAnchor.constraint(equalToConstant: 260).isActive = true
        picker.autoenablesItems = false
        (picker.cell as? NSPopUpButtonCell)?.altersStateOfSelectedItem = false
        picker.controlSize = .small
        picker.target = self
        picker.action = #selector(update)
        picker.setAccessibilityLabel("Render inspection view")
        exposure.setAccessibilityLabel("Diagnostic exposure in EV")
        depth.setAccessibilityLabel("Far depth display limit in scene units")
        for slider in [exposure, depth] {
            slider.controlSize = .small
            slider.isContinuous = true
            slider.target = self
            slider.action = #selector(update)
        }
        for label in [summary, explanation] {
            label.font = .systemFont(ofSize: 10)
            label.textColor = .secondaryLabelColor
            label.widthAnchor.constraint(equalToConstant: 260).isActive = true
        }
        for row in [sectionHeading("Inspector"), picker, exposureRow, depthRow, summary, explanation] as [NSView] {
            containerView.addArrangedSubview(row)
        }
        refresh()
    }

    func refresh() {
        let state: [String: Any]? = diagnosticValue(from: saverView, selector: Self.stateSelector)
        containerView.isHidden = state == nil
        guard let state, let views = state["views"] as? [[String: String]],
            let requested = state["requested"] as? String
        else { return }
        if picker.numberOfItems == 0 {
            for view in views {
                picker.addItem(withTitle: view["title"] ?? "")
                picker.lastItem?.representedObject = view["id"]
            }
        }
        for (item, view) in zip(picker.itemArray, views) {
            let title = (view["title"] ?? "") + (view["reason"] == nil ? "" : " (unavailable)")
            if item.title != title { item.title = title }
            item.toolTip = view["reason"]
            let isRequested = item.representedObject as? String == requested
            if isRequested && picker.selectedItem !== item { picker.select(item) }
            let mark: NSControl.StateValue = isRequested ? .on : .off
            if item.state != mark { item.state = mark }
        }
        exposureRow.isHidden = state["showsExposure"] as? Bool != true
        depthRow.isHidden = state["showsDepth"] as? Bool != true
        exposure.doubleValue = (state["exposureEV"] as? NSNumber)?.doubleValue ?? 0
        let depthLimit = (state["depthLimit"] as? NSNumber)?.doubleValue ?? 100
        depth.doubleValue = log10(depthLimit)
        evReadout.stringValue = String(format: "%+.1f EV", exposure.doubleValue)
        depthReadout.stringValue = String(format: "%.1f", depthLimit)

        let pending = state["pending"] as? Bool == true
        let effective = state["effectiveTitle"] as? String ?? ""
        let reason = state["failure"] as? String ?? ""
        let status =
            if !pending { reason } else if state["capabilitiesReady"] as? Bool == true {
                "Applies on the next rendered frame."
            } else {
                "Waiting for a frame from the current renderer."
            }
        let displayed = effective.isEmpty ? "" : "Showing \(effective)."
        summary.stringValue = [displayed, status].filter { !$0.isEmpty }.joined(separator: " ")
        explanation.stringValue = state["explanation"] as? String ?? ""
        explanation.isHidden = explanation.stringValue.isEmpty
    }

    @objc private func update(_ sender: NSControl) {
        let payload: NSDictionary
        if sender === exposure {
            payload = ["exposureEV": exposure.doubleValue]
        } else if sender === depth {
            payload = ["depthLimit": pow(10, depth.doubleValue)]
        } else {
            guard let id = picker.selectedItem?.representedObject as? String else { return }
            payload = ["view": id]
        }
        applyDiagnosticPayload(payload, to: saverView, selector: Self.applySelector)
        refresh()
    }
}
