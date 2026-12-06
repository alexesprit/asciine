#if ASCIINE_ENERGY_BENCHMARK || SWIFT_PACKAGE
import Foundation

package struct BenchmarkReef {
    package let displayID: UInt32
    let displayUUID: String
    let displayName: String
    package let width, height: Int
    package let seed: UInt32

    package var values: [String: Any] {
        // Older benchmark artifacts read this workload label from the binding.
        [
            "displayID": displayID, "displayUUID": displayUUID, "displayName": displayName,
            "width": width, "height": height, "preset": "blue", "seed": seed,
        ]
    }

    package init(
        displayID: UInt32, displayUUID: String, displayName: String, width: Int, height: Int,
        seed: UInt32
    ) {
        self.displayID = displayID
        self.displayUUID = displayUUID
        self.displayName = displayName
        self.width = width
        self.height = height
        self.seed = seed
    }

    package init?(_ values: [String: Any]) {
        guard let displayID = values["displayID"] as? UInt32,
            let displayUUID = values["displayUUID"] as? String,
            let displayName = values["displayName"] as? String,
            let width = values["width"] as? Int, let height = values["height"] as? Int,
            let seed = values["seed"] as? UInt32, seed > 0
        else { return nil }
        self.init(
            displayID: displayID, displayUUID: displayUUID, displayName: displayName,
            width: width, height: height, seed: seed)
    }

    static func match(_ reefs: [Self], displayID: UInt32?, width: Int, height: Int) -> Self? {
        if let displayID {
            return reefs.first { $0.displayID == displayID }
        }
        // Some native saver windows have no NSScreen. Match only unambiguous backing sizes.
        let candidates = reefs.filter { $0.width == width && $0.height == height }
        return candidates.count == 1 ? candidates.first : nil
    }
}
#endif
