import Foundation

package struct DiagnosticError: LocalizedError, Equatable {
    package let message: String

    package init(_ message: String) {
        self.message = message
    }

    package var errorDescription: String? { message }
}

package struct Float4: Equatable {
    package let x: Double
    package let y: Double
    package let z: Double
    package let w: Double

    package init(_ x: Double, _ y: Double, _ z: Double, _ w: Double) {
        self.x = x
        self.y = y
        self.z = z
        self.w = w
    }

    var isNonNegativeFinite: Bool {
        x.isFinite && x >= 0 && y.isFinite && y >= 0 && z.isFinite && z >= 0 && w.isFinite && w >= 0
    }
}

package struct HistoryStats: Equatable {
    package let age: Double
    package let effectivePaths: Double
    package let variance: Double
    package let priorWeight: Double

    package init(age: Double, effectivePaths: Double, variance: Double, priorWeight: Double) {
        self.age = age
        self.effectivePaths = effectivePaths
        self.variance = variance
        self.priorWeight = priorWeight
    }

    var isNonNegativeFinite: Bool {
        age.isFinite && age >= 0 && effectivePaths.isFinite && effectivePaths >= 0
            && variance.isFinite && variance >= 0 && priorWeight.isFinite && priorWeight >= 0
    }
}

package enum TemporalOutcome: Int, CaseIterable, Hashable {
    case accepted = 0
    case partial = 1
    case rejected = 2
}

package struct TemporalEvent: Hashable {
    package let reason: Int
    package let outcome: TemporalOutcome?

    package init(reason: Int, outcome: TemporalOutcome?) {
        self.reason = reason
        self.outcome = outcome
    }
}

package struct TemporalEventDescriptor {
    package let reason: Int
    package let label: String
    package let color: String
}

package struct TemporalLayers: Equatable {
    package let fresh: [Float4]
    package let radiance: [Float4]
    package let stats: [HistoryStats]
    package let events: [TemporalEvent]
}

package struct TemporalFrame: Equatable {
    package let tags: [UInt32]
    package let glyphs: [UInt8]
    package let luminance: [Double]

    package init(tags: [UInt32], glyphs: [UInt8], luminance: [Double]) {
        self.tags = tags
        self.glyphs = glyphs
        self.luminance = luminance
    }
}

package struct TemporalCaptureMetadata: Codable, Equatable {
    package let version: Int
    package let cols: Int
    package let rows: Int
    package let width: Int
    package let height: Int
    package let frame: Int
    package let samples: UInt32
    package let temporal: String
    package let freshOnly: Bool
    package let scene: String
    package let sceneSeed: UInt32
    package let traceSeed: UInt32
    package let device: String
    package let arguments: [String]
    package let planes: [String]
    package let composite: String
    package let camera: [Double]
}

