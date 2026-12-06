#if SWIFT_PACKAGE
import AsciineEngine
#endif

import AppKit
import CoreGraphics
import IOKit.ps

private let settingsID = "com.apple.systempreferences"
private let engineID = "com.apple.ScreenSaver.Engine"

struct Display: Equatable {
    let id: UInt32
    let name: String
    let online, asleep, mirrored, builtIn: Bool
    let uuid: String?
    let x, y, scale, refreshHz: Double
    let width, height: Int

    var values: [String: Any] {
        [
            "id": id, "name": name, "online": online, "asleep": asleep, "mirrored": mirrored,
            "builtIn": builtIn, "uuid": uuid as Any? ?? NSNull(),
            "x": x, "y": y, "scale": scale, "width": width, "height": height, "refreshHz": refreshHz,
        ]
    }

    init?(_ screen: NSScreen) {
        guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
            return nil
        }
        id = number.uint32Value
        name = screen.localizedName
        online = CGDisplayIsOnline(id) != 0
        asleep = CGDisplayIsAsleep(id) != 0
        mirrored = CGDisplayIsInMirrorSet(id) != 0
        builtIn = CGDisplayIsBuiltin(id) != 0
        uuid = CGDisplayCreateUUIDFromDisplayID(id).map { displayUUID in
            CFUUIDCreateString(nil, displayUUID.takeRetainedValue()) as String
        }
        x = Double(screen.frame.minX)
        y = Double(screen.frame.minY)
        scale = Double(screen.backingScaleFactor)
        width = Int((Double(screen.frame.width) * scale).rounded())
        height = Int((Double(screen.frame.height) * scale).rounded())
        refreshHz = CGDisplayCopyDisplayMode(id)?.refreshRate ?? 0
    }
}

func benchmarkReefs(for displays: [Display]) throws -> [BenchmarkReef] {
    let uuids = displays.compactMap(\.uuid)
    guard Set(uuids).count == displays.count else {
        throw BenchmarkError("Expected unique display hardware UUIDs.")
    }
    let ordered = displays.sorted { lhs, rhs in
        if lhs.builtIn != rhs.builtIn { return lhs.builtIn }
        return lhs.uuid! < rhs.uuid!
    }
    return ordered.enumerated().map { index, display in
        BenchmarkReef(
            displayID: display.id, displayUUID: display.uuid!, displayName: display.name,
            width: display.width, height: display.height,
            seed: 0xA51C_0000 + UInt32(index + 1))
    }
}

struct Session {
    let settingsOpen, saverActive, loginwindowFrontmost, screenLocked, canDismiss: Bool
    let saverWindows: Int
    let powerSource: String
    let lowPowerMode: Bool
    let thermal: String
    let displays: [Display]

    init() {
        // Pump AppKit's run loop so NSWorkspace and NSScreen receive state changes during sampling.
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.001))
        settingsOpen = !NSRunningApplication.runningApplications(withBundleIdentifier: settingsID).isEmpty
        let engine = NSRunningApplication.runningApplications(withBundleIdentifier: engineID)
        loginwindowFrontmost = NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.loginwindow"
        let windows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] ?? []
        saverWindows =
            windows.filter {
                $0[kCGWindowOwnerName as String] as? String == "loginwindow"
                    && [2003, 2004].contains($0[kCGWindowLayer as String] as? Int ?? 0)
            }.count
        saverActive = !engine.isEmpty || (loginwindowFrontmost && saverWindows > 0)
        let console = CGSessionCopyCurrentDictionary() as? [String: Any] ?? [:]
        screenLocked = console["CGSSessionScreenIsLocked"] as? Bool ?? false
        canDismiss = CGPreflightPostEventAccess()
        let process = ProcessInfo.processInfo
        lowPowerMode = process.isLowPowerModeEnabled
        if let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
            let source = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue()
        {
            powerSource = source as String
        } else {
            powerSource = "Unavailable"
        }
        switch process.thermalState {
        case .nominal: thermal = "nominal"
        case .fair: thermal = "fair"
        case .serious: thermal = "serious"
        case .critical: thermal = "critical"
        @unknown default: thermal = "unavailable"
        }
        displays = NSScreen.screens.compactMap(Display.init).sorted { $0.id < $1.id }
    }

    var values: [String: Any] {
        [
            "settingsOpen": settingsOpen, "saverActive": saverActive, "saverWindows": saverWindows,
            "loginwindowFrontmost": loginwindowFrontmost, "screenLocked": screenLocked,
            "canDismiss": canDismiss, "thermal_state": thermal, "power_source": powerSource,
            "low_power_mode": lowPowerMode, "displays": displays.map(\.values), "time": Date().timeIntervalSince1970,
        ]
    }

    func verify(displays expected: [Display], active: Bool) throws {
        guard displays == expected else { throw BenchmarkError("The display configuration changed.") }
        guard !settingsOpen else { throw BenchmarkError("System Settings was open during the run.") }
        guard saverActive == active, active || (!loginwindowFrontmost && !screenLocked) else {
            throw BenchmarkError("The console is no longer in the requested desktop/saver state.")
        }
    }
}

