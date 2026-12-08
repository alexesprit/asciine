import AppKit
import Metal
import ScreenSaver
import os

private let settingsLog = Logger(subsystem: Settings.module, category: "options")

/// Reusable settings controls shared by the System Settings sheet and the standalone development host.
final class SettingsControlsView: NSView {
    let stack = NSStackView()
    private let spanBox = NSButton(checkboxWithTitle: "Span displays", target: nil, action: nil)
    private let hudBox = NSButton(checkboxWithTitle: "Show the status line", target: nil, action: nil)
    private let performanceBox = NSButton(checkboxWithTitle: "Show performance stats", target: nil, action: nil)
    private let glyphStylePopup = NSPopUpButton()
    private let cellScalePopup = NSPopUpButton()
    private let frameLimitPopup = NSPopUpButton()
    private let rainPopup = NSPopUpButton()
    private let timePopup = NSPopUpButton()
    private let fixedTimePicker = NSDatePicker()
    private let timeRow = NSStackView()
    private let rainRow = NSStackView()
    private let scenePopup = NSPopUpButton()
    private let backendPopup = NSPopUpButton()
    private let techniquePopup = NSPopUpButton()
    private let techniqueNote = NSTextField(wrappingLabelWithString: "")
    let saveErrorLabel = NSTextField(wrappingLabelWithString: "")

    var deviceProvider: () -> MTLDevice? = { nil }
    var onChange: (() -> Void)?

