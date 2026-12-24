import Foundation

extension Hades2SaveEquipment {
    /// Keep readable values even if one of the other owners needed for an
    /// edit is malformed. Only the affected fields lose write authority.
    struct Snapshot {
        var values = SaveObject()
        var problems = [String: LuaValue.Lookup]()

        init(_ state: LuaValue, checkWrites: Bool) throws {
            let weapons = Result { try Markers(state.equipmentTable("WeaponsUnlocked")) }
            let pets = Result { try Markers(state.equipmentTable("FamiliarsUnlocked")) }
            let ranks = Result { try Markers(state.equipmentTable("FamiliarUpgrades")) }
            let selected = Result { try state.selectedEquipment("EquippedFamiliar") }
            func read(_ field: Field) throws -> Any {
                let key = field.key
                switch field.kind {
                case .weapon: return try weapons.get().membership(key)
                case .aspect: return try weapons.get().aspectRank(key, weapon: field.parent)
                case .aspectSelection: return try state.equipmentTable("LastWeaponUpgradeName").selectedEquipment(key)
                case .tool:
                    let first = try weapons.get().membership(key)
                    return try weapons.get().membership(key + "2") ? 2 : first ? 1 : 0
                case .toolSelection:
                    let raw = try state.child("EquippedFamiliar")
                    let pet = familiars.first { $0.name == raw?.text }
                    guard raw?.isNil != false || pet != nil else { throw LuaValue.Lookup.unsupported }
                    return try weapons.get().membership(key) || pet?.tool == key
                case .familiar: return try pets.get().membership(key)
                case .familiarUpgrade:
                    return try tiers(key, 3).filter { try ranks.get().membership($0) }.count
                case .familiarSelected:
                    _ = try pets.get()
                    let name = try selected.get()
                    if checkWrites { _ = try pets.get().membership(key) }
                    return (name as? String) == key
                case .familiarSelection:
                    _ = try pets.get()
                    let name = try selected.get()
                    if name is NSNull || (name as? NSNumber)?.doubleValue == 0 { return "" }
                    return name
                }
            }
            for field in fields {
                do { values[field.id] = try read(field) }
                catch let error as LuaValue.Lookup { problems[field.id] = error }
            }
            // Non-string selectors have no semantic selection to validate.
            guard checkWrites else {
                if case .failure = pets { values = values.filter { !$0.key.hasPrefix("familiarUpgrade:") } }
                if case .success(let name) = selected, name is String { return }
                values["familiarSelection"] = nil
                for pet in familiars { values["familiarSelected:" + pet.name] = nil }
                return
            }
            let mirrors = Result { try ["WorldUpgrades", "WorldUpgradesAdded"].map { try Markers(state.equipmentTable($0)) } }
            func markers(_ owner: Result<Markers, Error>, _ keys: [String]) throws {
                for table in try [owner.get()] + mirrors.get() {
                    for key in keys { _ = try table.flag(key) }
                }
            }
            func check(_ id: String, _ test: () throws -> Void) throws {
                do { try test() }
                catch let error as LuaValue.Lookup {
                    if problems[id] == nil || error == .ambiguous { problems[id] = error }
                }
            }
            for field in fields where problems[field.id] == nil {
                let key = field.key, id = field.id
                switch field.kind {
                case .weapon, .aspect:
                    let owned = values["weapon:" + field.parent] as? Bool
                    var keys = [key]
                    if field.kind == .weapon {
                        if owned == true { keys += aspects[key]!.flatMap { tiers($0, 5) } }
                    } else {
                        keys = tiers(key, 5)
                        if owned == false { keys.append(field.parent) }
                    }
                    if field.kind == .weapon ? owned == true : !field.free {
                        problems[id] = problems["aspectSelection:" + field.parent]
                    }
                    try check(id) { try markers(weapons, keys) }
                case .tool: try check(id) { try markers(weapons, tiers(key, 2)) }
                case .familiarUpgrade:
                    try check(id) {
                        _ = try pets.get().flag(field.parent)
                        try markers(ranks, tiers(key, 3))
                    }
                default: break
                }
            }
            for pet in familiars {
                let id = "familiar:" + pet.name
                guard values[id] as? Bool == true else { continue }
                try check(id) {
                    if try state.child("FamiliarUpgrades")?.isNil == false {
                        let issues = pet.upgrades.compactMap { problems["familiarUpgrade:" + $0] }
                        if issues.contains(.ambiguous) { throw LuaValue.Lookup.ambiguous }
                        if let error = issues.first { throw error }
                    }
                }
            }
        }
    }

    struct Labels {
        let en: Hades2TextIndex?
        let cn: Hades2TextIndex?
        let zh: Bool
        init(_ text: Hades2InstalledText?, _ language: String) {
            en = text?.index(language: "en")
            cn = text?.index(language: "zh-CN")
            zh = language == "zh-CN"
        }

        func name(_ key: String, _ chinese: Bool) -> String {
            guard let name = (chinese ? cn : en)?.displayNames[key], !name.isEmpty else { return key }
            return name
        }

