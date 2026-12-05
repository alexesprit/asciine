import Foundation

typealias HUDCounter<Value> = (label: String, value: Value)

struct SceneStatus {
    struct Field {
        let label: String
        let value: Float
        let precision: Int
        let unit: String
    }

    let fields: [Field]

    var text: String {
        fields.map { "\($0.label) " + String(format: "%.*f", $0.precision, $0.value) + $0.unit }
            .joined(separator: "   ")
    }
}

struct RenderHUD {
    var showStatus = true
    var performance: [String] = []

    func showsStatus(for scene: RenderScene) -> Bool {
        showStatus && scene.rows > 24 && scene.cols > 60
    }

    func layout<Value>(for scene: RenderScene, counter: HUDCounter<Value>?) -> HUDLayout<Value> {
        guard scene.rows > 24, scene.cols > 60 else { return HUDLayout() }
        let fields = showStatus ? scene.status?.text ?? "" : ""
        let counter = showStatus ? counter : nil
        let hasStatus = !fields.isEmpty || counter != nil
        return HUDLayout(
            fields: fields, counter: counter,
            performance: performance.prefix(scene.rows - (hasStatus ? 4 : 2)))
    }
}

struct HUDLayout<Value> {
    var fields = ""
    var counter: HUDCounter<Value>?
    var performance: ArraySlice<String> = []

    private var hasStatus: Bool { !fields.isEmpty || counter != nil }
    var height: Int {
        performance.isEmpty ? (hasStatus ? 1 : 0) : performance.count + (hasStatus ? 2 : 0)
    }

    // The GPU appends the digits in its shader after staging the prefix.
    func writeLines(formatCount: (Value) -> String, write: (String, Int) -> Void) {
        if hasStatus {
            var line = fields
            if let counter {
                if !line.isEmpty { line += "   " }
                line += counter.label + " " + formatCount(counter.value)
            }
            write(line, 0)
        }
        for (i, line) in performance.enumerated() { write(line, i + (hasStatus ? 2 : 0)) }
    }
}
