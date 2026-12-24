import Foundation

extension Hades2SaveEquipment {
    static func validate(_ state: LuaValue, _ edits: [Edit], _ labels: Labels) throws -> SaveObject {
        let current = try Snapshot(state, checkWrites: false).values
        let selectedPet = current["familiarSelection"] as? String ?? ""
        func conflict(_ ids: Set<String>, _ code: String = "equipmentChangesConflict",
                      _ message: String = "equipment changes conflict", pet: Bool = false) -> WorkerFailure {
            var relevant = edits.filter { ids.contains($0.id) }
            if relevant.isEmpty { relevant = pet ? edits.filter { $0.id.hasPrefix("familiar") } : edits }
            var names = [String]()
            for edit in relevant {
                let field = edit.field
                let name = labels.label(field, labels.zh).name
                let entity = labels.name(field.parent, labels.zh)
                let label = field.entity == nil || entity == name ? name : entity + " · " + name
                if !names.contains(label) { names.append(label) }
            }
            var text = names.prefix(4).joined(separator: labels.zh ? "、" : ", ")
            if names.count > 4 { text += BackendFiles.localizedText("hades2.worker.saveArcana.suffix", labels.zh ? "zh-CN" : "en") }
            if text.unicodeScalars.count > 240 { text = String(text.unicodeScalars.prefix(237)) + "…" }
            return WorkerFailure("invalid_request", "hades2.saveEditor.error." + code,
                                 diagnostic: "Save Editor " + message + ".", arguments: [text])
        }

        var affected = Set<String>()
        for edit in edits {
            let field = edit.field, parent = field.parent
            if field.entity?.hasPrefix("weapon:") == true { affected.insert(parent) }
            if let value = current[edit.id], same(value, edit.value) { continue }
            var ids: Set<String> = [edit.id]
            switch field.kind {
            case .weapon:
                ids.insert("aspectSelection:" + parent)
                ids.formUnion(aspects[parent]!.map { "aspect:" + $0 })
            case .aspect:
                ids.formUnion(["weapon:" + parent, "aspectSelection:" + parent])
            case .aspectSelection:
                ids.formUnion(["weapon:" + parent, "aspect:" + (edit.value as! String)])
            case .familiarSelection:
                ids.insert("familiar:" + (edit.value as! String))
                ids.formUnion(familiars.map { "familiarSelected:" + $0.name })
            case .familiar:
                ids.formUnion(["familiarSelection", "familiarSelected:" + parent])
                ids.formUnion(upgrades[parent]!.map { "familiarUpgrade:" + $0 })
                if edit.value as? Bool == false && selectedPet == parent {
                    throw conflict(ids, "equippedFamiliarMustBeUnlocked", "equipped familiar must be unlocked", pet: true)
                }
            case .familiarUpgrade:
                ids.formUnion(["familiar:" + parent, "familiarSelected:" + parent, "familiarSelection"])
            case .familiarSelected:
                ids.formUnion(["familiarSelection", "familiar:" + parent])
                ids.formUnion(familiars.map { "familiarSelected:" + $0.name })
            case .tool, .toolSelection: break
            }
            throw conflict(ids)
        }
        for (weapon, names) in weapons where affected.contains(weapon) {
            let id = "weapon:" + weapon
            guard let owned = current[id] as? Bool else { continue }
            for key in names {
                guard let rank = current["aspect:" + key] as? Int else { continue }
                if !owned && rank > 0 {
                    throw conflict([id, "aspect:" + key], "lockedWeaponHasAspects", "locked weapon has acquired aspects")
                }
                if owned && key == names.first && rank < 1 {
                    throw conflict([id, "aspect:" + key], "unlockedWeaponNeedsDefaultAspect",
                                   "unlocked weapon lacks default aspect")
                }
            }
            let selector = "aspectSelection:" + weapon
            // An invalid stored selector can be repaired by reselecting it.
            // Never reinterpret the number as a purchased aspect identifier.
            if let bad = current[selector] as? NSNumber, bad.doubleValue != 0 { throw invalid }
            if let name = current[selector] as? String, !name.isEmpty,
               !owned || (current["aspect:" + name] as? Int ?? 0) == 0 {
                throw conflict([id, selector, "aspect:" + name], "selectedAspectNotPurchased", "selected aspect is not purchased")
            }
        }
        if edits.contains(where: { $0.id.hasPrefix("familiar") }), !selectedPet.isEmpty,
           try !state.equipmentTable("FamiliarsUnlocked").membership(selectedPet) {
            throw conflict(["familiarSelection", "familiarSelected:" + selectedPet, "familiar:" + selectedPet],
                           "equippedFamiliarMustBeUnlocked", "equipped familiar must be unlocked", pet: true)
        }
        return current
    }

    struct Effect {
        let owner: String?
        let raw: SaveObject
        let localized: SaveObject
    }

    /// An equipment effect is a change to another semantic field, not a log
    /// of every physical purchase bit. Report only one view of pet selection.
    static func review(_ source: LuaValue, _ current: SaveObject, _ edits: [Edit], _ labels: Labels) throws -> [Effect] {
        let before = try Snapshot(source, checkWrites: false).values
        let edited = Set(edits.map(\.id))
        let perPet = edits.contains { $0.field.kind == .familiarSelected }
        func visible(_ field: Field, _ perPet: Bool) -> Bool {
            switch field.kind {
            case .familiarSelected: return perPet
            case .familiarSelection: return !perPet
            case .toolSelection: return false
            default: return true
            }
        }
        let changed = fields.filter { field in
            guard !edited.contains(field.id), visible(field, perPet),
                  let old = before[field.id], let new = current[field.id] else { return false }
            return !same(old, new)
        }
        guard !changed.isEmpty else { return [] }
        var owners = [String: String]()
        if edits.count > 1 {
            for edit in edits {
                var solo = Purchases(state: source)
                try solo.apply(edit)
                let values = try Snapshot(solo.state, checkWrites: false).values
                for field in changed where visible(field, edit.field.kind == .familiarSelected) {
                    if let value = values[field.id], same(value, current[field.id]!) { owners[field.id] = edit.id }
                }
            }
        }
        return changed.sorted { $0.id < $1.id }.map { field in
            let id = field.id
            let row: SaveObject = ["id": "linked:" + id, "domain": "weapons", "rawId": id,
                "name": labels.label(field, false).name, "operation": "set", "before": before[id]!, "after": current[id]!]
            var localized = row
            localized["name"] = labels.label(field, labels.zh).name
            if field.selector {
                let names = labels.choices(field)
                for key in ["before", "after"] {
                    if let selection = row[key] as? String { localized[key + "Display"] = names[selection] }
                }
            }
            return Effect(owner: edits.count == 1 ? edits[0].id : owners[id], raw: row, localized: localized)
        }
    }
}
