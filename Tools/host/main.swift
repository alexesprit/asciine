// Runs the built .saver in a standalone host process:
//
//   asciine-host build/Asciine.saver                   interactive development app (default: --env development)
//   asciine-host build/Asciine.saver --frames 60       hidden smoke test (default: isolated ephemeral settings)
//   asciine-host ... --preview                         thumbnail preview diagnostic (default: isolated ephemeral settings)
//   asciine-host ... --layout LAYOUT.json              virtual multi-display diagnostic (default: isolated ephemeral settings)
//   asciine-host ... --options                         Options sheet diagnostic (default: isolated ephemeral settings)
//   asciine-host ... --env production|development      explicitly select persisted settings environment
//   asciine-host ... --settings PATH                   use an explicit settings plist file
//   asciine-host ... --fps-trial cpu|gpu               isolated FPS benchmark trial (requires CFFIXED_USER_HOME)

import AppKit
import ObjectiveC.runtime
import ScreenSaver

if CommandLine.arguments.dropFirst().first == "raytrace" {
    let tool = Bundle.main.executableURL!.deletingLastPathComponent().appendingPathComponent("asciine-render")
    let process = Process()
    process.executableURL = tool
    process.arguments = ["raytrace", "--window"] + CommandLine.arguments.dropFirst(2)
    do {
        try process.run()
        process.waitUntilExit()
        exit(process.terminationStatus)
    } catch {
        FileHandle.standardError.write(Data("Run make raytrace first. \(error.localizedDescription)\n".utf8))
        exit(2)
    }
}

var path = "build/Asciine.saver"
var frames = 0
var fpsBackend: String?
var fpsWarmup = 5
var fpsDuration = 12
var requiredBackend: String?
var requiredTechnique: String?
var layoutPath: String?
var settingsEnv: String?
var settingsFile: String?
var preview = false
var options = false
var diagnostics = HostDiagnosticLaunch()
var size = NSSize(width: 1080, height: 680)

var ephemeralSettingsDirectory: URL?

func cleanupEphemeralSettings() {
    guard let directory = ephemeralSettingsDirectory else { return }
    ephemeralSettingsDirectory = nil
    try? FileManager.default.removeItem(at: directory)
}

func hostExit(_ code: Int32) -> Never {
    cleanupEphemeralSettings()
    exit(code)
}

func hostFail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    hostExit(1)
}

func hostUsage() -> String {
    """
    Usage:
      asciine-host [SAVER_BUNDLE] [--env production|development | --settings PATH]
                   [--time-of-day local|cycle|HH:MM] [--rain-mode off|on|dynamic]
                   [--weather-preset clear|partly-cloudy|hazy|overcast|light-rain|heavy-rain|post-rain]
                   [--weather-speed N] [--moon-phase 0..1] [--moon-angle DEG]
      asciine-host [SAVER_BUNDLE] [--frames N] [--require-backend cpu|gpu] [--require-technique rasterization|path-tracing]
      asciine-host [SAVER_BUNDLE] [--preview | --options | --layout LAYOUT.json | --fps-trial cpu|gpu]
      asciine-host raytrace [RAYTRACE_OPTIONS...]

    Settings defaults:
      Interactive development app:  development settings (override with --env or --settings)
      Automated & diagnostic modes: isolated ephemeral settings (--frames, --preview, --layout, --options)
      --fps-trial:                  isolated home via CFFIXED_USER_HOME (rejects --env and --settings)
    """
}

