import CoreFoundation
import Foundation

package enum CellScale: Double, CaseIterable {
    case normal = 1
    case threeQuarters = 0.75
    case denser = 0.5
    case quarter = 0.25

    package init(saved: Any?, legacyDenser: Any?) {
        if let number = saved as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
            let scale = Self(rawValue: number.doubleValue)
        {
            self = scale
        } else {
            self = (legacyDenser as? Bool) == true ? .denser : .normal
        }
    }

    package var legacyDenser: Bool? {
        switch self {
        case .normal: false
        case .denser: true
        case .threeQuarters, .quarter: nil
        }
    }

    var percent: String { "\(Int(rawValue * 100))%" }

    var title: String {
        switch self {
        case .normal: "\(percent) (Normal)"
        case .denser: "\(percent) (Denser)"
        case .threeQuarters, .quarter: percent
        }
    }

    package static func commandLine(_ argument: String?, density: String?) throws -> Self? {
        let legacy: Self?
        switch density {
        case nil: legacy = nil
        case "normal": legacy = .normal
        case "denser": legacy = .denser
        default: throw ArgumentError.invalidDensity
        }
        guard let argument else { return legacy }
        guard let value = Double(argument), let selected = Self(rawValue: value) else {
            throw ArgumentError.invalidScale
        }
        if let legacy, selected != legacy { throw ArgumentError.conflictingScales }
        return selected
    }

    private enum ArgumentError: LocalizedError {
        case invalidScale, invalidDensity, conflictingScales

        var errorDescription: String? {
            switch self {
            case .invalidScale: "Expected --cell-scale 1|0.75|0.5|0.25."
            case .invalidDensity: "Expected --density normal|denser."
            case .conflictingScales: "--cell-scale conflicts with the legacy density option."
            }
        }
    }
}
