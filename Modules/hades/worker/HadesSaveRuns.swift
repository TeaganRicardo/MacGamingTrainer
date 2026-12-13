import Foundation

extension HadesLuaBrowser {
    static let statisticsRoots = [
        "TimesCleared", "TimesClearedWeapon", "WeaponRecordsClearTime", "WeaponRecordsShrinePoints",
        "ConsecutiveClears", "ConsecutiveClearsRecord", "CompletedRunsCache", "AccumulatedMetaPointsCache",
        "SpentShrinePointsCache", "RecordClearedShrineThreshold", "RecordLastClearedShrineReward",
        "ClearedWithMetaUpgrades", "TotalRequiredEnemyKills", "RoomCountCache",
        "EncountersOccurredCache", "EncountersCompletedCache",
    ]
    private static let runFields: Set<String> = [
        "Cleared", "GameplayTime", "Money", "NumRerolls", "EndingRoomName", "EndingMoney", "RunDepthCache",
        "BiomeDepthCache", "MetaPointsCache", "ShrinePointsCache", "EndingKeepsakeName", "Hero", "WeaponsCache",
        "TraitCache", "MetaUpgradeCache", "RoomCountCache", "TextLinesRecord", "EasyModeLevel",
        "TargetShrinePointThreshold", "SquelchedHermes", "RunClearMessage",
    ]

    private static func sequenceSlot(_ key: HadesLuaValue, startingAt minimum: Double = 1) -> String? {
        guard case .number(let bits) = key else { return nil }
        let n = Double(bitPattern: bits)
        guard n.isFinite, n >= minimum, n.rounded() == n else { return nil }
        return n == 0 ? "0" : String(format: "%.0f", n)
    }

    /// Run and trait lists are one-based. Heat rewards also have a zero-Heat slot.
    static func runIndexNames(_ keys: [HadesLuaValue]) -> (zh: String, en: String)? {
        guard let key = keys.last, case .number = key else { return nil }
        if keys.count == 5, keys[1].display == "RecordLastClearedShrineReward",
           let index = sequenceSlot(key, startingAt: 0) {
            return ("热度奖励记录 #\(index)", "Heat reward record #\(index)")
        }
        guard let index = sequenceSlot(key) else { return nil }
        if keys.count == 3 { return ("挑战记录 #\(index)", "Run #\(index)") }
        return ("祝福与效果 #\(index)", "Boon/effect #\(index)")
    }

    private static let weaponRecords = ["TimesClearedWeapon", "WeaponRecordsClearTime", "WeaponRecordsShrinePoints"]

    private static func statistic(_ keys: [HadesLuaValue], names: [String], catalog: HadesSaveCatalog) -> Bool {
        if keys.count == 2 { return true }
        let root = names[1], child = names[2], ids = catalog.nativeIds
        if Self.weaponRecords.contains(root) { return keys.count == 3 && catalog.weapons[child] != nil }
        switch root {
        case "ClearedWithMetaUpgrades":
            return keys.count == 3 && ids.meta.contains(child) && catalog.names[child] != nil
        case "RoomCountCache": return keys.count == 3 && ids.rooms.contains(child)
        case "EncountersOccurredCache", "EncountersCompletedCache":
            return keys.count == 3 && ids.encounters.contains(child)
        case "RecordClearedShrineThreshold", "RecordLastClearedShrineReward":
            guard catalog.weapons[child] != nil else { return false }
            if keys.count == 3 { return true }
            guard ids.rooms.contains(names[3]) else { return false }
            return keys.count == 4 || (keys.count == 5 && root == "RecordLastClearedShrineReward" &&
                                       sequenceSlot(keys[4], startingAt: 0) != nil)
        default: return false
        }
    }

    private static func runField(_ keys: [HadesLuaValue], names: [String], base: Int, catalog: HadesSaveCatalog) throws -> Bool {
        if keys.count <= base { return true }
        let field = names[base]
        guard runFields.contains(field) else { return false }
        let length = keys.count - base
        if length == 1 { return true }
        let child = names[base + 1], ids = catalog.nativeIds
        if field == "Hero" {
            if length == 2 { return ["Name", "Health", "MaxHealth", "Weapons", "Traits"].contains(child) }
            if child == "Weapons" { return length == 3 && catalog.weapons[names[base + 2]] != nil }
            guard child == "Traits", sequenceSlot(keys[base + 2]) != nil else { return false }
            return length == 3 || (length == 4 && ["Name", "Rarity"].contains(names.last!))
        }
        guard length == 2 else { return false }
        switch field {
        case "WeaponsCache": return catalog.weapons[child] != nil
        case "TraitCache": return ids.traits.contains(child) && catalog.names[child] != nil
        case "MetaUpgradeCache": return ids.meta.contains(child) && catalog.names[child] != nil
        case "RoomCountCache": return ids.rooms.contains(child)
        case "TextLinesRecord": return try HadesScenes.lookup(child) != nil
        default: return false
        }
    }