var args = Array(CommandLine.arguments.dropFirst())
if args.contains("--help") || args.contains("-h") {
    print(hostUsage())
    exit(0)
}
while !args.isEmpty {
    let a = args.removeFirst()
    func requireValue(_ option: String) -> String {
        guard !args.isEmpty else { hostFail("Missing value for \(option)") }
        return args.removeFirst()
    }
    switch a {
    case "--fps-trial":
        fpsBackend = requireValue(a)
    case "--fps-warmup":
        guard let value = Int(requireValue(a)), (1...60).contains(value) else {
            hostFail("Expected --fps-warmup in 1...60 seconds")
        }
        fpsWarmup = value
    case "--fps-duration":
        guard let value = Int(requireValue(a)), (1...300).contains(value) else {
            hostFail("Expected --fps-duration in 1...300 seconds")
        }
        fpsDuration = value
    case "--require-backend":
        requiredBackend = requireValue(a)
    case "--require-technique":
        requiredTechnique = requireValue(a)
    case "--frames":
        guard let count = Int(requireValue(a)), count > 0 else {
            hostFail("Expected a positive integer for --frames")
        }
        frames = count
    case "--preview":
        preview = true
        size = NSSize(width: 320, height: 200)
    case "--layout":
        layoutPath = requireValue(a)
    case "--env":
        guard settingsEnv == nil else { hostFail("Repeated option --env") }
        let value = requireValue(a)
        guard value == "production" || value == "development" else {
            hostFail("Expected --env production|development")
        }
        settingsEnv = value
    case "--settings":
        guard settingsFile == nil else { hostFail("Repeated option --settings") }
        let value = requireValue(a)
        guard !value.isEmpty else { hostFail("Expected a non-empty path for --settings") }
        settingsFile = value
    case "--options": options = true
    case "--time-of-day":
        guard let clock = SceneClock(argument: requireValue(a)) else {
            hostFail("Expected --time-of-day local|cycle|HH:MM")
        }
        diagnostics.timeOfDay = clock
    case "--rain-mode":
        diagnostics.rainMode = requireValue(a)
    case "--weather-preset":
        diagnostics.weatherPreset = requireValue(a)
    case "--weather-speed":
        guard let value = OceanDriveWeatherSpeed.validated(Float(requireValue(a))) else {
            hostFail("Expected --weather-speed in (0, 100].")
        }
        diagnostics.weatherSpeed = value
    case "--moon-phase":
        guard let value = Float(requireValue(a)), (0...1).contains(value) else {
            hostFail("Expected --moon-phase in 0...1")
        }
        diagnostics.moonPhase = value
    case "--moon-angle":
        guard let value = Float(requireValue(a)), value.isFinite else {
            hostFail("Expected degrees for --moon-angle")
        }
        diagnostics.moonAngleDegrees = value
    default:
        guard !a.hasPrefix("-") else { hostFail("Unknown option \(a)") }
        path = a
    }
}

if settingsEnv != nil && settingsFile != nil {
    hostFail("Use either --env or --settings, not both")
}
if fpsBackend != nil && (settingsEnv != nil || settingsFile != nil) {
    hostFail("--fps-trial manages its own isolated settings file")
}

let hidden = frames > 0 || fpsBackend != nil
let virtualLayout: DisplayLayout?
if let layoutPath {
    do {
        virtualLayout = try DisplayLayout(file: URL(fileURLWithPath: layoutPath))
    } catch {
        hostFail("Could not load layout \(layoutPath): \(error.localizedDescription)")
    }
} else {
    virtualLayout = nil
}
let interactiveDevelopmentMode = !hidden && !preview && !options && virtualLayout == nil

let fpsTrialHome: String?
if let fpsBackend {
    guard ["cpu", "gpu"].contains(fpsBackend),
        let home = ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"], !home.isEmpty,
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first,
        support.standardizedFileURL
            == URL(fileURLWithPath: home, isDirectory: true)
            .appendingPathComponent("Library/Application Support", isDirectory: true).standardizedFileURL
    else {
        hostFail("FPS trial requires an isolated CFFIXED_USER_HOME and CPU or GPU backend")
    }
    fpsTrialHome = home
} else {
    fpsTrialHome = nil
}

atexit { cleanupEphemeralSettings() }

let nonInteractive = frames > 0 && fpsBackend == nil && !options
if nonInteractive {
    // Observe transitions for the life of this subprocess, including between timer samples.
    for name in [
        NSApplication.didBecomeActiveNotification, NSWindow.didBecomeKeyNotification,
        NSWindow.didBecomeMainNotification,
    ] {
        _ = NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { notification in
            hostFail("Frame verification received unexpected AppKit notification \(notification.name.rawValue).")
        }
    }
}

guard let bundle = Bundle(path: path), bundle.load(),
    let cls = bundle.principalClass as? ScreenSaverView.Type
else {
    hostFail("cannot load \(path)")
}

typealias ConfigureSettingsContextIMP = @convention(c) (AnyClass, Selector, NSString, NSString?) -> ObjCBool
typealias ConfigureHostLifecycleIMP = @convention(c) (AnyClass, Selector, NSString) -> ObjCBool

func configureBundleSettingsContext(_ saverClass: AnyClass, mode: String, path: String?, required: Bool) {
    let selector = NSSelectorFromString("configureSettingsContext:path:")
    guard let method = class_getClassMethod(saverClass, selector) else {
        if required {
            hostFail("Bundle does not support explicit settings context configuration")
        }
        return
    }
    let imp = unsafeBitCast(method_getImplementation(method), to: ConfigureSettingsContextIMP.self)
    guard imp(saverClass, selector, mode as NSString, path as NSString?).boolValue else {
        hostFail("Could not configure settings context \(mode)\(path.map { " (\($0))" } ?? "")")
    }
}

