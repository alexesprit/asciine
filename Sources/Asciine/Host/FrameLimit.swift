import Foundation

package struct FrameLimit: RawRepresentable, Equatable {
    package let rawValue: Int

    package static let fps30 = FrameLimit(rawValue: 30)!
    static let fps60 = FrameLimit(rawValue: 60)!
    package static let unlimited = FrameLimit(rawValue: 0)!
    static let presets = [fps30, fps60, unlimited]

    package init?(rawValue: Int) {
        guard rawValue >= 0 else { return nil }
        self.rawValue = rawValue
    }

    package init?(argument: String) {
        if argument.lowercased() == "unlimited" {
            self = .unlimited
        } else {
            guard let fps = Int(argument), fps > 0 else { return nil }
            self.init(rawValue: fps)
        }
    }

    package var title: String { self == .unlimited ? "Unlimited" : String(rawValue) }
    package var timerInterval: TimeInterval { 1 / Double(self == .unlimited ? 30 : rawValue) }
}
