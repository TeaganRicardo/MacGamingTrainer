import Foundation

// Test transcript only. The actual product sends the declared Workbench
// directly from its typed native observation. This exposes the native values
// to the existing independent Python wire/receipt vectors.
func evidence(_ observation: DeadCellsLiveObservation, pid: Int32) -> [String: Any] {
    var live: [String: Any] = [
        "phase": "ready", "pid": Int(pid), "runId": observation.runID,
        "rows": observation.rows.map { row -> [String: Any] in
            let field = row.field
            return ["id": field.id, "category": field.category, "titleKey": field.titleKey,
                    "nativeName": NSNull(), "kind": field.kind.rawValue, "minimum": field.minimum?.json ?? NSNull(),
                    "maximum": field.maximum?.json ?? NSNull(), "value": row.value.json, "editable": row.editable]
        },
        "permanentRunes": ["profileGeneration": observation.permanentRunes.profileGeneration,
            "grants": observation.permanentRunes.grants.map { ["id": $0.id, "available": $0.available,
                                                               "owned": $0.owned, "active": $0.active] as [String: Any] }],
        "loadout": observation.loadout.map {
            ["slot": $0.slot, "token": $0.token, "itemId": $0.itemID, "level": $0.level, "affixes": $0.affixes,
             "inactiveAffixes": $0.inactiveAffixes, "compatibleAffixes": $0.compatibleAffixes] as [String: Any]
        },
        "collectorSelection": observation.collectorSelection.map {
            ["menuID": $0.menuID, "id": $0.id, "cost": $0.cost, "investedCells": $0.investedCells,
             "unlocked": $0.unlocked, "available": $0.available] as [String: Any]
        } as Any? ?? NSNull(),
        "wardrobeWitness": observation.wardrobeWitness.map {
            ["generation": $0.generation, "outfitID": $0.outfitID, "headID": $0.headID] as [String: Any]
        } as Any? ?? NSNull(),
        "ammunition": observation.ammunition.mapValues { ["current": $0.current, "capacity": $0.capacity, "token": $0.token] },
        "mutations": observation.mutations, "ownedDlc": observation.ownedDLC,
        "encounter": ["sceneId": observation.encounter.sceneID, "levelId": observation.encounter.levelID,
                      "remainingEnemies": observation.encounter.remainingEnemies as Any? ?? NSNull(),
                      "totalEnemies": observation.encounter.totalEnemies as Any? ?? NSNull(),
                      "mapRevealed": observation.encounter.mapRevealed,
                      "shopRerollAvailable": observation.encounter.shopRerollAvailable] as [String: Any],
        "spawnedItem": observation.spawnedItem as Any? ?? NSNull(), "spawnedLevel": observation.spawnedLevel as Any? ?? NSNull(),
    ]
    live["metricLocks"] = observation.metricLocks
    live["metricOwner"] = observation.metricOwner.map { Int($0) }
    if let discovery = observation.blueprintDiscovery { live["blueprintDiscovery"] = ["choiceIDs": discovery] }
    return live
}