package enum TemporalPlanes {
    package static let volume = "volume-radiance.f32"
    package static let base: [String: Int] = [
        "normal-depth.f32": 16,
        "tags.u32": 4,
        "cells.rgba8": 4,
        "attributes.f32": 16,
        "effects.f32": 16,
        "material-slots.u32": 4,
        "raw-attributes.f32": 16,
    ]

    package static let temporal: [String: Int] = [
        "fresh-radiance.f32": 16,
        "temporal-radiance.f32": 16,
        "temporal-stats.f32": 16,
        "temporal-events.u32": 4,
    ]

    package static let events: [TemporalEventDescriptor] = [
        TemporalEventDescriptor(reason: 0, label: "Accepted", color: "#238447"),
        TemporalEventDescriptor(reason: 1, label: "Reset or bootstrap", color: "#77798a"),
        TemporalEventDescriptor(reason: 2, label: "Camera cut", color: "#b484ea"),
        TemporalEventDescriptor(reason: 3, label: "Global lighting", color: "#01aab6"),
        TemporalEventDescriptor(reason: 4, label: "Offscreen or clipped", color: "#326ece"),
        TemporalEventDescriptor(reason: 5, label: "Identity or material", color: "#db383a"),
        TemporalEventDescriptor(reason: 6, label: "Depth", color: "#e68716"),
        TemporalEventDescriptor(reason: 7, label: "Normal", color: "#f0cc30"),
        TemporalEventDescriptor(reason: 8, label: "Local RGB lighting", color: "#15d6ef"),
        TemporalEventDescriptor(reason: 9, label: "Shadow blocker", color: "#ec55ab"),
        TemporalEventDescriptor(reason: 11, label: "No eligible prior surface", color: "#a58a5f"),
        TemporalEventDescriptor(reason: 12, label: "Dielectric transport", color: "#42c7bb"),
    ]

    package static let eventsByReason: [Int: TemporalEventDescriptor] = Dictionary(
        uniqueKeysWithValues: events.map { ($0.reason, $0) })

    package static let noSurface = 11

    package static func decodeEvent(_ word: UInt32) throws -> TemporalEvent {
        let reason = Int(word & 255)
        let outcomeRaw = Int(word >> 8)
        if Int(word) == noSurface {
            return TemporalEvent(reason: reason, outcome: nil)
        }
        let valid =
            (reason == 0 && outcomeRaw == 0)
            || ((reason == 8 || reason == 9) && outcomeRaw == 1)
            || (eventsByReason[reason] != nil && reason != 0 && reason != 9 && outcomeRaw == 2)
        guard valid, let outcome = TemporalOutcome(rawValue: outcomeRaw) else {
            throw DiagnosticError(String(format: "Unrecognized temporal event 0x%x", word))
        }
        return TemporalEvent(reason: reason, outcome: outcome)
    }

    package static func countEvents(_ events: [TemporalEvent]) -> [TemporalEvent: Int] {
        var counts: [TemporalEvent: Int] = [:]
        for event in events where event.outcome != nil {
            counts[event, default: 0] += 1
        }
        return counts
    }
}