func displayBrightness() -> [String: Double] {
    guard
        let (raw, status) = try? commandOutput(
            ["/usr/sbin/ioreg", "-r", "-k", "IODisplayParameters", "-a"],
            mergeErrors: true), status == 0,
        let plist = try? PropertyListSerialization.propertyList(from: Data(raw.utf8), options: [], format: nil)
    else { return [:] }
    var readings: [String: Double] = [:]
    func visit(_ objects: [[String: Any]]) {
        for object in objects {
            if let entry = object["IORegistryEntryID"] as? NSNumber,
                let parameters = object["IODisplayParameters"] as? [String: Any],
                let brightness = parameters["brightness"] as? [String: Any],
                let value = brightness["value"] as? NSNumber
            {
                readings[entry.stringValue] = value.doubleValue
            }
            visit(object["IORegistryEntryChildren"] as? [[String: Any]] ?? [])
        }
    }
    visit(plist as? [[String: Any]] ?? [])
    return readings
}

struct BenchmarkConditions {
    let initial: Session
    let powerSettings: String
    let brightness: [String: Double]

    func verify(_ state: Session, active: Bool, checkSettings: Bool = false) throws {
        try state.verify(displays: initial.displays, active: active)
        guard state.powerSource == initial.powerSource, state.lowPowerMode == initial.lowPowerMode else {
            throw BenchmarkError("The power source or Low Power Mode changed.")
        }
        if checkSettings {
            guard try capture(["/usr/bin/pmset", "-g", "custom"]) == powerSettings,
                displayBrightness() == brightness
            else {
                throw BenchmarkError("The readable display brightness or macOS power settings changed.")
            }
        }
    }
}

func quitSettings() throws {
    for app in NSRunningApplication.runningApplications(withBundleIdentifier: settingsID) { _ = app.terminate() }
    try waitUntil("System Settings did not quit.") { !Session().settingsOpen }
}

func dismiss() throws {
    let state = Session()
    // A running native saver can set the session lock flag before dismissal.
    if state.saverActive {
        guard state.canDismiss, let source = CGEventSource(stateID: .hidSystemState),
            let down = CGEvent(keyboardEventSource: source, virtualKey: 53, keyDown: true),
            let up = CGEvent(keyboardEventSource: source, virtualKey: 53, keyDown: false)
        else {
            throw BenchmarkError("This terminal cannot post the native saver dismissal event.")
        }
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
    }
    do {
        try waitUntil("Could not return to the desktop after posting the saver dismissal event.", interruptible: false)
        {
            let state = Session()
            return !state.saverActive && !state.screenLocked && !state.loginwindowFrontmost
        }
    } catch {
        if Session().screenLocked {
            let status = readScreenLockStatus()
            throw BenchmarkError(
                "The console stayed locked after the dismissal event. Unlock it before retrying. macOS reports: \(status)."
            )
        }
        throw error
    }
}

func readScreenLockStatus() -> String {
    guard
        let (output, status) = try? commandOutput(
            ["/usr/sbin/sysadminctl", "-screenLock", "status"],
            mergeErrors: true),
        status == 0, let range = output.range(of: "screenLock ")
    else { return "screen-lock policy unavailable" }
    return output[range.lowerBound...].trimmingCharacters(in: .whitespacesAndNewlines)
}

func verifyScreenLock(_ status: String, minimumDelay: Double) throws {
    if status == "screenLock delay is immediate"
        || matches(#"^screenLock delay is (\d+) seconds?$"#, in: status).first
            .flatMap({ Double($0[1]) }).map({ $0 < minimumDelay }) == true
    {
        throw BenchmarkError(
            "macOS reports: \(status). For the benchmark, set a five-minute password grace period or turn off the requirement, then verify the setting with sysadminctl -screenLock status."
        )
    }
}

func snapshot(_ directory: URL, _ phase: String) throws -> Session {
    let state = Session()
    try saveJSON(state.values, to: directory.appendingPathComponent("\(phase).json"))
    try write(
        capture(["/usr/bin/pmset", "-g", "batt"]),
        to: directory.appendingPathComponent("\(phase)-pmset.txt"))
    return state
}