        func label(_ field: Field, _ chinese: Bool) -> (name: String, group: String) {
            let label = name(field.key, chinese)
            let aspect = BackendFiles.localizedText("hades2.worker.saveEquipmentRows.weapon.aspects", chinese ? "zh-CN" : "en")
            let tool = BackendFiles.localizedText("hades2.worker.saveEquipmentRows.gathering.tools", chinese ? "zh-CN" : "en")
            let pet = BackendFiles.localizedText("hades2.worker.saveEquipmentRows.familiars", chinese ? "zh-CN" : "en")
            switch field.kind {
            case .weapon: return (label, BackendFiles.localizedText("hades2.worker.saveEquipmentRows.weapon.unlocks", chinese ? "zh-CN" : "en"))
            case .aspect: return (name(field.parent, chinese) + " · " + label + (BackendFiles.localizedText("hades2.worker.saveEquipmentRows.rank", chinese ? "zh-CN" : "en")), aspect)
            case .aspectSelection: return (label + (BackendFiles.localizedText("hades2.worker.saveEquipmentRows.selected.aspect", chinese ? "zh-CN" : "en")), aspect)
            case .tool: return (label + (BackendFiles.localizedText("hades2.worker.saveEquipmentRows.level", chinese ? "zh-CN" : "en")), tool)
            case .toolSelection: return (label + (BackendFiles.localizedText("hades2.worker.saveEquipmentRows.available", chinese ? "zh-CN" : "en")), tool)
            case .familiar: return (label + (BackendFiles.localizedText("hades2.worker.saveEquipmentRows.unlocked", chinese ? "zh-CN" : "en")), pet)
            case .familiarSelected: return (label + (BackendFiles.localizedText("hades2.worker.saveEquipmentRows.selected", chinese ? "zh-CN" : "en")), pet)
            case .familiarUpgrade: return (label + (BackendFiles.localizedText("hades2.worker.saveEquipmentRows.purchased.rank", chinese ? "zh-CN" : "en")), pet)
            case .familiarSelection: return (BackendFiles.localizedText("hades2.worker.saveEquipmentRows.equipped.familiar", chinese ? "zh-CN" : "en"), pet)
            }
        }

        func choices(_ field: Field) -> [String: String] {
            let pet = field.kind == .familiarSelection
            var names = ["": pet ? (BackendFiles.localizedText("hades2.worker.saveEquipmentRows.none", zh ? "zh-CN" : "en")) : (BackendFiles.localizedText("hades2.worker.saveEquipmentRows.default.aspect", zh ? "zh-CN" : "en"))]
            for key in pet ? familiars.map(\.name) : aspects[field.key]! { names[key] = name(key, zh) }
            return names
        }

        func descriptions(_ names: [String]) -> SaveObject {
            var result = SaveObject()
            for name in names where !name.isEmpty {
                let id = familiars.first { $0.name == name }?.tooltip ?? name
                var translations = SaveObject()
                for (language, index) in [("en", en), ("zh-CN", cn)] {
                    if let value = index?.description(for: id) {
                        translations[language] = ["text": value.text, "textId": value.textId,
                                                  "unavailableValues": value.unavailableValues] as SaveObject
                    }
                }
                if !translations.isEmpty { result[name] = translations }
            }
            return result
        }
    }

    static func rows(_ state: LuaValue, _ labels: Labels, requested: [String]? = nil) throws -> [SaveObject] {
        let snapshot = try Snapshot(state, checkWrites: true)
        let zh = labels.zh
        let targets = requested?.compactMap { byID[Data($0.utf8)] } ?? fields
        var result = [SaveObject]()
        for field in targets {
            let id = field.id, key = field.key
            // Acquiring a weapon can expose a malformed sibling tier. The
            // selector disappears from browse, but a submitted choice still
            // needs its physical value for Core's post-edit readback.
            let hidden = field.kind == .aspectSelection && snapshot.problems["weapon:" + key] != nil
            if hidden && requested == nil { continue }
            let title = labels.label(field, zh)
            let alias = labels.label(field, !zh)
            let issue = snapshot.problems[id]
            let editable = !hidden && issue == nil && field.kind != .toolSelection
            let value = snapshot.values[id] ?? (field.kind == .familiarSelection ? "" as Any : NSNull())
            var row: SaveObject = [
                "id": id, "domain": "weapons", "rawId": key, "path": field.path,
                "name": title.name, "englishName": zh ? alias.name : title.name, "group": title.group,
                "_search": [alias.name, alias.group], "value": value, "editable": editable,
                "valueType": field.selector ? "enum" : field.limit == nil ? "boolean" : "integer",
                "mutationKinds": editable ? [field.selector ? "setEnum" : "set"] : [],
            ]
            if let entity = field.entity {
                row["entityId"] = entity
                row["entityName"] = labels.name(field.parent, zh)
            }
            if let limit = field.limit {
                row["constraints"] = ["min": 0, "max": limit, "integer": true] as SaveObject
            }
            if field.selector {
                var choices = [""] + (field.kind == .familiarSelection ? familiars.map(\.name) : aspects[key]!)
                if field.kind == .familiarSelection, let current = value as? String, !choices.contains(current) {
                    choices.append(current)
                }
                row["choices"] = choices
                row["choiceNames"] = labels.choices(field)
                let descriptions = labels.descriptions(choices)
                if !descriptions.isEmpty { row["choiceDescriptions"] = descriptions }
            } else {
                row["choices"] = field.limit == nil && field.kind != .toolSelection ? [false, true] : []
            }
            if field.kind == .toolSelection {
                row["blockReasonCode"] = "noIndependentToolSelection"
                row["blockReasonDiagnostic"] = BackendFiles.localizedText("hades2.worker.saveEquipmentRows.unlocked.tools.are.available.together.the.selected.familiar.may", zh ? "zh-CN" : "en")
            }
            if let issue {
                row["ownerState"] = issue == .ambiguous ? "ambiguous" : "unsupported"
                row["blockReasonCode"] = issue == .ambiguous ? "ambiguousOwner" :
                    field.kind == .familiarUpgrade ? "familiarUpgradeOwnerUnsupported" : "unsupportedOwner"
            }
            if requested != nil {
                row["operations"] = editable ? ["set"] : [] as [String]
                row["displayValue"] = String(describing: value)
            }
            result.append(row)
        }
        return result
    }
}
