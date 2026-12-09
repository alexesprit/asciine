import AppKit
import ScreenSaver

final class DevelopmentPlaybackSection: NSObject, DevelopmentDiagnosticSection {
    private static let applySelector = NSSelectorFromString("applyDevelopmentPlayback:")
    private static let diagnosticsSelector = NSSelectorFromString("developmentPathTracingDiagnostics")
    private let samples = NSPopUpButton()
    private let traceSummary = NSTextField(wrappingLabelWithString: "")
    private weak var saverView: ScreenSaverView?
    private var paused = false
    private let pauseButton = NSButton(title: "Pause", target: nil, action: nil)
    private let technique = NSSegmentedControl(
        labels: ["Saved", "Raster", "Path Trace"], trackingMode: .selectOne, target: nil, action: nil)
    private let speed = NSSlider(value: 1, minValue: 0.1, maxValue: 8, target: nil, action: nil)
    private let speedValue = NSTextField(labelWithString: "1.0×")
    let containerView = NSStackView()

    init(saverView: ScreenSaverView) {
        self.saverView = saverView
        super.init()
        let heading = sectionHeading("PLAYBACK")

        pauseButton.bezelStyle = .rounded
        pauseButton.controlSize = .small
        pauseButton.target = self
        pauseButton.action = #selector(togglePause)
        technique.selectedSegment = 0
        technique.controlSize = .small
        technique.font = .systemFont(ofSize: 11)
        technique.setAccessibilityLabel("Preview renderer")
        technique.target = self
        technique.action = #selector(updatePlayback)
        speed.controlSize = .small
        speed.isContinuous = true
        speed.widthAnchor.constraint(equalToConstant: 138).isActive = true
        speed.setAccessibilityLabel("Simulation speed")
        speed.target = self
        speed.action = #selector(updatePlayback)
        speedValue.font = .monospacedDigitSystemFont(ofSize: 10.5, weight: .regular)
        let speedLabel = NSTextField(labelWithString: "Sim Speed")
        speedLabel.font = .systemFont(ofSize: 11)
        let speedRow = NSStackView(views: [speedLabel, speed, speedValue])
        speedRow.orientation = .horizontal
        speedRow.spacing = 6
        let rendererRow = NSStackView(views: [pauseButton, technique])
        rendererRow.orientation = .horizontal
        rendererRow.spacing = 6
        let sampleLabel = NSTextField(labelWithString: "Trace Samples")
        sampleLabel.font = .systemFont(ofSize: 11)
        samples.controlSize = .small
        samples.setAccessibilityLabel("Path tracing samples per cell")
        samples.target = self
        samples.action = #selector(updatePlayback)
        let sampleRow = NSStackView(views: [sampleLabel, samples])
        sampleRow.spacing = 8
        traceSummary.font = .systemFont(ofSize: 10)
        traceSummary.textColor = .secondaryLabelColor
        traceSummary.widthAnchor.constraint(equalToConstant: 260).isActive = true
        if let values = diagnostics(), let choices = values["choices"] as? [NSNumber] {
            for choice in choices {
                samples.addItem(withTitle: "\(choice) spp")
                samples.lastItem?.representedObject = choice
            }
            if let selected = values["defaultSamples"] as? NSNumber {
                samples.selectItem(withTitle: "\(selected) spp")
            }
        } else {
            sampleRow.isHidden = true
            traceSummary.isHidden = true
        }
        let reset = NSButton(title: "Reset Playback", target: self, action: #selector(resetPlayback))
        reset.controlSize = .small

        configureDiagnosticStack(containerView)
        for row in [heading, rendererRow, speedRow, sampleRow, traceSummary, reset] as [NSView] {
            containerView.addArrangedSubview(row)
        }
        containerView.isHidden = !saverView.responds(to: Self.applySelector)
        refresh()
    }

    private func diagnostics() -> [String: Any]? {
        diagnosticValue(from: saverView, selector: Self.diagnosticsSelector)
    }

    func refresh() {
        guard let values = diagnostics() else { return }
        traceSummary.stringValue = values["summary"] as? String ?? ""
    }

    @objc func togglePause() {
        guard !containerView.isHidden else { return }
        paused.toggle()
        updatePlayback()
    }

    @objc private func resetPlayback() {
        paused = false
        technique.selectedSegment = 0
        speed.doubleValue = 1
        if let value = diagnostics()?["defaultSamples"] as? NSNumber {
            samples.selectItem(withTitle: "\(value) spp")
        }
        updatePlayback()
    }

    @objc private func updatePlayback() {
        pauseButton.title = paused ? "Resume" : "Pause"
        speedValue.stringValue = String(format: "%.1f×", speed.doubleValue)
        var payload: [String: Any] = ["paused": paused]
        if let value = samples.selectedItem?.representedObject as? NSNumber {
            payload["pathTracingSamples"] = value
        }
        if abs(speed.doubleValue - 1) > 0.02 {
            payload["simulationSpeed"] = speed.doubleValue
        }
        switch technique.selectedSegment {
        case 1: payload["renderTechnique"] = "raster"
        case 2: payload["renderTechnique"] = "path-tracing"
        default: break
        }
        guard saverView?.responds(to: Self.applySelector) == true else { return }
        applyDiagnosticPayload(payload as NSDictionary, to: saverView, selector: Self.applySelector)
        refresh()
    }
}