    /// CurrentRun and numbered RunHistory entries share the persisted field
    /// vocabulary. Runtime-only fields and opaque keys stay outside these pages.
    func runRecord(_ item: HadesLuaValue, path: [String], keys: [HadesLuaValue], full: Bool,
                   domain: String? = nil) throws -> SaveObject? {
        guard (1...7).contains(keys.count), case .string(let first) = keys[0],
              first.elementsEqual("CurrentRun".utf8) || first.elementsEqual("GameState".utf8) else { return nil }
        let catalog = try HadesSaveCatalog.shared.get(), ids = catalog.nativeIds
        var names = [String]()
        for key in keys {
            switch key {
            case .string(let bytes):
                // The supported run keys and catalog IDs are ASCII. Swift text
                // equality would alias e.g. a Kelvin sign and an ASCII K.
                guard bytes.allSatisfy({ $0 < 128 }) else { return nil }
                let text = String(decoding: bytes, as: UTF8.self)
                guard !ids.diagnostics.contains(text) else { return nil }
                names.append(text)
            case .number: names.append("")
            default: return nil
            }
        }
        let depth = keys.count
        let current = names[0] == "CurrentRun"
        guard current || depth >= 2 else { return nil }
        let archived = !current && names[1] == "RunHistory"
        let stat = current ? depth == 2 && names[1] == "GameplayTime" : Self.statisticsRoots.contains(names[1])
        if domain == "statistics" && !stat { return nil }
        if domain == "history" && !(current || archived) { return nil }

        let entity: Int?
        if current || archived {
            if archived && depth >= 3 && Self.sequenceSlot(keys[2]) == nil { return nil }
            guard try Self.runField(keys, names: names, base: current ? 1 : 3, catalog: catalog) else { return nil }
            entity = archived ? 3 : nil
        } else {
            guard stat, Self.statistic(keys, names: names, catalog: catalog) else { return nil }
            entity = Self.weaponRecords.contains(names[1]) ? 3 : nil
        }
        var row = storedRow(item, path: path, keys: keys, full: full, catalog: catalog, entity: entity)
        if let labels = Self.runIndexNames(keys) {
            row["name"] = language == "zh-CN" ? labels.zh : labels.en
            row["englishName"] = labels.en
        }
        if (stat && depth == 2) || names.last!.contains("Cache") {
            row["warning"] = language == "zh-CN" ? "直接修改保存的数值；游戏之后重新计算缓存时可能覆盖此值。"
                : "Edits the stored value directly. A later native cache recalculation may replace it."
        }
        if current && depth == 3 && names[1] == "Hero" && ["Health", "MaxHealth"].contains(names[2]) && item.kind != "number" {
            row["editable"] = false
            row["operations"] = [String]()
        }
        return row
    }
}

extension HadesLuaBrowser {
    /// Lua loads repeated keys in order. The SGB1 header follows only the
    /// effective last occurrence at every level, not every matching name.
    func projectHeader(_ id: String, keys: [HadesLuaValue], replacement: HadesLuaValue,
                       into header: inout HadesSaveDocument.Header) -> SaveObject? {
        guard (2...3).contains(keys.count), keys[0].display == "GameState" else { return nil }
        func effective() -> Bool {
            var owner = document.values[0], path = prefix + "0"
            for key in keys {
                guard case .string(let bytes) = key, case .table(_, let entries) = owner,
                      let i = entries.lastIndex(where: { HadesCatalogKey.text(bytes).matches($0.key) }) else { return false }
                path += "/\(2 * i + 1)"
                owner = entries[i].value
            }
            return path == id
        }
        let field: String, before: UInt32, after: UInt32
        switch replacement {
        case .boolean(let enabled):
            guard keys.count == 3, keys[1].display == "Flags", keys[2].display == "HardMode", effective() else { return nil }
            field = "hard_mode"
            before = UInt32(header.hardMode)
            after = enabled ? 1 : 0
            header.hardMode = UInt8(after)
        case .number(let bits):
            guard keys.count == 2, let number = UInt32(exactly: Double(bitPattern: bits)), number <= Int32.max else { return nil }
            let slot: WritableKeyPath<HadesSaveDocument.Header, UInt32>
            switch keys[1].display {
            case "CompletedRunsCache": (field, slot) = ("completed_runs", \.completedRuns)
            case "AccumulatedMetaPointsCache": (field, slot) = ("accumulated_meta_points", \.accumulatedMetaPoints)
            case "SpentShrinePointsCache": (field, slot) = ("active_shrine_points", \.activeShrinePoints)
            default: return nil
            }
            guard effective() else { return nil }
            before = header[keyPath: slot]
            after = number
            header[keyPath: slot] = number
        default: return nil
        }
        guard before != after else { return nil }
        return ["id": "h:" + field, "name": Self.labels[field]![language == "zh-CN" ? 0 : 1],
                "before": String(before), "after": String(after)]
    }
}
