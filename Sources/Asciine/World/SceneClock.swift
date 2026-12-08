import Foundation

package enum SceneClock: Equatable {
    case local, fixed(Int), cycle

    private static let daySeconds = 86_400.0
    private static let cycleRate = daySeconds / 120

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

    package var argument: String {
        switch self {
        case .local: return "local"
        case .cycle: return "cycle"
        case .fixed(let seconds): return String(format: "%02d:%02d", seconds / 3600, seconds / 60 % 60)
        }
    }

    func seconds(
        at simulation: Double, now: () -> Date = Date.init, calendar: Calendar = .autoupdatingCurrent,
        fractionalLocalTime: Bool = false
    ) -> Double {
        switch self {
        case .local:
            let date = now()
            let parts = calendar.dateComponents([.hour, .minute, .second], from: date)
            let seconds = Double((parts.hour ?? 0) * 3600 + (parts.minute ?? 0) * 60 + (parts.second ?? 0))
            guard fractionalLocalTime else { return seconds }
            let continuous = date.timeIntervalSinceReferenceDate
            return seconds + (continuous - floor(continuous))
        case .fixed(let seconds): return Double(seconds)
        case .cycle: return (simulation * Self.cycleRate).truncatingRemainder(dividingBy: Self.daySeconds)
        }
    }
}

extension SceneClock {
    /// The caller supplies its timeline and chooses when to read the local clock.
    struct Progress {
        private(set) var mode: SceneClock
        private(set) var civilSeconds: Double
        private(set) var frozen = false
        private(set) var speed: Float = 1
        private let fractionalLocalTime: Bool
        private var cycleAnchor: (simulation: Double, civil: Double)?

        init(_ mode: SceneClock, now: () -> Date, fractionalLocalTime: Bool = false) {
            self.mode = mode
            self.fractionalLocalTime = fractionalLocalTime
            civilSeconds = mode.seconds(at: 0, now: now, fractionalLocalTime: fractionalLocalTime)
        }

        mutating func select(_ mode: SceneClock, at simulation: Double, now: () -> Date) {
            self.mode = mode
            cycleAnchor = nil
            sample(at: simulation, refreshLocal: true, now: now)
            if mode == .cycle && (speed != 1 || frozen) {
                cycleAnchor = (simulation, civilSeconds)
            }
        }

        mutating func setFrozen(_ frozen: Bool, at simulation: Double, now: () -> Date) {
            guard frozen != self.frozen else { return }
            self.frozen = frozen
            if mode == .cycle { cycleAnchor = (simulation, civilSeconds) }
            sample(at: simulation, refreshLocal: true, now: now)
        }

        mutating func setSpeed(_ speed: Float, at simulation: Double) {
            guard speed != self.speed else { return }
            self.speed = speed
            if mode == .cycle { cycleAnchor = (simulation, civilSeconds) }
        }

        mutating func sample(at simulation: Double, refreshLocal: Bool, now: () -> Date) {
            switch mode {
            case .fixed(let seconds):
                civilSeconds = Double(seconds)
            case .cycle:
                civilSeconds = cycleSeconds(at: simulation)
            case .local where !frozen && refreshLocal:
                civilSeconds = mode.seconds(at: simulation, now: now, fractionalLocalTime: fractionalLocalTime)
            case .local:
                break
            }
        }

        func cycleSeconds(at simulation: Double) -> Double {
            if frozen { return civilSeconds }
            guard let cycleAnchor else { return mode.seconds(at: simulation) }
            let elapsed = (simulation - cycleAnchor.simulation) * SceneClock.cycleRate * Double(max(0, speed))
            return (cycleAnchor.civil + elapsed).truncatingRemainder(dividingBy: SceneClock.daySeconds)
        }

        var diagnosticText: String {
            let day = SceneClock.daySeconds
            let wrapped = (civilSeconds.truncatingRemainder(dividingBy: day) + day).truncatingRemainder(dividingBy: day)
            let minutes = Int(wrapped / 60)
            return String(format: "%02d:%02d", minutes / 60, minutes % 60)
        }
    }
}
