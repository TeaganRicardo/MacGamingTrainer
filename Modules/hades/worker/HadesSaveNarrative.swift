import Foundation

// Keep the bilingual dialogue archive off the startup and ordinary non-story paths.
private struct HadesScenes: Decodable {
    struct Scene: Decodable {
        let owner: String
        let content: [String: [[String: String]]]
    }
    let scenes: [String: Scene]

    static let shared = Result {
        let url = WorkerConfiguration.manifestURL.deletingLastPathComponent()
            .appendingPathComponent("backend/save_catalog.json")
        return try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
    }

    static func lookup(_ id: String) throws -> Scene? {
        let scenes = try shared.get().scenes
        guard let index = scenes.index(forKey: id), scenes[index].key.utf8.elementsEqual(id.utf8) else { return nil }
        return scenes[index].value
    }
}

extension HadesLuaBrowser {
    static let narrativeRoots = ["Flags", "QuestStatus", "Cosmetics", "CosmeticsAdded"]

    /// The game's raw table load assigns in order. If a key repeats, only the
    /// last occurrence at every level projects into the SGB1 header.
    func projectedHardMode(_ id: String, _ enabled: Bool) -> UInt8? {
        let flag: UInt8 = enabled ? 1 : 0
        guard flag != document.header.hardMode else { return nil }
        var owner = document.values[0], path = prefix + "0"
        for key: HadesCatalogKey in ["GameState", "Flags", "HardMode"] {
            guard case .table(_, let entries) = owner,
                  let index = entries.lastIndex(where: { key.matches($0.key) }) else { return nil }
            path += "/\(2 * index + 1)"
            owner = entries[index].value
        }
        guard path == id else { return nil }
        if case .boolean(let current) = owner, current == enabled { return nil }
        return flag
    }

    /// Numeric Lua unlock slots are different from text and boolean keys.
    private static func codexSlot(_ key: HadesLuaValue) -> String? {
        guard case .number(let bits) = key else { return nil }
        let n = Double(bitPattern: bits)
        guard n.isFinite, n >= 1, n.rounded() == n else { return nil }
        return String(format: " #%.0f", n)
    }

    func appendNarrativeText(_ terms: inout [String], keys: [HadesLuaValue]) throws {
        if keys.count == 2, keys[0].display == "TextLinesRecord", let scene = try HadesScenes.lookup(keys[1].display) {
            for lines in scene.content.values {
                for line in lines { terms.append(contentsOf: line.values) }
            }
        } else if keys.count == 4, let suffix = Self.codexSlot(keys[3]) {
            terms += ["宝典解锁页" + suffix, "Codex unlock" + suffix]
        }
    }

    func narrative(_ item: HadesLuaValue, path: [String], keys: [HadesLuaValue], full: Bool) throws -> SaveObject? {
        guard (1...5).contains(keys.count), case .string(let root) = keys[0],
              let section = String(validating: root, as: UTF8.self),
              ["TextLinesRecord", "CodexStatus", "GameState"].contains(section) else { return nil }
        let catalog = try HadesSaveCatalog.shared.get(), ids = catalog.nativeIds
        func field(_ index: Int) -> String? {
            guard case .string(let bytes) = keys[index], let text = String(validating: bytes, as: UTF8.self),
                  !ids.diagnostics.contains(text) else { return nil }
            return text
        }
        func known(_ index: Int, _ options: Set<String>) -> Bool {
            guard let key = field(index), let pos = options.firstIndex(of: key) else { return false }
            return options[pos].utf8.elementsEqual(key.utf8)
        }
        let depth = keys.count, zh = language == "zh-CN"
        var scene: HadesScenes.Scene?, unlock: String?
        let entity: Int
        switch section {
        case "TextLinesRecord":
            entity = 2
            if depth > 1 {
                guard depth == 2, let key = field(1), let match = try HadesScenes.lookup(key) else { return nil }
                scene = match
            }
        case "CodexStatus":
            entity = 3
            if depth > 1 {
                guard let chapter = field(1) else { return nil }
                switch chapter {
                case "SelectedChapterName": guard depth == 2 else { return nil }
                case "SelectedEntryNames":
                    guard depth == 2 || (depth == 3 && known(2, ids.chapters)) else { return nil }
                default:
                    guard let index = ids.codex.index(forKey: chapter),
                          ids.codex[index].key.utf8.elementsEqual(chapter.utf8),
                          depth < 3 || known(2, ids.codex[index].value) else { return nil }
                    if depth >= 4 {
                        if field(3) == "Amount" {
                            guard depth == 4 else { return nil }
                        } else {
                            guard let slot = Self.codexSlot(keys[3]), depth == 4 || field(4) == "Unlocked" else { return nil }
                            if depth == 4 { unlock = slot }
                        }
                    }
                }
            }
        default:
            entity = 3
            guard depth == 2 || depth == 3, let fieldName = field(1), Self.narrativeRoots.contains(fieldName)
            else { return nil }
            if depth == 3 {
                let options = fieldName == "Flags" ? ids.flags : (fieldName == "QuestStatus" ? ids.quests : ids.cosmetics)
                guard known(2, options), fieldName == "Flags" || catalog.names[keys[2].display] != nil else { return nil }
            }
        }
        let titles = keys.map { label($0, language, catalog) }
        let table = item.kind == "table"
        var row: SaveObject = [
            "id": path.last!, "baselineGeneration": generation, "name": titles.last!,
            "englishName": label(keys.last!, "en", catalog), "groupId": path[depth - 1],
            "group": titles.dropLast().last ?? (zh ? "全局状态" : "Global state"),
            "owner": titles.dropLast().joined(separator: " › "), "ownerId": path[depth - 1],
            "valueType": item.kind, "displayValue": item.display, "hasChildren": table, "editable": !table,
            "operations": table ? [] : ["set"], "warning": Self.physicalWarning(language),
        ]
        if depth >= entity {
            let rootDepth = section == "GameState" ? 2 : 1
            row["owner"] = titles[entity - 1]
            row["ownerId"] = path[entity]
            if depth <= entity + 1 {
                row["group"] = titles[rootDepth - 1]
                row["groupId"] = path[entity]
            }
        }
        if let scene {
            guard let lines = scene.content[language], let speaker = lines.first?["speaker"] else {
                throw CocoaError(.fileReadCorruptFile)
            }
            row["name"] = zh ? "已发生" : "Played"
            row["englishName"] = "Played"
            row["owner"] = scene.owner.isEmpty ? speaker : label(.string(Data(scene.owner.utf8)), language, catalog)
            row["content"] = lines
        }
        if let unlock {
            row["name"] = (zh ? "宝典解锁页" : "Codex unlock") + unlock
            row["englishName"] = "Codex unlock" + unlock
        }
        if full || !table { row["typedValue"] = item.typed }
        return row
    }
}