    init(titleText: String = "Asciine", insets: NSEdgeInsets = NSEdgeInsets(top: 20, left: 22, bottom: 18, right: 22)) {
        super.init(frame: .zero)
        let title = NSTextField(labelWithString: titleText)
        title.font = .boldSystemFont(ofSize: 14)

        let glyphStyleLabel = NSTextField(labelWithString: "Glyph Style")
        glyphStylePopup.addItems(withTitles: GlyphStyle.allCases.map(\.title))
        glyphStylePopup.setAccessibilityLabel(glyphStyleLabel.stringValue)
        glyphStylePopup.target = self
        glyphStylePopup.action = #selector(glyphStyleChanged)

        let cellScaleLabel = NSTextField(labelWithString: "Character size")
        let backendLabel = NSTextField(labelWithString: "Rendering backend")
        let techniqueLabel = NSTextField(labelWithString: "Technique")
        let frameLimitLabel = NSTextField(labelWithString: "FPS limit")

        spanBox.target = self
        spanBox.action = #selector(spanChanged)
        hudBox.target = self
        hudBox.action = #selector(hudChanged)
        performanceBox.target = self
        performanceBox.action = #selector(performanceChanged)

        cellScalePopup.addItems(withTitles: CellScale.allCases.map(\.percent))
        cellScalePopup.toolTip = "Smaller characters show more detail."
        cellScalePopup.setAccessibilityLabel(cellScaleLabel.stringValue)
        cellScalePopup.target = self
        cellScalePopup.action = #selector(cellScaleChanged)

        frameLimitPopup.setAccessibilityLabel(frameLimitLabel.stringValue)
        frameLimitPopup.target = self
        frameLimitPopup.action = #selector(frameLimitChanged)

        let sceneLabel = NSTextField(labelWithString: "Scene")
        scenePopup.addItems(
            withTitles: SceneChoice.allCases.map { $0.rawValue.replacingOccurrences(of: "-", with: " ").capitalized })
        scenePopup.setAccessibilityLabel(sceneLabel.stringValue)
        scenePopup.target = self
        scenePopup.action = #selector(sceneChanged)
        let sceneRow = NSStackView(views: [sceneLabel, scenePopup])

        let timeLabel = NSTextField(labelWithString: "Time of Day")
        timePopup.addItems(withTitles: ["System time", "Day/night cycle", "Fixed time"])
        timePopup.setAccessibilityLabel(timeLabel.stringValue)
        timePopup.target = self
        timePopup.action = #selector(timeOfDayChanged)
        fixedTimePicker.datePickerStyle = .textFieldAndStepper
        fixedTimePicker.datePickerElements = .hourMinute
        fixedTimePicker.timeZone = TimeZone(secondsFromGMT: 0)
        fixedTimePicker.dateValue = Date(timeIntervalSinceReferenceDate: 43_200)
        fixedTimePicker.setAccessibilityLabel("Fixed time")
        fixedTimePicker.target = self
        fixedTimePicker.action = #selector(timeOfDayChanged)
        timeRow.orientation = .vertical
        timeRow.alignment = .leading
        timeRow.addArrangedSubview(NSStackView(views: [timeLabel, timePopup]))
        timeRow.addArrangedSubview(fixedTimePicker)

        rainPopup.addItems(withTitles: RainMode.allCases.map { $0.rawValue.capitalized })
        rainPopup.setAccessibilityLabel("Rain mode")
        rainRow.addArrangedSubview(NSTextField(labelWithString: "Rain"))
        rainRow.addArrangedSubview(rainPopup)
        rainPopup.target = self
        rainPopup.action = #selector(oceanRainChanged)

        backendPopup.setAccessibilityLabel(backendLabel.stringValue)
        backendPopup.target = self
        backendPopup.action = #selector(backendChanged)

        techniquePopup.addItems(withTitles: RenderTechnique.allCases.map(\.title))
        techniquePopup.setAccessibilityLabel(techniqueLabel.stringValue)
        techniquePopup.menu?.autoenablesItems = false
        techniquePopup.target = self
        techniquePopup.action = #selector(techniqueChanged)
        techniqueNote.textColor = .secondaryLabelColor
        techniqueNote.preferredMaxLayoutWidth = 220

        saveErrorLabel.font = .systemFont(ofSize: 11)
        saveErrorLabel.textColor = .systemRed
        saveErrorLabel.preferredMaxLayoutWidth = 220
        saveErrorLabel.maximumNumberOfLines = 2
        saveErrorLabel.lineBreakMode = .byTruncatingMiddle
        saveErrorLabel.isHidden = true

        let cellScaleRow = NSStackView(views: [cellScaleLabel, cellScalePopup])
        cellScaleRow.orientation = .horizontal
        cellScaleRow.spacing = 10
        let frameLimitRow = NSStackView(views: [frameLimitLabel, frameLimitPopup])
        frameLimitRow.orientation = .horizontal
        frameLimitRow.spacing = 10
        let backendRow = NSStackView(views: [backendLabel, backendPopup])
        backendRow.spacing = 10
        let techniqueRow = NSStackView(views: [techniqueLabel, techniquePopup])
        techniqueRow.spacing = 10

        for view in [
            title, sceneRow, spanBox, hudBox, performanceBox, cellScaleRow, frameLimitRow,
            timeRow,
            backendRow, techniqueRow, techniqueNote,
            NSStackView(views: [glyphStyleLabel, glyphStylePopup]),
            rainRow,
            saveErrorLabel,
        ] {
            stack.addArrangedSubview(view)
        }
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.edgeInsets = insets
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            techniqueNote.widthAnchor.constraint(lessThanOrEqualToConstant: 220),
            saveErrorLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 220),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func load() {
        let values = Settings.values
        rainRow.isHidden = values.scene != .oceanDrive
        rainPopup.selectItem(at: RainMode.allCases.firstIndex(of: values.oceanRain)!)
        timeRow.isHidden = !values.scene.supportsTimeOfDay
        switch values.timeOfDay {
        case .local: timePopup.selectItem(at: 0)
        case .cycle: timePopup.selectItem(at: 1)
        case .fixed(let seconds):
            timePopup.selectItem(at: 2)
            fixedTimePicker.dateValue = Date(timeIntervalSinceReferenceDate: Double(seconds))
        }
        fixedTimePicker.isHidden = timePopup.indexOfSelectedItem != 2
        spanBox.isEnabled = values.scene.supportsSpanning
        spanBox.state = values.spanning ? .on : .off
        hudBox.state = values.hud ? .on : .off
        performanceBox.state = values.showPerformance ? .on : .off
        cellScalePopup.selectItem(withTitle: values.cellScale.percent)
        let limit = values.frameLimit
        let limits = FrameLimit.presets.contains(limit) ? FrameLimit.presets : [limit] + FrameLimit.presets
        frameLimitPopup.removeAllItems()
        for option in limits {
            frameLimitPopup.addItem(withTitle: option.title)
            frameLimitPopup.lastItem?.tag = option.rawValue
        }
        frameLimitPopup.selectItem(withTag: limit.rawValue)
        scenePopup.selectItem(at: SceneChoice.allCases.firstIndex(of: values.scene)!)
        backendPopup.removeAllItems()
        backendPopup.addItems(withTitles: values.scene.supportedBackends.map(\.title))
        backendPopup.selectItem(withTitle: values.effectiveBackend.title)

        let requested = values.renderConfiguration
        let device = deviceProvider()
        let supportsPathTracing = values.scene.supportsPathTracing
        let selection = requested.resolve(sceneSupportsPathTracing: supportsPathTracing, device: device)
        let unavailable = RenderConfiguration(technique: .pathTracing, backend: requested.backend)
            .resolve(sceneSupportsPathTracing: supportsPathTracing, device: device).fallbackReason
        techniquePopup.selectItem(withTitle: selection.effective.technique.title)
        techniquePopup.item(withTitle: RenderTechnique.pathTracing.title)?.isEnabled = unavailable == nil
        techniquePopup.toolTip = unavailable?.message
        techniqueNote.stringValue = selection.fallbackReason?.message ?? ""
        techniqueNote.isHidden = techniqueNote.stringValue.isEmpty
        glyphStylePopup.selectItem(withTitle: values.glyphStyle.title)
        if let error = Settings.lastSaveError {
            saveErrorLabel.stringValue = "Could not save. Reapply changes once saving works."
            saveErrorLabel.toolTip =
                "\(error.localizedDescription) Unsaved changes are temporary and are discarded when settings reload or a save succeeds."
            saveErrorLabel.isHidden = false
        } else {
            saveErrorLabel.stringValue = ""
            saveErrorLabel.toolTip = nil
            saveErrorLabel.isHidden = true
        }
    }

