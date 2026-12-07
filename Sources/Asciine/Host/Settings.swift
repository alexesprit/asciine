import AppKit
import ScreenSaver
import os

private let settingsLog = Logger(subsystem: "io.github.alexesprit.asciine", category: "options")

/// What the user can change in "Options…".
///
/// Kept in a small property list of our own, not in ScreenSaverDefaults. The
/// saver runs inside the sandboxed legacyScreenSaver. The options sheet and
/// saver can both read the file in Application Support even when the host
/// cannot read the system preferences.
enum Settings {
    static let module = "io.github.alexesprit.asciine"

    private struct Values: Equatable {
        var spanning = false
        var hud = true
        var showPerformance = false
        var cellScale = CellScale.normal
        var glyphStyle = GlyphStyle.classic
        var frameLimit = FrameLimit.fps30
        var scene = SceneChoice.aquarium
        var oceanRain = RainMode.off
        var oceanTime = "local"
        var backend = RenderBackend.cpu
        var technique = RenderTechnique.rasterization

        var effectiveBackend: RenderBackend {
            scene.supportedBackends.contains(backend) ? backend : scene.supportedBackends[0]
        }
        /// Whatever `source` has a value for replaces what is here.
        mutating func take(_ source: (String) -> Any?) {
            oceanRain = RainMode(saved: source("oceanRain"))
            if let time = source("oceanTime") as? String, OceanDriveClock(argument: time) != nil { oceanTime = time }
            if let v = source("spanning") as? Bool { spanning = v }
            if let raw = source("scene") as? String, let choice = SceneChoice(rawValue: raw) { scene = choice }
            if let v = source("hud") as? Bool { hud = v }
            if let v = source("showPerformance") as? Bool { showPerformance = v }
            glyphStyle = GlyphStyle(saved: source("glyphStyle"))
            cellScale = CellScale(saved: source("cellScale"), legacyDenser: source("denser"))
            if let v = source("frameLimit") as? Int, let limit = FrameLimit(rawValue: v) { frameLimit = limit }
            if let v = source("backend") as? String, let backend = RenderBackend(rawValue: v) { self.backend = backend }
            if let v = source("technique") as? String, let technique = RenderTechnique(rawValue: v) {
                self.technique = technique
            }
        }
    }

    /// `~/Library/Application Support/io.github.alexesprit.asciine/settings.plist`.
    /// Inside the sandbox "~" is the host's container,
    /// `~/Library/Containers/com.apple.ScreenSaver.Engine.legacyScreenSaver/Data`,
    /// the one place the saver is allowed to write to.
    static let file: URL = {
        let support =
            FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return support.appendingPathComponent(module).appendingPathComponent("settings.plist")
    }()

    /// Tells one version of the file from the next without opening it. An
    /// atomic write puts a new file in place of the old one, hence the inode.
    private struct Stamp: Equatable {
        var inode: UInt64
        var seconds: Int
        var nanoseconds: Int
        var size: Int64
    }

    private static func stamp() -> Stamp? {
        var s = stat()
        guard stat(file.path, &s) == 0 else { return nil }
        return Stamp(
            inode: UInt64(s.st_ino), seconds: s.st_mtimespec.tv_sec,
            nanoseconds: s.st_mtimespec.tv_nsec, size: Int64(s.st_size))
    }

    /// What was read last, and the state of the file at that moment.
    private static var cached: (stamp: Stamp?, values: Values)?

    /// The options sheet and saver can run in different processes. Reload when the file changes.
    private static func current() -> Values {
        let now = stamp()
        if let c = cached, c.stamp == now { return c.values }
        var values = Values()
        if now != nil, let data = try? Data(contentsOf: file),
            let saved = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
        {
            values.take { saved[$0] }
        }
        cached = (now, values)
        return values
    }

