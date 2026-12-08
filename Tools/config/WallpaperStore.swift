import AsciineCLI
import AsciineEngine
import Foundation

enum WallpaperStore {
    static var defaultStoreURL: URL {
        files.homeDirectoryForCurrentUser.appendingPathComponent(
            "Library/Application Support/com.apple.wallpaper/Store/Index.plist")
    }

    static func status(storeURL: URL = defaultStoreURL) throws -> [String] {
        let store = try readStore(storeURL)
        var lines: [String] = []
        if let allDisplays = store["AllSpacesAndDisplays"] as? [String: Any] {
            lines.append(contentsOf: formatEntries(label: "all displays", entry: allDisplays))
        }
        for (groupKey, prefix) in [("Displays", "display"), ("Spaces", "space")] {
            guard let group = store[groupKey] as? [String: Any] else { continue }
            for key in group.keys.sorted() {
                guard let entry = group[key] as? [String: Any] else { continue }
                lines.append(contentsOf: formatEntries(label: "\(prefix) \(key.prefix(12))", entry: entry))
            }
        }
        return lines
    }

    static func use(saverPath: String, storeURL: URL = defaultStoreURL, now: Date = Date()) throws {
        var isDirectory = ObjCBool(false)
        guard files.fileExists(atPath: saverPath, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw CommandError("no screen saver at \(saverPath)")
        }
        let resolvedSaver = URL(fileURLWithPath: saverPath).standardizedFileURL.resolvingSymlinksInPath().path
        let originalData = try Data(contentsOf: storeURL)
        let originalAttributes = try? files.attributesOfItem(atPath: storeURL.path)
        let originalPermissions = originalAttributes?[.posixPermissions] as? NSNumber

        let backupURL = URL(fileURLWithPath: storeURL.path + ".asciine-backup")
        try SettingsStore.atomicWrite(originalData, to: backupURL, permissions: originalPermissions)
        if let modDate = originalAttributes?[.modificationDate] as? Date {
            try? files.setAttributes([.modificationDate: modDate], ofItemAtPath: backupURL.path)
        }

        var store = try parseStore(originalData, path: storeURL)
        let urlString = URL(fileURLWithPath: resolvedSaver, isDirectory: false).absoluteString
        let configData = try PropertyListSerialization.data(
            fromPropertyList: ["module": ["relative": urlString]], format: .binary, options: 0)

        for key in ["AllSpacesAndDisplays", "SystemDefault"] {
            if let entry = store[key] as? [String: Any] {
                store[key] = try setIdle(entry, config: configData, now: now)
            }
        }
        for key in ["Displays", "Spaces"] {
            guard var group = store[key] as? [String: Any] else { continue }
            for (entryKey, raw) in group {
                guard let entry = raw as? [String: Any] else { continue }
                let isLinked = entry["Type"] as? String == "linked" && entry["Linked"] != nil
                if entry["Idle"] != nil || isLinked {
                    group[entryKey] = try setIdle(entry, config: configData, now: now)
                }
            }
            store[key] = group
        }

        let updatedData = try PropertyListSerialization.data(fromPropertyList: store, format: .binary, options: 0)
        try SettingsStore.atomicWrite(updatedData, to: storeURL, permissions: originalPermissions)
    }

    private static func readStore(_ url: URL) throws -> [String: Any] {
        try parseStore(Data(contentsOf: url), path: url)
    }

    private static func parseStore(_ data: Data, path: URL) throws -> [String: Any] {
        let plist = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
        guard let dictionary = plist as? [String: Any] else {
            throw CommandError("Expected a property list dictionary: \(path.path)")
        }
        return dictionary
    }

    private static func formatEntries(label: String, entry: [String: Any]) -> [String] {
        var resolved = entry
        if resolved["Type"] as? String == "linked" {
            let linked = resolved["Linked"]
            resolved = [:]
            if let linked {
                resolved["Desktop"] = linked
                resolved["Idle"] = linked
            }
        }
        var lines: [String] = []
        for (kind, displayKind) in [("Desktop", "wallpaper"), ("Idle", "screen saver")] {
            guard let section = resolved[kind] as? [String: Any],
                let content = section["Content"] as? [String: Any],
                let choices = content["Choices"] as? [[String: Any]],
                let choice = choices.first
            else { continue }
            var what = choice["Provider"] as? String ?? "?"
            if let configData = choice["Configuration"] as? Data, !configData.isEmpty,
                let cfg = try? PropertyListSerialization.propertyList(from: configData, options: [], format: nil)
            {
                if let dict = cfg as? [String: Any],
                    let module = dict["module"] as? [String: Any],
                    let relative = module["relative"]
                {
                    what += "  \(relative)"
                } else {
                    what += "  \(cfg)"
                }
            }
            lines.append("  \(padded(label, to: 22)) \(padded(displayKind, to: 13)) \(what)")
        }
        return lines
    }

    private static func padded(_ text: String, to width: Int) -> String {
        text.count >= width ? text : text + String(repeating: " ", count: width - text.count)
    }

    private static func bumpGeneration(_ encoded: Data?) throws -> Data {
        var opts: [String: Any] = [:]
        if let encoded, !encoded.isEmpty,
            let parsed = try? PropertyListSerialization.propertyList(from: encoded, options: [], format: nil)
                as? [String: Any]
        {
            opts = parsed
        }
        var values = opts["values"] as? [String: Any] ?? [:]
        var current = 0
        if let generation = values["legacyScreenSaverGenerationCount"] as? [String: Any],
            let picker = generation["picker"] as? [String: Any],
            let box = picker["_0"] as? [String: Any]
        {
            if let text = box["id"] as? String, let parsed = Int(text) {
                current = parsed
            } else if let number = box["id"] as? Int {
                current = number
            }
        }
        values["legacyScreenSaverGenerationCount"] = ["picker": ["_0": ["id": String(current + 1)]]]
        opts["values"] = values
        return try PropertyListSerialization.data(fromPropertyList: opts, format: .binary, options: 0)
    }

    private static func setIdle(_ entry: [String: Any], config: Data, now: Date) throws -> [String: Any] {
        var updated = entry
        if updated["Type"] as? String == "linked", let linked = updated.removeValue(forKey: "Linked") {
            updated["Desktop"] = linked
            updated["Type"] = "individual"
        }
        var idle = updated["Idle"] as? [String: Any] ?? [:]
        var content = idle["Content"] as? [String: Any] ?? [:]
        content["Choices"] = [
            [
                "Configuration": config,
                "Files": [] as [Any],
                "Provider": "com.apple.wallpaper.choice.screen-saver",
            ] as [String: Any]
        ]
        content["EncodedOptionValues"] = try bumpGeneration(content["EncodedOptionValues"] as? Data)
        if content["Shuffle"] == nil {
            content["Shuffle"] = "$null"
        }
        idle["Content"] = content
        if idle["LastSet"] == nil { idle["LastSet"] = now }
        if idle["LastUse"] == nil { idle["LastUse"] = now }
        updated["Idle"] = idle

        if var desktop = updated["Desktop"] as? [String: Any] {
            if desktop["LastSet"] == nil { desktop["LastSet"] = now }
            if desktop["LastUse"] == nil { desktop["LastUse"] = now }
            updated["Desktop"] = desktop
        }
        return updated
    }
}
