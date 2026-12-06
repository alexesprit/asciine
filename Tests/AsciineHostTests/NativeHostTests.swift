import AppKit
import Testing

@testable import AsciineEngine

@MainActor
@Suite(
    .serialized,
    .enabled(
        if: ProcessInfo.processInfo.environment["ASCIINE_RUN_HOST"] == "1", "Run make test-host to enable this suite"))
struct NativeHostTests {
    init() throws {
        try #require(CGSessionCopyCurrentDictionary() != nil, "A graphical macOS login session is required")
        try #require(!NSScreen.screens.isEmpty, "WindowServer must provide a screen")
        NSApplication.shared.setActivationPolicy(.prohibited)
    }

    @Test func realWindowHUDTruncatesDisplayNameAndKeepsNativeTextInside() throws {
        let bounds = CGRect(x: 0, y: 0, width: 520, height: 340)
        let window = NSWindow(contentRect: bounds, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let view = try #require(window.contentView)
        view.wantsLayer = true
        let prefix = "View 1  Display 1234567890 "
        let short = prefix + "Studio Display"
        let long = prefix + String(repeating: "External Display ", count: 8)
        let shortened = HUDOverlay.fittingLine(long, in: view.bounds)
        #expect(HUDOverlay.fittingLine(short, in: view.bounds) == short)
        #expect(shortened.hasPrefix(prefix + "External Display") && shortened.hasSuffix("…"))
        #expect(long.hasPrefix(String(shortened.dropLast())))
        let overlay = HUDOverlay()
        view.layer?.addSublayer(overlay.layer)
        overlay.update(HUDLayout(performance: [shortened]), backingScale: 2, bounds: view.bounds)
        let text = try #require(overlay.layer.sublayers?.first as? CATextLayer)
        let label = try #require(text.string as? NSAttributedString)
        #expect(overlay.layer.bounds.contains(text.frame))
        #expect(label.string == shortened)
        #expect(text.contentsScale == 2)
    }

    @Test func releasingLiveWorldInvalidatesItsRunLoopTimer() throws {
        let rect = CGRect(x: 0, y: 0, width: 320, height: 240)
        let display = DisplayRegion(id: "test", frame: rect, pixels: rect.size, scale: 1, rotation: 0)
        let world = SpheresWorld(layout: try DisplayLayout([display]))
        var live: LiveWorld? = LiveWorld(world)
        weak var observed: LiveWorld?
        observed = live
        // Observe the existing timer by type without exposing a mutable timer handle on LiveWorld.
        let timers = Mirror(reflecting: try #require(live)).children.compactMap { $0.value as? Timer }
        try #require(timers.count == 1)
        let timer = try #require(timers.first)
        #expect(timer.isValid)
        let deadline = ProcessInfo.processInfo.systemUptime + 2
        while world.tick == 0 && ProcessInfo.processInfo.systemUptime < deadline {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02))
        }
        try #require(live != nil && world.tick > 0)
        live = nil
        #expect(observed == nil)
        #expect(!timer.isValid)
        let stopped = world.tick
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.06))
        #expect(world.tick == stopped)
    }
}
