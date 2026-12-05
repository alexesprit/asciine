import AppKit

/// AppKit supplies oriented desktop rectangles including menu bars and docks.
final class ScreenLayout {
    static let current = ScreenLayout()
    private(set) var ids: [CGDirectDisplayID: String] = [:]
    private(set) var layout: DisplayLayout?

    private init() {
        refresh()
        NotificationCenter.default.addObserver(
            self, selector: #selector(refresh), name: NSApplication.didChangeScreenParametersNotification, object: nil)
    }

    private static func identifier(_ screen: NSScreen) -> String? {
        guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
            let uuid = CGDisplayCreateUUIDFromDisplayID(number.uint32Value)?.takeRetainedValue()
        else { return nil }
        return CFUUIDCreateString(nil, uuid) as String
    }

    @objc private func refresh() {
        ids.removeAll(keepingCapacity: true)
        let screens = NSScreen.screens
        let regions = screens.compactMap { screen -> DisplayRegion? in
            guard let id = Self.identifier(screen),
                let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
            else { return nil }
            let raw = number.uint32Value
            ids[raw] = id
            let hz = CGDisplayCopyDisplayMode(raw)?.refreshRate ?? 0
            return DisplayRegion(
                id: id, frame: screen.frame, pixels: screen.convertRectToBacking(screen.frame).size,
                scale: screen.backingScaleFactor, rotation: Int(CGDisplayRotation(raw)),
                millimeters: CGDisplayScreenSize(raw), refreshHz: hz > 0 ? hz : nil)
        }
        layout = regions.count == screens.count ? try? DisplayLayout(regions) : nil
    }
}
