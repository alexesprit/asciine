// Runs the built .saver the way the system does, but in a window:
//
//   asciine-host build/Asciine.saver              a window to look at
//   asciine-host build/Asciine.saver --frames 60  no window: draw 60 frames, report, exit
//   asciine-host ... --preview                      as the small preview in System Settings
//   asciine-host ... --options                      the Options sheet on its own, as System Settings shows it

import AppKit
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
var requiredBackend: String?
var requiredTechnique: String?
var layoutPath: String?
var preview = false
var options = false
var size = NSSize(width: 1080, height: 680)

var args = Array(CommandLine.arguments.dropFirst())
while !args.isEmpty {
    let a = args.removeFirst()
    switch a {
    case "--fps-trial":
        fpsBackend = args.isEmpty ? "" : args.removeFirst()
    case "--require-backend":
        requiredBackend = args.isEmpty ? "" : args.removeFirst()
    case "--require-technique":
        requiredTechnique = args.isEmpty ? "" : args.removeFirst()
    case "--frames": frames = Int(args.isEmpty ? "" : args.removeFirst()) ?? 0
    case "--preview":
        preview = true
        size = NSSize(width: 320, height: 200)
    case "--layout": layoutPath = args.isEmpty ? "" : args.removeFirst()
    case "--options": options = true
    default: path = a
    }
}

guard let bundle = Bundle(path: path), bundle.load(),
    let cls = bundle.principalClass as? ScreenSaverView.Type
else {
    FileHandle.standardError.write("cannot load \(path)\n".data(using: .utf8)!)
    exit(1)
}

let hidden = frames > 0 || fpsBackend != nil
let app = NSApplication.shared
app.setActivationPolicy(hidden ? .prohibited : .regular)

let virtualLayout = try layoutPath.map { try DisplayLayout(file: URL(fileURLWithPath: $0)) }
if let layout = virtualLayout {
    let ratio = min(1000 / layout.bounds.width, 680 / layout.bounds.height, 1)
    size = CGSize(width: layout.bounds.width * ratio, height: layout.bounds.height * ratio)
}
let rect = NSRect(origin: .zero, size: size)
guard let view = cls.init(frame: rect, isPreview: preview) else {
    FileHandle.standardError.write("the view refused to start\n".data(using: .utf8)!)
    exit(1)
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
if !hidden {
    let selector = NSSelectorFromString("cyclePreviewGlyphStyle")
    NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
        guard event.window === window, !event.isARepeat, event.charactersIgnoringModifiers == "g",
            event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty
        else { return event }
        for saver in views where saver.responds(to: selector) { _ = saver.perform(selector) }
        return nil
    }
}

final class Closer: NSObject, NSWindowDelegate {
    func windowWillClose(_ notification: Notification) { NSApp.terminate(nil) }
}
let closer = Closer()
window.delegate = closer

if options {
    // the saver's window stays out of sight; the sheet hangs off a plain one
    guard view.hasConfigureSheet, let sheet = view.configureSheet else {
        FileHandle.standardError.write("no configure sheet\n".data(using: .utf8)!)
        exit(1)
    }
    window.contentView = NSView(frame: rect)
    window.setContentSize(NSSize(width: 480, height: 300))
    window.center()
    window.makeKeyAndOrderFront(nil)
    app.activate(ignoringOtherApps: true)
    window.beginSheet(sheet) { _ in NSApp.terminate(nil) }
    app.run()
}

if hidden {
    window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
    window.orderBack(nil)
} else {
    window.center()
    window.makeKeyAndOrderFront(nil)
    app.activate(ignoringOtherApps: true)
}

// startAnimation sets up the view's own timer; all that is left to do is watch
if let fpsBackend { try runFPSTrial(view: view, window: window, backend: fpsBackend) }
views.forEach { $0.startAnimation() }
let began = Date()
let timer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { _ in
    guard frames > 0 else { return }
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
        exit(shown >= frames && agrees ? 0 : 1)
    }
}
RunLoop.main.add(timer, forMode: .common)
app.run()