    private static func save(_ values: Values) {
        guard values != current() else { return }
        var saved: [String: Any] = [
            "oceanRain": values.oceanRain.rawValue, "oceanTime": values.oceanTime, "scene": values.scene.rawValue,
            "hud": values.hud,
            "showPerformance": values.showPerformance,
            "spanning": values.spanning, "cellScale": values.cellScale.rawValue,
            "frameLimit": values.frameLimit.rawValue, "backend": values.backend.rawValue,
            "technique": values.technique.rawValue, "glyphStyle": values.glyphStyle.rawValue,
        ]
        saved["denser"] = values.cellScale.legacyDenser
        if let data = try? PropertyListSerialization.data(fromPropertyList: saved, format: .xml, options: 0) {
            try? FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: file, options: .atomic)
        }
        // If the write failed, the choice still holds while this process lives.
        cached = (stamp(), values)
    }

    static var spanning: Bool {
        get { current().spanning }
        set { var v = current(); v.spanning = newValue; save(v) }
    }

    static var hud: Bool {
        get { current().hud }
        set { var v = current(); v.hud = newValue; save(v) }
    }

    static var showPerformance: Bool {
        get { current().showPerformance }
        set { var v = current(); v.showPerformance = newValue; save(v) }
    }

    static var glyphStyle: GlyphStyle {
        get { current().glyphStyle }
        set { var v = current(); v.glyphStyle = newValue; save(v) }
    }

    static var cellScale: CellScale {
        get { current().cellScale }
        set { var v = current(); v.cellScale = newValue; save(v) }
    }

    static var sceneOptions: SceneOptions {
        let values = current()
        return SceneOptions(
            rain: values.oceanRain, clock: OceanDriveClock(argument: values.oceanTime) ?? .local,
            environment: ProcessInfo.processInfo.environment)
    }

    static var oceanRain: RainMode {
        get { current().oceanRain }
        set { var v = current(); v.oceanRain = newValue; save(v) }
    }

    static var oceanTime: String {
        get { current().oceanTime }
        set { var v = current(); v.oceanTime = newValue; save(v) }
    }

    static var scene: SceneChoice {
        get { current().scene }
        set { var v = current(); v.scene = newValue; save(v) }
    }

    static var backend: RenderBackend {
        get { current().effectiveBackend }
        set { var v = current(); v.backend = newValue; save(v) }
    }

    static var renderConfiguration: RenderConfiguration {
        let values = current()
        return RenderConfiguration(technique: values.technique, backend: values.effectiveBackend)
    }

    static var technique: RenderTechnique {
        get { current().technique }
        set { var v = current(); v.technique = newValue; save(v) }
    }

    static var frameLimit: FrameLimit {
        get { current().frameLimit }
        set { var v = current(); v.frameLimit = newValue; save(v) }
    }
}

/// The options sheet: built by hand, there is no nib in the bundle.
final class SettingsSheet: NSObject {
    let window: NSWindow
    private let content: NSView
    private let preview: AsciineView?
    private var panel: NSPanel?
    private var watch: Timer?
    private let spanBox = NSButton(checkboxWithTitle: "Span displays", target: nil, action: nil)
    private let hudBox = NSButton(checkboxWithTitle: "Show the status line", target: nil, action: nil)
    private let performanceBox = NSButton(checkboxWithTitle: "Show performance stats", target: nil, action: nil)
    private let glyphStylePopup = NSPopUpButton()
    private let cellScalePopup = NSPopUpButton()
    private let frameLimitPopup = NSPopUpButton()
    private let rainPopup = NSPopUpButton()
    private let oceanPopup = NSPopUpButton()
    private let oceanRow = NSStackView()
    private let scenePopup = NSPopUpButton()
    private let backendPopup = NSPopUpButton()
    private let techniquePopup = NSPopUpButton()
    private let techniqueNote = NSTextField(wrappingLabelWithString: "")
    var onChange: (() -> Void)?

