import Foundation

package enum OceanDriveClock: Equatable {
    case local, fixed(Int), cycle

    package init?(argument: String) {
        switch argument {
        case "local": self = .local
        case "cycle": self = .cycle
        default:
            let parts = argument.split(separator: ":", omittingEmptySubsequences: false)
            guard parts.count == 2, parts.allSatisfy({ $0.count == 2 && $0.allSatisfy { $0.isASCII && $0.isNumber } }),
                let h = Int(parts[0]), h < 24, let m = Int(parts[1]), m < 60
            else { return nil }
            self = .fixed(3600 * h + 60 * m)
        }
    }

    func seconds(at simulation: Double, now: () -> Date = Date.init, calendar: Calendar = .autoupdatingCurrent)
        -> Double
    {
        switch self {
        case .local:
            let parts = calendar.dateComponents([.hour, .minute, .second], from: now())
            return Double((parts.hour ?? 0) * 3600 + (parts.minute ?? 0) * 60 + (parts.second ?? 0))
        case .fixed(let seconds): return Double(seconds)
        case .cycle: return (simulation * 720).truncatingRemainder(dividingBy: 86400)
        }
    }
}