func configureBundleHostLifecycle(_ saverClass: AnyClass, mode: String, required: Bool) {
    let selector = NSSelectorFromString("configureHostLifecycle:")
    guard let method = class_getClassMethod(saverClass, selector) else {
        if required {
            hostFail("Bundle does not support explicit host lifecycle configuration")
        }
        return
    }
    let imp = unsafeBitCast(method_getImplementation(method), to: ConfigureHostLifecycleIMP.self)
    guard imp(saverClass, selector, mode as NSString).boolValue else {
        hostFail("Could not configure host lifecycle \(mode)")
    }
}

configureBundleHostLifecycle(cls, mode: "standalone", required: fpsBackend == nil)

let effectiveEnvironmentLabel: String
if let fpsTrialHome {
    effectiveEnvironmentLabel = "FPS Trial"
    let trialSettings = URL(fileURLWithPath: fpsTrialHome, isDirectory: true)
        .appendingPathComponent("Library/Application Support/io.github.alexesprit.asciine/settings.plist").path
    // Allow pre-Stage-5 reference bundles that lack configureSettingsContext:path: to isolate via CFFIXED_USER_HOME.
    configureBundleSettingsContext(cls, mode: "custom", path: trialSettings, required: false)
} else if let settingsFile {
    effectiveEnvironmentLabel = "Custom"
    configureBundleSettingsContext(cls, mode: "custom", path: settingsFile, required: true)
} else if let settingsEnv {
    effectiveEnvironmentLabel = settingsEnv.capitalized
    configureBundleSettingsContext(cls, mode: settingsEnv, path: nil, required: true)
} else if interactiveDevelopmentMode {
    effectiveEnvironmentLabel = "Development"
    configureBundleSettingsContext(cls, mode: "development", path: nil, required: true)
} else {
    let tempDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("asciine-host-\(UUID().uuidString)", isDirectory: true)
    do {
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    } catch {
        hostFail("Could not create isolated settings directory: \(error.localizedDescription)")
    }
    ephemeralSettingsDirectory = tempDir
    effectiveEnvironmentLabel = "Ephemeral"
    let tempSettings = tempDir.appendingPathComponent("settings.plist").path
    configureBundleSettingsContext(cls, mode: "custom", path: tempSettings, required: true)
}

let app = NSApplication.shared
if nonInteractive {
    guard CGSessionCopyCurrentDictionary() != nil, !NSScreen.screens.isEmpty else {
        hostFail("Frame verification requires a graphical login session.")
    }
    if app.activationPolicy() != .prohibited { app.setActivationPolicy(.prohibited) }
    guard app.activationPolicy() == .prohibited else {
        hostFail("Could not prohibit activation for frame verification.")
    }
} else {
    app.setActivationPolicy(hidden ? .prohibited : .regular)
}

if interactiveDevelopmentMode {
    let initialRect = NSRect(origin: .zero, size: NSSize(width: 960, height: 640))
    guard let view = cls.init(frame: initialRect, isPreview: false) else {
        hostFail("the view refused to start")
    }
    typealias MakeDevelopmentSettingsViewIMP = @convention(c) (AnyObject, Selector) -> NSView
    let settingsSelector = NSSelectorFromString("makeDevelopmentSettingsView")
    let settingsView: NSView?
    if let method = class_getInstanceMethod(cls, settingsSelector) {
        let imp = unsafeBitCast(method_getImplementation(method), to: MakeDevelopmentSettingsViewIMP.self)
        settingsView = imp(view, settingsSelector)
    } else {
        settingsView = nil
    }
    let controller = DevelopmentWindowController(
        saverView: view,
        settingsView: settingsView,
        environmentLabel: effectiveEnvironmentLabel,
        initialDiagnostics: diagnostics)
    app.delegate = controller
    controller.showAndStart()
    withExtendedLifetime(controller) { app.run() }
    hostExit(0)
}
if let layout = virtualLayout {
    let ratio = min(1000 / layout.bounds.width, 680 / layout.bounds.height, 1)
    size = CGSize(width: layout.bounds.width * ratio, height: layout.bounds.height * ratio)
}
let rect = NSRect(origin: .zero, size: size)
guard let view = cls.init(frame: rect, isPreview: preview) else {
    hostFail("the view refused to start")
}

let window = NSWindow(
    contentRect: rect, styleMask: [.titled, .closable, .resizable, .miniaturizable],
    backing: .buffered, defer: false)