    /// Cycles the persisted glyph style from authoritative settings and refreshes both UI and view.
    @objc func cycleGlyphStyle() {
        let styles = GlyphStyle.allCases
        let current = Settings.values.glyphStyle
        let index = styles.firstIndex(of: current) ?? 0
        let next = styles[(index + 1) % styles.count]
        applyChanges(["glyphStyle": next.rawValue])
    }

    @objc private func sceneChanged() {
        guard SceneChoice.allCases.indices.contains(scenePopup.indexOfSelectedItem) else { return }
        applyChanges(["scene": SceneChoice.allCases[scenePopup.indexOfSelectedItem].rawValue])
    }

    @objc private func timeOfDayChanged() {
        let clock: SceneClock
        switch timePopup.indexOfSelectedItem {
        case 0: clock = .local
        case 1: clock = .cycle
        case 2:
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = fixedTimePicker.timeZone ?? TimeZone(secondsFromGMT: 0)!
            let time = calendar.dateComponents([.hour, .minute], from: fixedTimePicker.dateValue)
            guard let hour = time.hour, let minute = time.minute else { return }
            clock = .fixed(hour * 3600 + minute * 60)
        default: return
        }
        applyChanges(["timeOfDay": clock.argument])
    }

    @objc private func oceanRainChanged() {
        guard RainMode.allCases.indices.contains(rainPopup.indexOfSelectedItem) else { return }
        applyChanges(["oceanRain": RainMode.allCases[rainPopup.indexOfSelectedItem].rawValue])
    }

    @objc private func spanChanged() {
        applyChanges(["spanning": spanBox.state == .on])
    }

    @objc private func hudChanged() {
        applyChanges(["hud": hudBox.state == .on])
    }

    @objc private func performanceChanged() {
        applyChanges(["showPerformance": performanceBox.state == .on])
    }

