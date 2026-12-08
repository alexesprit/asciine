import AppKit
import ScreenSaver

#if SWIFT_PACKAGE
import AsciineEngine
#endif

final class CivilTimeDiagnosticsSection: NSObject {
    static let applySelector = NSSelectorFromString("applyTimeOfDayDiagnostics:")
    private static let summarySelector = NSSelectorFromString("timeOfDayDiagnosticSummary")

    let containerView = NSStackView()
    private weak var saverView: ScreenSaverView?
    private let clock = CivilTimeControls()
    private let summary = NSTextField(wrappingLabelWithString: "")

    init(saverView: ScreenSaverView, initial: SceneClock?, sidebarWidth: CGFloat) {
        self.saverView = saverView
        super.init()

        let separator = NSBox()
        separator.boxType = .separator
        let reset = NSButton(title: "Reset", target: self, action: #selector(resetClock))
        reset.bezelStyle = .rounded
        reset.controlSize = .small
        summary.font = .monospacedSystemFont(ofSize: 10, weight: .regular)
        summary.textColor = .secondaryLabelColor
        summary.preferredMaxLayoutWidth = sidebarWidth - 32
        let stack = NSStackView(views: [
            sectionHeading("TIME OF DAY OVERRIDE"), clock.view, reset, summary,
        ])
        configureDiagnosticStack(stack)
        containerView.orientation = .vertical
        containerView.alignment = .leading
        containerView.spacing = 0
        containerView.addArrangedSubview(separator)
        containerView.addArrangedSubview(stack)
        NSLayoutConstraint.activate([
            separator.widthAnchor.constraint(equalTo: containerView.widthAnchor),
            summary.widthAnchor.constraint(equalToConstant: sidebarWidth - 32),
        ])
        clock.select(initial)
        clock.changed = { [weak self] in self?.pushClock() }
        refresh()
    }

    func refresh() {
        let time = diagnosticSummary(from: saverView, selector: Self.summarySelector)
        containerView.isHidden = time == nil
        summary.stringValue = time ?? ""
    }

    private func pushClock() {
        applyDiagnosticPayload(clock.payload() as NSDictionary, to: saverView, selector: Self.applySelector)
        refresh()
    }

    @objc private func resetClock() {
        clock.reset()
        pushClock()
    }
}

private final class CivilTimeControls: NSObject {
    let view = NSStackView()
    var changed: (() -> Void)?
    private let timeModePopup = NSPopUpButton()
    private let freezeClockCheck = NSButton(
        checkboxWithTitle: "Freeze civil time", target: nil, action: nil)
    private let timeSlider = NSSlider(value: 12 * 60, minValue: 0, maxValue: 23 * 60 + 59, target: nil, action: nil)
    private let timeValue = NSTextField(labelWithString: "12:00")
    private let cycleSpeedSlider = NSSlider(value: 1, minValue: 0.1, maxValue: 8, target: nil, action: nil)
    private let cycleSpeedValue = NSTextField(labelWithString: "1.0×")

    override init() {
        super.init()
        timeModePopup.controlSize = .small
        timeModePopup.font = .systemFont(ofSize: 11.5)
        timeModePopup.addItems(withTitles: ["Saved", "System time", "Day/night cycle", "Fixed time"])
        timeModePopup.target = self
        timeModePopup.action = #selector(controlChanged)

        freezeClockCheck.controlSize = .small
        freezeClockCheck.font = .systemFont(ofSize: 11)
        freezeClockCheck.target = self
        freezeClockCheck.action = #selector(controlChanged)

        let quickHours: [(String, Int)] = [
            ("00", 0), ("06:15", 6 * 60 + 15), ("09", 9 * 60), ("12", 12 * 60), ("15", 15 * 60),
            ("17:30", 17 * 60 + 30),
        ]
        let quickHourRow = NSStackView(
            views: quickHours.map { title, mins in
                let button = NSButton(title: title, target: self, action: #selector(quickHourPressed(_:)))
                button.tag = mins
                button.bezelStyle = .rounded
                button.controlSize = .mini
                return button
            })
        quickHourRow.orientation = .horizontal
        quickHourRow.spacing = 4

        for slider in [cycleSpeedSlider, timeSlider] {
            slider.controlSize = .small
            slider.isContinuous = true
            slider.target = self
        }
        cycleSpeedSlider.action = #selector(controlChanged)
        timeSlider.action = #selector(timeSliderChanged)

        view.orientation = .vertical
        view.alignment = .leading
        view.spacing = 6
        for control in [
            labeledRow("Time", timeModePopup), freezeClockCheck, sliderRow("Clock", timeSlider, timeValue),
            quickHourRow, sliderRow("Cycle Speed", cycleSpeedSlider, cycleSpeedValue),
        ] as [NSView] {
            view.addArrangedSubview(control)
        }
        updateControlStates()
    }

    func select(_ clock: SceneClock?) {
        switch clock {
        case .local: timeModePopup.selectItem(at: 1)
        case .cycle: timeModePopup.selectItem(at: 2)
        case .fixed(let seconds):
            timeModePopup.selectItem(at: 3)
            timeSlider.doubleValue = Double(seconds) / 60
        case nil: timeModePopup.selectItem(at: 0)
        }
        updateControlStates()
    }

    func reset() {
        cycleSpeedSlider.doubleValue = 1
        freezeClockCheck.state = .off
        timeModePopup.selectItem(at: 0)
        updateControlStates()
    }

    func payload() -> [String: Any] {
        var dict: [String: Any] = [:]
        if abs(cycleSpeedSlider.doubleValue - 1) > 0.02 {
            dict["clockSpeed"] = NSNumber(value: cycleSpeedSlider.doubleValue)
        }
        if freezeClockCheck.state == .on {
            dict["freezeCivilTime"] = NSNumber(value: true)
        }
        switch timeModePopup.indexOfSelectedItem {
        case 1: dict["timeOfDay"] = "local"
        case 2: dict["timeOfDay"] = "cycle"
        case 3:
            let mins = Int(timeSlider.doubleValue.rounded())
            dict["timeOfDay"] = String(format: "%02d:%02d", mins / 60, mins % 60)
        default: break
        }
        return dict
    }

    private func updateControlStates() {
        cycleSpeedSlider.isEnabled =
            (timeModePopup.indexOfSelectedItem == 0 || timeModePopup.indexOfSelectedItem == 2)
            && freezeClockCheck.state == .off
        cycleSpeedValue.stringValue = String(format: "%.1f×", cycleSpeedSlider.doubleValue)

        let fixedTime = timeModePopup.indexOfSelectedItem == 3
        timeSlider.isEnabled = fixedTime
        let mins = Int(timeSlider.doubleValue.rounded())
        timeValue.stringValue = String(format: "%02d:%02d", mins / 60, mins % 60)
    }

    @objc private func controlChanged() {
        updateControlStates()
        changed?()
    }

    @objc private func quickHourPressed(_ sender: NSButton) {
        timeModePopup.selectItem(at: 3)
        timeSlider.doubleValue = Double(sender.tag)
        updateControlStates()
        changed?()
    }

    @objc private func timeSliderChanged() {
        timeModePopup.selectItem(at: 3)
        updateControlStates()
        changed?()
    }
}
