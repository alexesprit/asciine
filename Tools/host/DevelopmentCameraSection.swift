import AppKit
import ScreenSaver

/// Input capture belongs to the standalone window, never to the installed saver.
final class DevelopmentCameraSection: NSObject, DevelopmentDiagnosticSection {
    private static let applySelector = NSSelectorFromString("applyDevelopmentCamera:")
    private static let diagnosticsSelector = NSSelectorFromString("developmentCameraDiagnostics")
    private weak var saverView: ScreenSaverView?
    let containerView = NSStackView()
    private let fly = NSButton(checkboxWithTitle: "Fly Camera", target: nil, action: nil)
    private let copy = NSButton(title: "Copy Camera Pose", target: nil, action: nil)
    private let status = NSTextField(wrappingLabelWithString: "")
    private var monitor: Any?
    private var observers: [NSObjectProtocol] = []
    private var keys: Set<UInt16> = []
    private var captured = false
    private var priorMouseMovedEvents = false
    private var sceneID: String?

    init(saverView: ScreenSaverView) {
        self.saverView = saverView
        super.init()
        configureDiagnosticStack(containerView)
        fly.target = self
        fly.action = #selector(toggleFly)
        copy.target = self
        copy.action = #selector(copyPose)
        let reset = NSButton(title: "Reset Camera", target: self, action: #selector(resetCamera))
        configureDiagnosticSummary(status, width: 268)
        [sectionHeading("CAMERA"), fly, reset, copy, status].forEach { containerView.addArrangedSubview($0) }
        monitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .mouseMoved, .leftMouseDragged, .keyDown, .keyUp, .flagsChanged]
        ) { [weak self] event in
            guard let self else { return event }
            return self.handle(event)
        }
        for name in [
            NSWindow.didResignKeyNotification, NSApplication.didResignActiveNotification,
            NSApplication.didHideNotification, NSWindow.willCloseNotification,
            NSWindow.didMiniaturizeNotification,
        ] {
            observers.append(
                NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) {
                    [weak self] notification in
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        if let window = notification.object as? NSWindow, window !== self.saverView?.window { return }
                        self.releaseInput()
                    }
                })
        }
        refresh()
    }

    deinit {
        if let monitor { NSEvent.removeMonitor(monitor) }
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        if captured {
            saverView?.window?.acceptsMouseMovedEvents = priorMouseMovedEvents
            CGAssociateMouseAndMouseCursorPosition(1)
            NSCursor.unhide()
        }
    }

    private func apply(_ fields: [String: Any]) {
        applyDiagnosticPayload(fields as NSDictionary, to: saverView, selector: Self.applySelector)
    }

    func refresh() {
        let diagnostics: NSDictionary? = diagnosticValue(from: saverView, selector: Self.diagnosticsSelector)
        let available = diagnostics?["available"] as? Bool == true
        let active = diagnostics?["active"] as? Bool == true
        let selectedScene = diagnostics?["scene"] as? String
        if !available || sceneID != selectedScene { releaseInput() }
        sceneID = selectedScene
        containerView.isHidden = diagnostics == nil
        fly.isEnabled = available
        copy.isEnabled = active
        if !active { fly.state = .off }
        status.stringValue =
            captured
            ? "WASD move · Q/E down/up · Shift faster\nEsc releases input and keeps framing"
            : (fly.state == .on
                ? "Click the viewport to capture the mouse" : "Enable Fly Camera to explore the current view")
    }

    func simulationDidRestart() { releaseInput() }

    @objc private func toggleFly() {
        if fly.state == .on { apply(["action": "start"]) } else { releaseInput() }
        refresh()
    }

    @objc private func resetCamera() {
        releaseInput()
        apply(["action": "reset"])
        fly.state = .off
        refresh()
    }

    @objc private func copyPose() {
        guard
            let instruction = diagnosticSummary(
                from: saverView, selector: NSSelectorFromString("developmentCameraInstruction"))
        else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(instruction, forType: .string)
    }

    private func releaseInput() {
        keys.removeAll()
        apply(["action": "release"])
        guard captured else { return }
        captured = false
        saverView?.window?.acceptsMouseMovedEvents = priorMouseMovedEvents
        CGAssociateMouseAndMouseCursorPosition(1)
        NSCursor.unhide()
    }

    private func sendMovement(_ event: NSEvent) {
        func axis(_ positive: UInt16, _ negative: UInt16) -> Int {
            (keys.contains(positive) ? 1 : 0) - (keys.contains(negative) ? 1 : 0)
        }
        apply([
            "action": "input", "right": axis(2, 0), "vertical": axis(14, 12),
            "forward": axis(13, 1), "fast": event.modifierFlags.contains(.shift),
        ])
    }

    private func handle(_ event: NSEvent) -> NSEvent? {
        guard let view = saverView, event.window === view.window else { return event }
        if event.type == .leftMouseDown {
            let point = view.convert(event.locationInWindow, from: nil)
            if captured { releaseInput(); return event }
            guard fly.state == .on, fly.isEnabled, view.bounds.contains(point), view.window?.isKeyWindow == true else {
                return event
            }
            apply(["action": "start"])
            view.window?.makeFirstResponder(view)
            guard CGAssociateMouseAndMouseCursorPosition(0) == .success else { return event }
            captured = true
            priorMouseMovedEvents = view.window?.acceptsMouseMovedEvents ?? false
            view.window?.acceptsMouseMovedEvents = true
            NSCursor.hide()
            refresh()
            return nil
        }
        guard captured else { return event }
        if event.type == .mouseMoved || event.type == .leftMouseDragged {
            apply(["action": "look", "dx": event.deltaX, "dy": event.deltaY])
            return nil
        }
        if event.type == .flagsChanged { sendMovement(event); return event }
        guard event.type == .keyDown || event.type == .keyUp else { return event }
        if event.keyCode == 53 {
            releaseInput()
            refresh()
            return nil
        }
        if !event.modifierFlags.intersection([.command, .control, .option]).isEmpty {
            releaseInput()
            return event
        }
        guard [UInt16(0), 1, 2, 12, 13, 14].contains(event.keyCode) else { return event }
        if event.type == .keyDown { keys.insert(event.keyCode) } else { keys.remove(event.keyCode) }
        sendMovement(event)
        return nil
    }
}