window.title = bundle.infoDictionary?["CFBundleName"] as? String ?? "Screen Saver"
var views = [view]
if let layout = virtualLayout, let path = layoutPath {
    let container = NSView(frame: rect)
    container.wantsLayer = true
    container.layer?.backgroundColor = NSColor.darkGray.cgColor
    window.contentView = container
    for (index, display) in layout.displays.enumerated() {
        let saver = index == 0 ? view : cls.init(frame: rect, isPreview: false)!
        let selector = NSSelectorFromString("configureVirtualLayout:displayID:")
        guard saver.responds(to: selector) else { fatalError("Bundle lacks virtual display support") }
        _ = saver.perform(selector, with: path, with: display.id)
        let scale = rect.width / layout.bounds.width
        saver.frame = CGRect(
            x: (display.frame.minX - layout.bounds.minX) * scale,
            y: (display.frame.minY - layout.bounds.minY) * scale,
            width: display.frame.width * scale, height: display.frame.height * scale)
        container.addSubview(saver)
        if index > 0 { views.append(saver) }
    }
    window.styleMask.remove(.resizable)
} else {
    window.contentView = view
}
window.isReleasedWhenClosed = false
if !hidden && !options {
    let selector = NSSelectorFromString("cyclePreviewGlyphStyle")
    NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
        guard event.window === window, !event.isARepeat, event.charactersIgnoringModifiers == "g",
            event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty
        else { return event }
        for saver in views where saver.responds(to: selector) { _ = saver.perform(selector) }
        return nil
    }
}

final class Closer: NSObject, NSWindowDelegate, NSApplicationDelegate {
    func windowWillClose(_ notification: Notification) { NSApp.terminate(nil) }
    func applicationWillTerminate(_ notification: Notification) { cleanupEphemeralSettings() }
}
let closer = Closer()
window.delegate = closer
app.delegate = closer

if options {
    // the saver's window stays out of sight; the sheet hangs off a plain one
    guard view.hasConfigureSheet, let sheet = view.configureSheet else {
        hostFail("no configure sheet")
    }
    window.contentView = NSView(frame: rect)
    window.setContentSize(NSSize(width: 480, height: 300))
    window.center()
    window.makeKeyAndOrderFront(nil)
    app.activate(ignoringOtherApps: true)
    window.beginSheet(sheet) { _ in NSApp.terminate(nil) }
    app.run()
}

if fpsBackend != nil {
    window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
    window.orderBack(nil)
} else if !hidden {
    window.center()
    window.makeKeyAndOrderFront(nil)
    app.activate(ignoringOtherApps: true)
}

// startAnimation sets up the view's own timer; all that is left to do is watch
if let fpsBackend {
    try runFPSTrial(view: view, window: window, backend: fpsBackend, warmup: fpsWarmup, duration: fpsDuration)
}
views.forEach { $0.startAnimation() }
views.forEach { diagnostics.apply(to: $0) }
let began = Date()
let timer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { _ in
    guard frames > 0 else { return }
    if nonInteractive {
        guard app.activationPolicy() == .prohibited, !app.isActive,
            app.keyWindow == nil, app.mainWindow == nil,
            app.windows.allSatisfy({ !$0.isVisible && !$0.isKeyWindow && !$0.isMainWindow }),
            !window.acceptsMouseMovedEvents
        else { hostFail("Frame verification unexpectedly presented or focused an AppKit window.") }
    }
    let shown = views.map { ($0.value(forKey: "framesDrawn") as? Int) ?? -1 }.min() ?? -1
    let waited = Date().timeIntervalSince(began)
    if shown >= frames || waited > 10 {
        func matches(_ key: String, _ expected: String?) -> Bool {
            guard let expected else { return true }
            return views.allSatisfy { saver in
                saver.responds(to: NSSelectorFromString(key)) && saver.value(forKey: key) as? String == expected
            }
        }
        let agrees = matches("renderedBackend", requiredBackend) && matches("renderedTechnique", requiredTechnique)
        for saver in views where saver.responds(to: NSSelectorFromString("renderSetupFailure")) {
            if let reason = saver.value(forKey: "renderSetupFailure") as? String {
                FileHandle.standardError.write(Data(("Path tracing setup failed. " + reason + "\n").utf8))
            }
        }
        views.forEach { $0.stopAnimation() }
        if !agrees {
            FileHandle.standardError.write(Data("Packaged view did not render the required configuration.\n".utf8))
        }
        let sheet = view.hasConfigureSheet && view.configureSheet != nil
        print(
            String(
                format: "%d frames reached the layer in %.1f s; configure sheet: %@", shown, waited,
                sheet ? "yes" : "no"))
        if nonInteractive {
            guard app.windows.allSatisfy({ !$0.isVisible }) else {
                hostFail("Reading the configure sheet presented an AppKit window.")
            }
            print("AppKit inactive; windows unordered and without focus.")
        }
        hostExit(shown >= frames && agrees ? 0 : 1)
    }
}
RunLoop.main.add(timer, forMode: .common)
app.run()