    override init() {
        let contentRect = NSRect(x: 0, y: 0, width: 805, height: 550)
        let previewRect = NSRect(x: 0, y: 0, width: 520, height: 450)
        window = NSWindow(
            contentRect: contentRect,
            styleMask: [.titled], backing: .buffered, defer: true)
        content = NSView(frame: contentRect)
        preview = AsciineView(optionsPreviewFrame: previewRect)
        super.init()
        window.title = "Asciine"
        window.isReleasedWhenClosed = false

        let title = NSTextField(labelWithString: "Asciine")
        title.font = .boldSystemFont(ofSize: 14)
        let glyphStyleLabel = NSTextField(labelWithString: "Glyph Style")
        glyphStylePopup.addItems(withTitles: GlyphStyle.allCases.map(\.title))
        glyphStylePopup.setAccessibilityLabel(glyphStyleLabel.stringValue)
        glyphStylePopup.target = self
        glyphStylePopup.action = #selector(changed)
        let cellScaleLabel = NSTextField(labelWithString: "Character size")
        let backendLabel = NSTextField(labelWithString: "Rendering backend")
        let techniqueLabel = NSTextField(labelWithString: "Technique")
        let frameLimitLabel = NSTextField(labelWithString: "FPS limit")
        let done = NSButton(title: "Done", target: self, action: #selector(close))
        done.keyEquivalent = "\r"
        done.bezelStyle = .rounded

        spanBox.target = self
        spanBox.action = #selector(changed)
        hudBox.target = self
        hudBox.action = #selector(changed)
        performanceBox.target = self
        performanceBox.action = #selector(changed)
        cellScalePopup.addItems(withTitles: CellScale.allCases.map(\.percent))
        cellScalePopup.toolTip = "Smaller characters show more detail."
        cellScalePopup.setAccessibilityLabel(cellScaleLabel.stringValue)
        cellScalePopup.target = self
        cellScalePopup.action = #selector(changed)
        frameLimitPopup.setAccessibilityLabel(frameLimitLabel.stringValue)
        frameLimitPopup.target = self
        frameLimitPopup.action = #selector(changed)
        let sceneLabel = NSTextField(labelWithString: "Scene")
        scenePopup.addItems(
            withTitles: SceneChoice.allCases.map { $0.rawValue.replacingOccurrences(of: "-", with: " ").capitalized })
        scenePopup.setAccessibilityLabel(sceneLabel.stringValue)
        scenePopup.target = self
        scenePopup.action = #selector(changed)
        let sceneRow = NSStackView(views: [sceneLabel, scenePopup])
        let oceanLabel = NSTextField(labelWithString: "Boulevard time")
        oceanRow.orientation = .vertical
        oceanRow.alignment = .leading
        oceanRow.addArrangedSubview(NSStackView(views: [oceanLabel, oceanPopup]))
        rainPopup.addItems(withTitles: RainMode.allCases.map { $0.rawValue.capitalized })
        rainPopup.setAccessibilityLabel("Rain mode")
        oceanRow.addArrangedSubview(NSStackView(views: [NSTextField(labelWithString: "Rain"), rainPopup]))
        rainPopup.target = self
        rainPopup.action = #selector(changed)
        oceanPopup.setAccessibilityLabel(oceanLabel.stringValue)
        oceanPopup.target = self
        oceanPopup.action = #selector(changed)
        backendPopup.setAccessibilityLabel(backendLabel.stringValue)
        backendPopup.target = self
        backendPopup.action = #selector(changed)
        techniquePopup.addItems(withTitles: RenderTechnique.allCases.map(\.title))
        techniquePopup.setAccessibilityLabel(techniqueLabel.stringValue)
        techniquePopup.menu?.autoenablesItems = false
        techniquePopup.target = self
        techniquePopup.action = #selector(techniqueChanged)
        techniqueNote.textColor = .secondaryLabelColor
        techniqueNote.preferredMaxLayoutWidth = 220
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
        let doneRow = NSStackView(views: [NSView(), done])
        doneRow.orientation = .horizontal

        let stack = NSStackView(views: [
            title, sceneRow, oceanRow, spanBox, hudBox, performanceBox, cellScaleRow, frameLimitRow,
            backendRow, techniqueRow, techniqueNote,
            NSStackView(views: [glyphStyleLabel, glyphStylePopup]), doneRow,
        ])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 22, bottom: 18, right: 22)
        stack.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stack.topAnchor.constraint(equalTo: content.topAnchor),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            doneRow.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -44),
            techniqueNote.widthAnchor.constraint(lessThanOrEqualToConstant: 220),
        ])
        if let preview {
            preview.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(preview)
            NSLayoutConstraint.activate([
                preview.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
                preview.topAnchor.constraint(equalTo: content.topAnchor, constant: 20),
                preview.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -20),
                preview.widthAnchor.constraint(equalToConstant: previewRect.width),
                stack.leadingAnchor.constraint(equalTo: preview.trailingAnchor),
            ])
        } else {
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor).isActive = true
        }
        window.contentView = content
        observePreviewVisibility(in: window)
        load()
    }

    func load() {
        oceanRow.isHidden = Settings.scene != .oceanDrive
        rainPopup.selectItem(at: RainMode.allCases.firstIndex(of: Settings.oceanRain)!)
        let time = Settings.oceanTime
        oceanPopup.removeAllItems()
        let times = ["local", "cycle"] + (0..<24).map { String(format: "%02d:00", $0) }
        oceanPopup.addItems(withTitles: times.contains(time) ? times : times + [time])
        oceanPopup.selectItem(withTitle: time)
        spanBox.isEnabled = Settings.scene.supportsSpanning
        spanBox.state = Settings.spanning ? .on : .off
        hudBox.state = Settings.hud ? .on : .off
        performanceBox.state = Settings.showPerformance ? .on : .off
        cellScalePopup.selectItem(withTitle: Settings.cellScale.percent)
        let limit = Settings.frameLimit
        let limits = FrameLimit.presets.contains(limit) ? FrameLimit.presets : [limit] + FrameLimit.presets
        frameLimitPopup.removeAllItems()
        for option in limits {
            frameLimitPopup.addItem(withTitle: option.title)
            frameLimitPopup.lastItem?.tag = option.rawValue
        }
        frameLimitPopup.selectItem(withTag: limit.rawValue)
        scenePopup.selectItem(at: SceneChoice.allCases.firstIndex(of: Settings.scene)!)
        backendPopup.removeAllItems()
        backendPopup.addItems(withTitles: Settings.scene.supportedBackends.map(\.title))
        backendPopup.selectItem(withTitle: Settings.backend.title)
        let requested = Settings.renderConfiguration
        let device = preview?.renderer?.device
        let supportsPathTracing = Settings.scene.supportsPathTracing
        let selection = requested.resolve(sceneSupportsPathTracing: supportsPathTracing, device: device)
        let unavailable = RenderConfiguration(technique: .pathTracing, backend: requested.backend)
            .resolve(sceneSupportsPathTracing: supportsPathTracing, device: device).fallbackReason
        techniquePopup.selectItem(withTitle: selection.effective.technique.title)
        techniquePopup.item(withTitle: RenderTechnique.pathTracing.title)?.isEnabled = unavailable == nil
        techniquePopup.toolTip = unavailable?.message
        techniqueNote.stringValue = selection.fallbackReason?.message ?? ""
        techniqueNote.isHidden = techniqueNote.stringValue.isEmpty
        let glyph = Settings.glyphStyle
        glyphStylePopup.selectItem(withTitle: glyph.title)
    }

    @objc private func techniqueChanged() {
        guard RenderTechnique.allCases.indices.contains(techniquePopup.indexOfSelectedItem) else { return }
        Settings.technique = RenderTechnique.allCases[techniquePopup.indexOfSelectedItem]
        changed()
    }

    @objc private func changed() {
        Settings.oceanRain = RainMode.allCases[rainPopup.indexOfSelectedItem]
        Settings.spanning = spanBox.state == .on
        Settings.hud = hudBox.state == .on
        Settings.showPerformance = performanceBox.state == .on
        Settings.cellScale = CellScale.allCases[cellScalePopup.indexOfSelectedItem]
        Settings.glyphStyle = GlyphStyle.allCases[glyphStylePopup.indexOfSelectedItem]
        if let time = oceanPopup.titleOfSelectedItem { Settings.oceanTime = time }
        Settings.scene = SceneChoice.allCases[scenePopup.indexOfSelectedItem]
        if let title = backendPopup.titleOfSelectedItem,
            let selected = Settings.scene.supportedBackends.first(where: { $0.title == title })
        {
            Settings.backend = selected
        }
        Settings.frameLimit = FrameLimit(rawValue: frameLimitPopup.selectedTag()) ?? .fps30
        load()
        if let preview, preview.isAnimating { preview.reloadOptions() }
        onChange?()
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