package struct TemporalCapture {
    package let folder: URL
    package let meta: TemporalCaptureMetadata
    package let cells: Int
    package let planes: [String: Int]

    package init(folder: URL) throws {
        self.folder = folder
        let manifestData = try Data(contentsOf: folder.appendingPathComponent("capture.json"))
        let rawVersion =
            (try? JSONSerialization.jsonObject(with: manifestData) as? [String: Any])?["version"] as? NSNumber
        guard let rawVersion, CFGetTypeID(rawVersion) != CFBooleanGetTypeID(), rawVersion.intValue == 1 else {
            throw DiagnosticError("Unsupported raytrace capture version in \(folder.path)")
        }
        let decoded: TemporalCaptureMetadata
        do {
            decoded = try JSONDecoder().decode(TemporalCaptureMetadata.self, from: manifestData)
        } catch {
            throw DiagnosticError("Invalid raytrace capture manifest in \(folder.path)")
        }

        guard decoded.version == 1,
            decoded.temporal == "off" || decoded.temporal == "bounded",
            (1...8192).contains(decoded.cols),
            (1...8192).contains(decoded.rows),
            (1...Int(Int32.max)).contains(decoded.width),
            (1...Int(Int32.max)).contains(decoded.height),
            (0...Int(Int32.max)).contains(decoded.frame),
            decoded.samples >= 1,
            !decoded.scene.isEmpty,
            !decoded.device.isEmpty,
            !decoded.composite.isEmpty,
            decoded.arguments.count >= 2, decoded.arguments[1] == "raytrace",
            decoded.camera.count == 17, decoded.camera.allSatisfy(\.isFinite),
            !decoded.freshOnly || decoded.temporal == "bounded",
            decoded.temporal != "bounded" || [1, 2, 4].contains(decoded.samples)
        else {
            throw DiagnosticError("Invalid raytrace capture manifest in \(folder.path)")
        }

        var expectedPlanes: [String: Int] =
            decoded.temporal == "off"
            ? TemporalPlanes.base
            : TemporalPlanes.base.merging(TemporalPlanes.temporal) { _, rhs in rhs }
        if decoded.planes.contains(TemporalPlanes.volume) { expectedPlanes[TemporalPlanes.volume] = 16 }

        guard decoded.planes.sorted() == expectedPlanes.keys.sorted() else {
            throw DiagnosticError("Incompatible raytrace plane list in \(folder.path)")
        }

        let cellCount = decoded.cols * decoded.rows
        let fileManager = FileManager.default
        for (name, stride) in expectedPlanes {
            let fileURL = folder.appendingPathComponent(name)
            let attrs = try fileManager.attributesOfItem(atPath: fileURL.path)
            let size = (attrs[.size] as? NSNumber)?.intValue ?? -1
            guard size == cellCount * stride else {
                throw DiagnosticError("Incorrect size for \(fileURL.path)")
            }
        }

        self.cells = cellCount
        self.planes = expectedPlanes
        self.meta = decoded
    }

    package func rawPlane(_ name: String) throws -> Data {
        guard let stride = planes[name] else {
            throw DiagnosticError("Unknown plane \(name) in \(folder.path)")
        }
        let fileURL = folder.appendingPathComponent(name)
        let data = try Data(contentsOf: fileURL)
        guard data.count == cells * stride else {
            throw DiagnosticError("Incorrect size for \(fileURL.path)")
        }
        return data
    }

    package func u32Plane(_ name: String) throws -> [UInt32] {
        let data = try rawPlane(name)
        return Self.unpackU32(data, count: cells)
    }

    package func float4Plane(_ name: String) throws -> [Float4] {
        let data = try rawPlane(name)
        return Self.unpackFloat4(data, count: cells)
    }

    package func frame() throws -> TemporalFrame {
        let tags = try u32Plane("tags.u32")
        let glyphs = Self.unpackGlyphs(try rawPlane("cells.rgba8"), count: cells)
        let luminance = try float4Plane("raw-attributes.f32").map { pixel -> Double in
            let y = pixel.w * (0.2126 * pixel.x + 0.7152 * pixel.y + 0.0722 * pixel.z)
            guard y.isFinite && y >= 0 else {
                throw DiagnosticError("Invalid linear luminance in \(folder.path)")
            }
            return y
        }
        return TemporalFrame(tags: tags, glyphs: glyphs, luminance: luminance)
    }

    package func events() throws -> [TemporalEvent] {
        try u32Plane("temporal-events.u32").map(TemporalPlanes.decodeEvent)
    }

    package func temporalLayers() throws -> TemporalLayers {
        guard meta.temporal == "bounded" else {
            throw DiagnosticError("Bounded temporal diagnostics required in \(folder.path)")
        }
        let fresh = try float4Plane("fresh-radiance.f32")
        let radiance = try float4Plane("temporal-radiance.f32")
        let stats = try float4Plane("temporal-stats.f32").map {
            HistoryStats(age: $0.x, effectivePaths: $0.y, variance: $0.z, priorWeight: $0.w)
        }
        let decodedEvents = try events()
        for index in 0..<cells {
            let incoming = fresh[index]
            let output = radiance[index]
            let stat = stats[index]
            let tracedFlag = decodedEvents[index].outcome != nil ? 1.0 : 0.0
            guard incoming.isNonNegativeFinite, output.isNonNegativeFinite, stat.isNonNegativeFinite,
                incoming.w == output.w, incoming.w == tracedFlag, stat.priorWeight <= 1
            else {
                throw DiagnosticError("Invalid temporal diagnostics in \(folder.path)")
            }
        }
        return TemporalLayers(fresh: fresh, radiance: radiance, stats: stats, events: decodedEvents)
    }

    static func unpackGlyphs(_ data: Data, count: Int) -> [UInt8] {
        (0..<count).map { data[$0 * 4 + 3] }
    }

    static func unpackU32(_ data: Data, count: Int) -> [UInt32] {
        data.withUnsafeBytes { bytes in
            (0..<count).map { UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: $0 * 4, as: UInt32.self)) }
        }
    }

    static func unpackFloat4(_ data: Data, count: Int) -> [Float4] {
        data.withUnsafeBytes { bytes in
            (0..<count).map { index in
                let base = index * 16
                func readFloat(_ offset: Int) -> Double {
                    let bits = UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
                    return Double(Float(bitPattern: bits))
                }
                return Float4(readFloat(base), readFloat(base + 4), readFloat(base + 8), readFloat(base + 12))
            }
        }
    }
}