func presentationEvidence(_ state: DeadCellsLivePresentation, pid: Int32) -> [String: Any] {
    let observation = state.observation, catalog = state.catalog
    var live = evidence(observation, pid: pid)
    func choice(_ row: DeadCellsLiveCatalog.Choice, includeCategory: Bool = true) -> [String: Any] {
        var value: [String: Any] = ["id": row.id, "title": row.title, "names": row.names]
        if includeCategory { value["category"] = row.category as Any? ?? NSNull() }
        return value
    }
    func choices(_ rows: [DeadCellsLiveCatalog.Choice]) -> [[String: Any]] { rows.map { choice($0) } }
    func mutation(_ rows: [DeadCellsLiveCatalog.Choice]) -> [[String: Any]] {
        rows.map { row in
            var value = choice(row)
            value["canAdd"] = catalog.mutations.first(where: { $0.choice.id == row.id })?.canAdd
            return value
        }
    }
    live["exitChoices"] = state.exitChoices.map { choice($0, includeCategory: false) }
    live["mutationChoices"] = mutation(state.mutationChoices)
    live["activeMutations"] = mutation(state.activeMutations)
    live["equipment"] = zip(observation.loadout, live["loadout"] as! [[String: Any]]).map { item, raw -> [String: Any] in
        var row = raw
        let name = catalog.items[item.itemID], legendary = item.affixes.contains("Legendary")
        row["title"] = name?.title ?? ""; row["names"] = name?.names ?? [:]
        row["quality"] = item.affixes.filter { $0 == "QualityUp" }.count
        row["legendary"] = legendary
        row["canMakeLegendary"] = item.slot != "amulet" && !legendary && catalog.legendaryCandidates.contains(item.itemID)
        row["ranged"] = catalog.rangedWeapons.contains(item.itemID)
        row["affixes"] = choices(item.affixes.compactMap { catalog.affixes[$0] })
        row["inactiveAffixes"] = choices(item.inactiveAffixes.compactMap { catalog.affixes[$0] })
        return row
    }
    live["compatibleAffixChoices"] = Dictionary(observation.loadout.flatMap(\.compatibleAffixes).compactMap { id in
        catalog.affixes[id].map { (id, choice($0)) }
    }, uniquingKeysWith: { first, _ in first })
    var runes = live["permanentRunes"] as! [String: Any]
    runes["grants"] = (runes["grants"] as! [[String: Any]]).map { grant in
        var value = grant
        value["choice"] = catalog.items[grant["id"] as! String].map { choice($0) } as Any? ?? NSNull()
        return value
    }
    live["permanentRunes"] = runes
    if observation.blueprintDiscovery != nil { live["blueprintDiscovery"] = ["choices": choices(state.blueprintChoices)] }
    if var selection = live["collectorSelection"] as? [String: Any], let collector = observation.collectorSelection {
        selection["choice"] = catalog.items[collector.id].map { choice($0) } as Any? ?? NSNull()
        live["collectorSelection"] = selection
    }
    live["spawnChoices"] = choices(state.spawnChoices)
    for (key, head) in [("outfitSelection", false), ("headSelection", true)] {
        if let selection = state.wardrobe(head: head) {
            live[key] = ["generation": selection.generation, "currentID": selection.currentID,
                         "current": selection.current.map { choice($0) } as Any? ?? NSNull(),
                         "choices": selection.choices.map { choice($0, includeCategory: false) }] as [String: Any]
        }
    }
    return live
}

func projectObservation(_ input: [String: Any], catalog: DeadCellsLiveCatalog) -> [String: Any] {
    let pid = Int32(input["pid"] as! Int)
    var steps = [[String: Any]]()
    for step in input["steps"] as! [[String: Any]] {
        if step["reset"] as? Bool == true { steps.append(["reset": true]); continue }
        let tokens = (step["receipt"] as! String)
            .split(separator: "\u{1f}", omittingEmptySubsequences: false).map(String.init)
        let sequence = UInt64(step["sequence"] as! Int)
        guard var observation = DeadCellsLiveObservation(tokens: tokens, sequence: sequence) else {
            steps.append(["observation": NSNull(), "payload": NSNull()])
            continue
        }
        if let ids = step["blueprintDiscovery"] as? [String] { observation.blueprintDiscovery = ids }
        let state = DeadCellsLivePresentation(observation: observation, catalog: catalog)
        steps.append([
            "outcome": observation.outcome, "detail": observation.detail,
            "observation": observation.confirmsStatus ? evidence(observation, pid: pid) as Any : NSNull(),
            "payload": observation.confirmsStatus ? presentationEvidence(state, pid: pid) as Any : NSNull(),
        ])
    }
    let fields: [[Any]] = DeadCellsLiveFields.fields.map { field in
        [field.id, field.category, field.kind.rawValue, field.minimum?.json ?? NSNull(), field.maximum?.json ?? NSNull()]
    }
    let areaKills: [Any] = [DeadCellsLiveFields.areaKills.id, DeadCellsLiveFields.areaKills.category,
        DeadCellsLiveFields.areaKills.kind.rawValue, DeadCellsLiveFields.areaKills.minimum!.json,
        DeadCellsLiveFields.areaKills.maximum!.json]
    return ["fields": fields, "areaKills": areaKills, "editable": DeadCellsLiveFields.editableFields.sorted(), "steps": steps]
}