    @objc private func cellScaleChanged() {
        guard CellScale.allCases.indices.contains(cellScalePopup.indexOfSelectedItem) else { return }
        applyChanges(["cellScale": CellScale.allCases[cellScalePopup.indexOfSelectedItem].rawValue])
    }

    @objc private func frameLimitChanged() {
        guard let limit = FrameLimit(rawValue: frameLimitPopup.selectedTag()) else { return }
        applyChanges(["frameLimit": limit.rawValue])
    }

    @objc private func backendChanged() {
        let supported = Settings.values.scene.supportedBackends
        guard let title = backendPopup.titleOfSelectedItem,
            let selected = supported.first(where: { $0.title == title })
        else { return }
        applyChanges(["backend": selected.rawValue])
    }

    @objc private func techniqueChanged() {
        guard RenderTechnique.allCases.indices.contains(techniquePopup.indexOfSelectedItem) else { return }
        applyChanges(["technique": RenderTechnique.allCases[techniquePopup.indexOfSelectedItem].rawValue])
    }

    @objc private func glyphStyleChanged() {
        guard GlyphStyle.allCases.indices.contains(glyphStylePopup.indexOfSelectedItem) else { return }
        applyChanges(["glyphStyle": GlyphStyle.allCases[glyphStylePopup.indexOfSelectedItem].rawValue])
    }

    private func applyChanges(_ changes: [String: Any]) {
        Settings.apply(changes)
        if let error = Settings.lastSaveError {
            settingsLog.error("failed to save settings: \(error.localizedDescription, privacy: .public)")
        }
        load()
        onChange?()
    }
}

/// The System Settings options sheet: built by hand, there is no nib in the bundle.
final class SettingsSheet: NSObject {
    let window: NSWindow
    let controls: SettingsControlsView
    private let content: NSView
    private let preview: AsciineView?
    private var panel: NSPanel?
    private var watch: Timer?
    var onChange: (() -> Void)?

    override init() {
        let contentRect = NSRect(x: 0, y: 0, width: 805, height: 550)
        let previewRect = NSRect(x: 0, y: 0, width: 520, height: 450)
        window = NSWindow(
            contentRect: contentRect,
            styleMask: [.titled], backing: .buffered, defer: true)
        content = NSView(frame: contentRect)
        preview = AsciineView(optionsPreviewFrame: previewRect)
        controls = SettingsControlsView()
        super.init()
        window.title = "Asciine"
        window.isReleasedWhenClosed = false

        let done = NSButton(title: "Done", target: self, action: #selector(close))
        done.keyEquivalent = "\r"
        done.bezelStyle = .rounded
        let doneRow = NSStackView(views: [NSView(), done])
        doneRow.orientation = .horizontal
        controls.stack.addArrangedSubview(doneRow)
        controls.deviceProvider = { [weak self] in self?.preview?.renderer?.device }
        controls.onChange = { [weak self] in
            guard let self else { return }
            if let preview = self.preview, preview.isAnimating { preview.reloadOptions() }
            self.onChange?()
        }

        controls.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(controls)
        NSLayoutConstraint.activate([
            controls.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            controls.topAnchor.constraint(equalTo: content.topAnchor),
            controls.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            doneRow.widthAnchor.constraint(equalTo: controls.stack.widthAnchor, constant: -44),
        ])
        if let preview {
            preview.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(preview)
            NSLayoutConstraint.activate([
                preview.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
                preview.topAnchor.constraint(equalTo: content.topAnchor, constant: 20),
                preview.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -20),
                preview.widthAnchor.constraint(equalToConstant: previewRect.width),
                controls.leadingAnchor.constraint(equalTo: preview.trailingAnchor),
            ])
        } else {
            controls.leadingAnchor.constraint(equalTo: content.leadingAnchor).isActive = true
        }
        window.contentView = content
        observePreviewVisibility(in: window)
        load()
    }

    func load() {
        controls.load()
    }

