import Foundation

/// Headless, deterministic room-lighting simulation for Ocean Drive hotel and skyline windows.
/// Each window holds its random roll for 55–182 seconds. Civil-time occupancy can change its state between rolls.
struct OceanDriveWindows {
    struct Frame {
        let revision: UInt64
        let words: [UInt32]

        func isLit(_ index: Int) -> Bool {
            words[index / 32] & (1 << (index % 32)) != 0
        }
    }

    private let keys: [UInt32]
    private let indices: [UInt32: Int]
    private let seed: UInt64
    private var step: UInt32?
    private var occupancy: Float?
    private var frame = Frame(revision: 0, words: [1])

    init(keys: Set<UInt32>, seed: UInt64) {
        self.seed = seed
        self.keys = keys.filter { $0 != 0 }.sorted()
        indices = Dictionary(uniqueKeysWithValues: self.keys.enumerated().map { ($1, $0 + 1) })
    }

    func index(for key: UInt32) -> Int { indices[key, default: 0] }

    mutating func sample(time: Float, occupancy: Float) -> Frame {
        let step = Self.timeStep(time)
        guard self.step != step || self.occupancy != occupancy else { return frame }
        self.step = step
        self.occupancy = occupancy
        var words = [UInt32](repeating: 0, count: keys.count / 32 + 1)
        words[0] = 1  // Key zero is a synthetic, always-lit window.
        for (offset, key) in keys.enumerated() where Self.isLit(key: key, seed: seed, time: time, occupancy: occupancy)
        {
            let index = offset + 1
            words[index / 32] |= 1 << (index % 32)
        }
        if words != frame.words { frame = Frame(revision: frame.revision &+ 1, words: words) }
        return frame
    }

    static let skylineFlag: UInt32 = 1 << 31
    static let minPeriod: UInt32 = 55
    static let periodMask: UInt32 = 127
    static let biasWeight: Float = 0.45
    static let rollWeight: Float = 0.55
    static let hotelRate: Float = 0.62
    static let skylineRate: Float = 0.46

    private static func hash(_ x: UInt32) -> UInt32 {
        var v = x &* 0x9E37_79B1
        v ^= v >> 16
        v = v &* 0x85EB_CA6B
        v ^= v >> 13
        return v
    }

    /// Quantized integer simulation second used to detect when any window state may have changed.
    static func timeStep(_ time: Float) -> UInt32 {
        UInt32(max(0, floor(time)))
    }

    /// Encode the placed room ordinal without hashing it. Zero is reserved for synthetic windows.
    static func key(index: Int, isSkyline: Bool = false) -> UInt32 {
        let id = UInt32(index + 1)
        return isSkyline ? id | skylineFlag : id
    }

    /// Returns whether the window identified by `key` is lit at `time` (seconds) and `occupancy` (0...1).
    /// A zero key represents an always-lit synthetic window.
    static func isLit(key: UInt32, seed: UInt64, time: Float, occupancy: Float) -> Bool {
        guard key != 0 else { return true }
        let isSkyline = (key & skylineFlag) != 0
        let index = (key & ~skylineFlag) - 1
        let mixed = UInt32(truncatingIfNeeded: seed ^ (seed >> 32)) ^ index &* 0x9E37_79B1
        let id = hash(mixed)
        let h = hash(id)
        let period: UInt32 = minPeriod + (h & periodMask)
        let phase: UInt32 = ((h >> 7) & 255) % period
        let epoch = (timeStep(time) + phase) / period
        let bias = Float((h >> 15) & 0xFF) / 255
        let roll = Float(hash(id ^ (epoch &* 0x27D4_EB2D)) & 0xFF) / 255
        let threshold = biasWeight * bias + rollWeight * roll
        let rate = occupancy * (isSkyline ? skylineRate : hotelRate)
        return threshold < rate
    }
}
