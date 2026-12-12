import AppKit
import ObjectiveC.runtime
import ScreenSaver

private final class FlippedClipView: NSView {
    override var isFlipped: Bool { true }
}

package final class DevelopmentWindowController: NSObject, NSWindowDelegate, NSApplicationDelegate, NSToolbarDelegate {
    private static let sidebarWidth: CGFloat = 300
    private static let restartToolbarID = NSToolbarItem.Identifier("asciine.dev.restart")
    private static let sidebarToolbarID = NSToolbarItem.Identifier("asciine.dev.sidebar")

    package let window: NSWindow
    private let saverView: ScreenSaverView
    private let settingsView: NSView?
    private let playback: DevelopmentPlaybackSection
    private let diagnosticSections: [DevelopmentDiagnosticSection]
    private var diagnosticTimer: Timer?
    private let sidebarContainer: NSVisualEffectView
    private let sidebarWidthConstraint: NSLayoutConstraint
    private let separator: NSBox
    private let separatorWidthConstraint: NSLayoutConstraint
    private let terminateOnClose: Bool
    private var sidebarVisible = true
    private var appHidden = false
    private var isClosing = false
    private weak var toggleSidebarMenuItem: NSMenuItem?

    package var isSidebarVisible: Bool { sidebarVisible }

    package init(
        saverView: ScreenSaverView,
        settingsView: NSView?,
        environmentLabel: String,
        terminateOnClose: Bool = true,
        initialDiagnostics: HostDiagnosticLaunch = HostDiagnosticLaunch()
    ) {
        self.saverView = saverView
        self.settingsView = settingsView
        self.terminateOnClose = terminateOnClose
        let playback = DevelopmentPlaybackSection(saverView: saverView)
        self.playback = playback
        diagnosticSections = [
            playback,
            DevelopmentCameraSection(saverView: saverView),
            DevelopmentMaterialsSection(saverView: saverView),
            DevelopmentLightingSection(saverView: saverView),
            CivilTimeDiagnosticsSection(
                saverView: saverView, initial: initialDiagnostics.timeOfDay, sidebarWidth: Self.sidebarWidth),
            AquariumDiagnosticsSection(saverView: saverView, sidebarWidth: Self.sidebarWidth),
            OceanDiagnosticsSection(saverView: saverView, initial: initialDiagnostics, sidebarWidth: Self.sidebarWidth),
            RenderInspectorSection(saverView: saverView),
            HDRDiagnosticsSection(saverView: saverView),
        ]
        initialDiagnostics.apply(to: saverView)
        let targetScreen =
            NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) }
            ?? NSScreen.main
            ?? NSScreen.screens.first
        let initialFrame = targetScreen?.visibleFrame ?? NSRect(x: 100, y: 100, width: 1280, height: 800)

        window = NSWindow(
            contentRect: initialFrame,
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered,
            defer: false,
            screen: targetScreen)
        window.title = "Asciine — Development"
        window.subtitle = "\(environmentLabel) settings"
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.fullScreenPrimary]
        window.minSize = NSSize(width: 860, height: 500)

        sidebarContainer = NSVisualEffectView()
        sidebarContainer.material = .sidebar
        sidebarContainer.blendingMode = .withinWindow
        sidebarContainer.state = .followsWindowActiveState
        sidebarContainer.wantsLayer = true
        sidebarContainer.layer?.masksToBounds = true
        sidebarContainer.translatesAutoresizingMaskIntoConstraints = false

        separator = NSBox(frame: NSRect(x: 0, y: 0, width: 1, height: 100))
        separator.boxType = .separator
        separator.translatesAutoresizingMaskIntoConstraints = false

        sidebarWidthConstraint = sidebarContainer.widthAnchor.constraint(equalToConstant: Self.sidebarWidth)
        separatorWidthConstraint = separator.widthAnchor.constraint(equalToConstant: 1)
        super.init()

        window.delegate = self
        setupContent(settingsView: settingsView, environmentLabel: environmentLabel)
        setupToolbar()
        setupMenuBar()
        window.setFrame(initialFrame, display: true)
    }

    private func setupContent(settingsView: NSView?, environmentLabel: String) {
        let root = NSView(frame: window.contentLayoutRect)
        root.autoresizingMask = [.width, .height]

        saverView.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(saverView)
        root.addSubview(separator)
        root.addSubview(sidebarContainer)

        let headerBadge = NSTextField(labelWithString: "DEVELOPMENT")
        headerBadge.font = .systemFont(ofSize: 11, weight: .semibold)
        headerBadge.textColor = .controlAccentColor

        let noteText =
            environmentLabel == "Production"
            ? "Running the local working-tree saver with production settings shared with the installed system screensaver."
            : "Running the local working-tree saver with \(environmentLabel.lowercased()) settings, isolated from the installed system screensaver."
        let headerNote = NSTextField(wrappingLabelWithString: noteText)
        headerNote.font = .systemFont(ofSize: 11)
        headerNote.textColor = .secondaryLabelColor
        headerNote.preferredMaxLayoutWidth = Self.sidebarWidth - 32

        let headerStack = NSStackView(views: [headerBadge, headerNote])
        headerStack.orientation = .vertical
        headerStack.alignment = .leading
        headerStack.spacing = 4
        headerStack.edgeInsets = NSEdgeInsets(top: 16, left: 16, bottom: 12, right: 16)

        let topRule = NSBox()
        topRule.boxType = .separator

        let restartButton = NSButton(title: "Restart Simulation", target: self, action: #selector(restartSimulation))
        restartButton.bezelStyle = .rounded

        let fullScreenButton = NSButton(title: "Full Screen", target: self, action: #selector(toggleFullScreen))
        fullScreenButton.bezelStyle = .rounded

        let hideSidebarButton = NSButton(title: "Hide Sidebar", target: self, action: #selector(toggleSidebar))
        hideSidebarButton.bezelStyle = .rounded

        let actionsStack = NSStackView(views: [restartButton, fullScreenButton, hideSidebarButton])
        actionsStack.orientation = .vertical
        actionsStack.alignment = .leading
        actionsStack.spacing = 8
        actionsStack.edgeInsets = NSEdgeInsets(top: 12, left: 16, bottom: 16, right: 16)

        let bottomRule = NSBox()
        bottomRule.boxType = .separator

        var sidebarItems: [NSView] = [headerStack, topRule]
        if let settingsView {
            sidebarItems.append(settingsView)
        }
        let diagnosticViews = diagnosticSections.map(\.containerView)
        sidebarItems.append(contentsOf: diagnosticViews)
        sidebarItems.append(contentsOf: [bottomRule, actionsStack])

        let sidebarStack = NSStackView(views: sidebarItems)
        sidebarStack.orientation = .vertical
        sidebarStack.alignment = .leading
        sidebarStack.spacing = 0
        sidebarStack.translatesAutoresizingMaskIntoConstraints = false

        let documentView = FlippedClipView()
        documentView.translatesAutoresizingMaskIntoConstraints = false
        documentView.addSubview(sidebarStack)

        let scrollView = NSScrollView()
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.documentView = documentView
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        sidebarContainer.addSubview(scrollView)

        NSLayoutConstraint.activate([
            saverView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            saverView.topAnchor.constraint(equalTo: root.topAnchor),
            saverView.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            saverView.widthAnchor.constraint(greaterThanOrEqualToConstant: 540),

            separator.leadingAnchor.constraint(equalTo: saverView.trailingAnchor),
            separator.topAnchor.constraint(equalTo: root.topAnchor),
            separator.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            separatorWidthConstraint,

            sidebarContainer.leadingAnchor.constraint(equalTo: separator.trailingAnchor),
            sidebarContainer.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            sidebarContainer.topAnchor.constraint(equalTo: root.topAnchor),
            sidebarContainer.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            sidebarWidthConstraint,

            // Keep scrollView at fixed sidebarWidth clipped by sidebarContainer so collapsing to 0 never conflicts.
            scrollView.leadingAnchor.constraint(equalTo: sidebarContainer.leadingAnchor),
            scrollView.widthAnchor.constraint(equalToConstant: Self.sidebarWidth),
            scrollView.topAnchor.constraint(equalTo: sidebarContainer.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: sidebarContainer.bottomAnchor),

            documentView.widthAnchor.constraint(equalTo: scrollView.contentView.widthAnchor),
            sidebarStack.leadingAnchor.constraint(equalTo: documentView.leadingAnchor),
            sidebarStack.trailingAnchor.constraint(equalTo: documentView.trailingAnchor),
            sidebarStack.topAnchor.constraint(equalTo: documentView.topAnchor),
            sidebarStack.bottomAnchor.constraint(equalTo: documentView.bottomAnchor),
            topRule.widthAnchor.constraint(equalTo: sidebarStack.widthAnchor),
            bottomRule.widthAnchor.constraint(equalTo: sidebarStack.widthAnchor),
        ])
        NSLayoutConstraint.activate(
            diagnosticViews.filter { $0 !== playback.containerView }
                .map { $0.widthAnchor.constraint(equalTo: sidebarStack.widthAnchor) })

        window.contentView = root
    }

    private func setupToolbar() {
        let toolbar = NSToolbar(identifier: "AsciineDevelopmentToolbar")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        window.toolbar = toolbar
        window.toolbarStyle = .unifiedCompact
    }

    private func setupMenuBar() {
        let mainMenu = NSMenu()

        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(
            withTitle: "Hide Asciine Dev", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(.separator())
        appMenu.addItem(
            withTitle: "Quit Asciine Dev", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        mainMenu.addItem(appItem)

        let viewItem = NSMenuItem()
        let viewMenu = NSMenu(title: "View")
        let sidebarItem = NSMenuItem(
            title: "Hide Settings Sidebar", action: #selector(toggleSidebar), keyEquivalent: "s")
        sidebarItem.keyEquivalentModifierMask = [.command, .option]
        sidebarItem.target = self
        viewMenu.addItem(sidebarItem)
        toggleSidebarMenuItem = sidebarItem

        let pauseItem = NSMenuItem(
            title: "Pause / Resume Simulation", action: #selector(togglePause), keyEquivalent: " ")
        pauseItem.keyEquivalentModifierMask = []
        pauseItem.target = self
        viewMenu.addItem(pauseItem)

        let restartItem = NSMenuItem(
            title: "Restart Simulation", action: #selector(restartSimulation), keyEquivalent: "r")
        restartItem.target = self
        viewMenu.addItem(restartItem)

        let glyphItem = NSMenuItem(
            title: "Cycle Glyph Style", action: #selector(cycleGlyphStyle), keyEquivalent: "g")
        glyphItem.keyEquivalentModifierMask = []
        glyphItem.target = self
        viewMenu.addItem(glyphItem)

        viewMenu.addItem(.separator())
        let fullScreenItem = NSMenuItem(
            title: "Enter Full Screen", action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "f")
        fullScreenItem.keyEquivalentModifierMask = [.command, .control]
        viewMenu.addItem(fullScreenItem)
        viewItem.submenu = viewMenu
        mainMenu.addItem(viewItem)

        let windowItem = NSMenuItem()
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(
            withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        windowMenu.addItem(.separator())
        windowMenu.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowItem.submenu = windowMenu
        mainMenu.addItem(windowItem)

        NSApp.mainMenu = mainMenu
        NSApp.windowsMenu = windowMenu
    }

    deinit {
        diagnosticTimer?.invalidate()
    }

    private func refreshDiagnostics() {
        diagnosticSections.forEach { $0.refresh() }
    }

    package func showAndStart() {
        if diagnosticTimer == nil {
            let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshDiagnostics() }
            }
            RunLoop.main.add(timer, forMode: .common)
            diagnosticTimer = timer
        }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        syncAnimationState()
        DispatchQueue.main.async { [weak self] in
            self?.syncAnimationState()
        }
    }

    private func syncAnimationState() {
        let shouldRun =
            !isClosing && !appHidden && !window.isMiniaturized && window.isVisible
            && window.occlusionState.contains(.visible)
        if shouldRun {
            if !saverView.isAnimating {
                saverView.startAnimation()
            }
        } else if saverView.isAnimating {
            saverView.stopAnimation()
        }
    }

    @objc package func toggleSidebar() {
        sidebarVisible.toggle()
        sidebarContainer.isHidden = !sidebarVisible
        separator.isHidden = !sidebarVisible
        separatorWidthConstraint.constant = sidebarVisible ? 1 : 0
        sidebarWidthConstraint.constant = sidebarVisible ? Self.sidebarWidth : 0
        toggleSidebarMenuItem?.title = sidebarVisible ? "Hide Settings Sidebar" : "Show Settings Sidebar"
        window.contentView?.layoutSubtreeIfNeeded()
    }

    @objc package func togglePause() {
        playback.togglePause()
    }

    @objc package func restartSimulation() {
        let selector = NSSelectorFromString("restartSimulation")
        if saverView.responds(to: selector) {
            _ = saverView.perform(selector)
        }
        diagnosticSections.forEach { $0.simulationDidRestart() }
        refreshDiagnostics()
    }

    @objc package func cycleGlyphStyle() {
        let selector = NSSelectorFromString("cycleGlyphStyle")
        if let settingsView, settingsView.responds(to: selector) {
            _ = settingsView.perform(selector)
        }
    }

    @objc private func toggleFullScreen() {
        window.toggleFullScreen(nil)
    }

    // MARK: - NSToolbarDelegate

    package func toolbarAllowedItemIdentifiers(_: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.flexibleSpace, Self.restartToolbarID, Self.sidebarToolbarID]
    }

    package func toolbarDefaultItemIdentifiers(_: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.flexibleSpace, Self.restartToolbarID, Self.sidebarToolbarID]
    }

    package func toolbar(
        _: NSToolbar, itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier, willBeInsertedIntoToolbar _: Bool
    ) -> NSToolbarItem? {
        switch itemIdentifier {
        case Self.restartToolbarID:
            let item = NSToolbarItem(itemIdentifier: itemIdentifier)
            item.label = "Restart"
            item.toolTip = "Restart Simulation (⌘R)"
            item.image = NSImage(systemSymbolName: "arrow.counterclockwise", accessibilityDescription: "Restart")
            item.target = self
            item.action = #selector(restartSimulation)
            return item
        case Self.sidebarToolbarID:
            let item = NSToolbarItem(itemIdentifier: itemIdentifier)
            item.label = "Inspector"
            item.toolTip = "Show or Hide Settings Sidebar (⌥⌘S)"
            item.image = NSImage(systemSymbolName: "sidebar.right", accessibilityDescription: "Toggle Settings Sidebar")
            item.target = self
            item.action = #selector(toggleSidebar)
            return item
        default:
            return nil
        }
    }

    // MARK: - NSWindowDelegate & NSApplicationDelegate

    package func windowDidMiniaturize(_: Notification) { syncAnimationState() }

    package func windowDidDeminiaturize(_: Notification) { syncAnimationState() }

    package func windowDidChangeOcclusionState(_: Notification) { syncAnimationState() }

    package func windowDidEnterFullScreen(_: Notification) {
        window.contentView?.layoutSubtreeIfNeeded()
        syncAnimationState()
    }

    package func windowDidExitFullScreen(_: Notification) {
        window.contentView?.layoutSubtreeIfNeeded()
        syncAnimationState()
    }

    package func windowWillClose(_: Notification) {
        isClosing = true
        diagnosticTimer?.invalidate()
        diagnosticTimer = nil
        if saverView.isAnimating { saverView.stopAnimation() }
        if terminateOnClose { NSApp.terminate(nil) }
    }

    package func applicationDidHide(_: Notification) {
        appHidden = true
        syncAnimationState()
    }

    package func applicationDidUnhide(_: Notification) {
        appHidden = false
        syncAnimationState()
    }

    package func applicationWillTerminate(_: Notification) {
        isClosing = true
        diagnosticTimer?.invalidate()
        diagnosticTimer = nil
        if saverView.isAnimating { saverView.stopAnimation() }
    }
}
