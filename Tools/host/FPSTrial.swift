import AppKit
import ScreenSaver

func runFPSTrial(view: ScreenSaverView, window: NSWindow, backend: String, warmup: Int, duration: Int) throws -> Never {
    let files = FileManager.default
    guard ["cpu", "gpu"].contains(backend),
        let home = ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"],
        let support = files.urls(for: .applicationSupportDirectory, in: .userDomainMask).first,
        support.standardizedFileURL
            == URL(fileURLWithPath: home, isDirectory: true)
            .appendingPathComponent("Library/Application Support", isDirectory: true).standardizedFileURL
    else { throw NSError(domain: "FPS trial requires an isolated home and CPU or GPU backend", code: 1) }

    let pixels = view.convertToBacking(view.bounds).size
    let display = window.screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
    let binding: [String: Any] = [
        "displayID": display?.uint32Value ?? CGMainDisplayID(), "displayUUID": "local", "displayName": "local",
        "width": Int(pixels.width), "height": Int(pixels.height), "preset": "blue", "seed": 7,
    ]
    let settings: [String: Any] = [
        "backend": backend, "cellScale": 0.5, "denser": true, "hud": true, "showPerformance": false, "frameLimit": 0,
        "benchmarkReefs": [binding], "timeOfDay": "12:00",
    ]
    let directory = support.appendingPathComponent("io.github.alexesprit.asciine")
    try files.createDirectory(at: directory, withIntermediateDirectories: true)
    let data = try PropertyListSerialization.data(fromPropertyList: settings, format: .binary, options: 0)
    try data.write(to: directory.appendingPathComponent("settings.plist"), options: .atomic)

    view.startAnimation()
    // Leave the same run loop and Unlimited frame scheduler active throughout both windows.
    DispatchQueue.main.asyncAfter(deadline: .now() + Double(warmup)) {
        let first = view.value(forKey: "framesDrawn") as? Int ?? 0
        guard first > 0 else { exit(1) }
        let wallStart = Date().timeIntervalSince1970
        let start = ProcessInfo.processInfo.systemUptime
        DispatchQueue.main.asyncAfter(deadline: .now() + Double(duration)) {
            let elapsed = ProcessInfo.processInfo.systemUptime - start
            let wallEnd = Date().timeIntervalSince1970
            let frames = (view.value(forKey: "framesDrawn") as? Int ?? 0) - first
            guard frames > 0 else { exit(1) }
            // Keep rendering briefly so telemetry can close the bucket containing wallEnd.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.1) {
                view.stopAnimation()
                print("\(frames) \(elapsed) \(wallStart) \(wallEnd)")
                exit(0)
            }
        }
    }
    NSApp.run()
    exit(1)
}
