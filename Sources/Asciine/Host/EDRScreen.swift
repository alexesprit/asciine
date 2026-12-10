import AppKit

/// Per-display EDR capabilities, queried from an `NSScreen`. Kept separate from
/// shared scene state so each view decides its own HDR presentation.
struct EDRScreenInfo {
    /// Current EDR headroom on the display (>1 only when a rendering context has
    /// enabled EDR and the display supports it).
    let current: Float
    /// The display's maximum EDR headroom when enabled.
    let potential: Float
    /// Reference-rendering headroom (0 when the display does not support it).
    let reference: Float

    static func query(_ screen: NSScreen?) -> EDRScreenInfo {
        guard let screen else { return EDRScreenInfo(current: 1, potential: 1, reference: 0) }
        return EDRScreenInfo(
            current: Float(screen.maximumExtendedDynamicRangeColorComponentValue),
            potential: Float(screen.maximumPotentialExtendedDynamicRangeColorComponentValue),
            reference: Float(screen.maximumReferenceExtendedDynamicRangeColorComponentValue))
    }

    /// EDR is usable when the display can express values above reference white.
    var supportsEDR: Bool { potential > 1.001 }
}