    /// The window to hand to the host, which will begin it as a sheet.
    func prepare() -> NSWindow {
        closePanel()
        window.contentView = content
        load()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            self?.detachIfNotShown()
            self?.updatePreviewVisibility()
        }
        return window
    }

    /// macOS 26: once the Screen Saver sheet of System Settings has been
    /// opened a second time, a sheet the host begins never reaches the
    /// screen, and it blocks "Options…" for as long as it is not ended.
    private func detachIfNotShown() {
        guard let parent = window.sheetParent, !window.occlusionState.contains(.visible) else { return }
        settingsLog.notice("the options sheet was not shown: opening a panel instead")
        parent.endSheet(window)
        window.orderOut(nil)

        let p = NSPanel(
            contentRect: content.frame, styleMask: [.titled, .fullSizeContentView, .nonactivatingPanel],
            backing: .buffered, defer: false)
        p.title = window.title
        p.titleVisibility = .hidden
        p.titlebarAppearsTransparent = true
        p.isMovableByWindowBackground = true
        p.isReleasedWhenClosed = false
        p.isFloatingPanel = true
        p.level = .modalPanel
        p.hidesOnDeactivate = false
        p.contentView = content
        p.setFrameOrigin(SettingsSheet.origin(for: p.frame.size))
        // the main window of System Settings and its Screen Saver sheet
        let under = SettingsSheet.settingsWindows().map(\.id)
        panel = p
        observePreviewVisibility(in: p)
        p.orderFrontRegardless()
        // nothing tells the host that the sheet under the panel has been closed
        watch = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            let now = Set(SettingsSheet.settingsWindows().map(\.id))
            if !under.allSatisfy(now.contains) { self?.closePanel() }
        }
    }

    /// The windows of System Settings on screen, front to back, in Cocoa coordinates.
    private static func settingsWindows() -> [(id: Int, frame: NSRect)] {
        let all =
            CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        let pids = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.systempreferences")
            .map { Int($0.processIdentifier) }
        return all.compactMap { w in
            guard let pid = w[kCGWindowOwnerPID as String] as? Int, pids.contains(pid),
                (w[kCGWindowLayer as String] as? Int) == 0,
                let id = w[kCGWindowNumber as String] as? Int,
                let bounds = w[kCGWindowBounds as String] as? NSDictionary,
                let r = CGRect(dictionaryRepresentation: bounds)
            else { return nil }
            return (id, NSRect(x: r.minX, y: top - r.maxY, width: r.width, height: r.height))
        }
    }

    /// Centred on the Screen Saver sheet of System Settings, or on the screen with the pointer.
    private static func origin(for size: NSSize) -> NSPoint {
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        let area = settingsWindows().first?.frame ?? screen?.visibleFrame ?? .zero
        return NSPoint(x: area.midX - size.width / 2, y: area.midY - size.height / 2)
    }

    func closePanel() {
        watch?.invalidate()
        watch = nil
        if let panel {
            self.panel = nil
            stopPreview()
            NotificationCenter.default.removeObserver(
                self, name: NSWindow.didChangeOcclusionStateNotification, object: panel)
            panel.close()
        }
    }

    private func observePreviewVisibility(in window: NSWindow) {
        NotificationCenter.default.addObserver(
            self, selector: #selector(previewVisibilityChanged), name: NSWindow.didChangeOcclusionStateNotification,
            object: window)
    }

    @objc private func previewVisibilityChanged(_: Notification) {
        updatePreviewVisibility()
    }

    private func updatePreviewVisibility() {
        guard let preview, let host = preview.window else { return }
        if host.isVisible && host.occlusionState.contains(.visible) {
            if !preview.isAnimating { preview.startAnimation() }
        } else {
            stopPreview()
        }
    }

    private func stopPreview() {
        if let preview, preview.isAnimating { preview.stopAnimation() }
    }

    @objc private func close() {
        stopPreview()
        if panel != nil {
            closePanel()
        } else if let parent = window.sheetParent {
            parent.endSheet(window)
        } else {
            window.close()
        }
    }
}
