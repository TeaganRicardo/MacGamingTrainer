import Foundation

/// Projects a decoded Direct observation into the worker's catalog-backed
/// live payload (backend adapter `_live_payload`): localized choices,
/// equipment decoration and the wardrobe selection cache. The presenter keeps
/// only the last wardrobe owner, so unchanged runs do not repeat selections.
struct DeadCellsLivePresenter {
    private struct WardrobeOwner: Equatable {
        let pid: Int32
        let runID: Int
        let profileGeneration: Int
        let witness: DeadCellsLiveObservation.WardrobeWitness
        let ownedDLC: Set<String>
    }

    private var wardrobeOwner: WardrobeOwner?

    /// A detached or restarted game must not inherit a wardrobe selection.
    mutating func reset() {
        wardrobeOwner = nil
    }

    mutating func confirmed(_ observation: DeadCellsLiveObservation, pid: Int32,
                            catalog: DeadCellsLiveCatalog) -> [String: Any]? {
        guard let live = observation.confirmedJSON(pid: pid) else {
            reset()
            return nil
        }
        return project(live, observation: observation, pid: pid, catalog: catalog)
    }

    /// Projects the state of a confirmed action receipt whose outcome the
    /// caller has already classified.
    mutating func live(_ observation: DeadCellsLiveObservation, pid: Int32,
                       catalog: DeadCellsLiveCatalog) -> [String: Any] {
        project(observation.json(pid: pid), observation: observation, pid: pid, catalog: catalog)
    }

    private mutating func project(_ initial: [String: Any], observation: DeadCellsLiveObservation,
                                  pid: Int32, catalog: DeadCellsLiveCatalog) -> [String: Any] {
        var live = initial
        let ownedDLC = Set(observation.ownedDLC)
        live["exitChoices"] = catalog.exitChoices(from: observation.encounter.levelID, ownedDLC: ownedDLC)
            .map { ["id": $0.id, "title": $0.title, "names": $0.names] as [String: Any] }

        live["mutationChoices"] = catalog.mutations.filter(\.canAdd).map(Self.mutationJSON)
        if !observation.mutations.isEmpty {
            let mutationsByID = Dictionary(catalog.mutations.map { ($0.choice.id, $0) }, uniquingKeysWith: { _, latest in latest })
            live["activeMutations"] = observation.mutations.compactMap { mutationsByID[$0] }.map(Self.mutationJSON)
        } else {
            live["activeMutations"] = [[String: Any]]()
        }

        let affixes = catalog.affixes
        func affixChoices(_ ids: [String]) -> [[String: Any]] {
            ids.compactMap { affixes[$0] }.map(Self.choiceJSON)
        }
        var equipment = [[String: Any]]()
        for item in observation.loadout {
            let name = catalog.items[item.itemID]
            let legendary = item.affixes.contains("Legendary")
            let candidate = item.slot != "amulet" && !legendary
                && catalog.legendaryCandidates.contains(item.itemID)
            equipment.append([
                "slot": item.slot, "token": item.token, "itemId": item.itemID, "level": item.level,
                "title": name?.title ?? "", "names": name?.names ?? [:],
                "quality": item.affixes.filter { $0 == "QualityUp" }.count,
                "legendary": legendary, "canMakeLegendary": candidate,
                "ranged": catalog.rangedWeapons.contains(item.itemID),
                "affixes": affixChoices(item.affixes), "inactiveAffixes": affixChoices(item.inactiveAffixes),
                "compatibleAffixes": item.compatibleAffixes,
            ])
        }
        live["equipment"] = equipment

        var compatibleIDs = [String]()
        var seen = Set<String>()
        for item in observation.loadout {
            for id in item.compatibleAffixes where seen.insert(id).inserted { compatibleIDs.append(id) }
        }
        var compatibleChoices = [String: Any]()
        for id in compatibleIDs { if let choice = affixes[id] { compatibleChoices[id] = Self.choiceJSON(choice) } }
        live["compatibleAffixChoices"] = compatibleChoices

        live["permanentRunes"] = [
            "profileGeneration": observation.permanentRunes.profileGeneration,
            "grants": observation.permanentRunes.grants.map { grant -> [String: Any] in
                var row: [String: Any] = [
                    "id": grant.id, "available": grant.available, "owned": grant.owned, "active": grant.active,
                ]
                row["choice"] = Self.choiceOrNull(catalog.items[grant.id])
                return row
            },
        ]

        if let discovery = observation.blueprintDiscovery {
            if !discovery.isEmpty {
                let discoverable = Dictionary(catalog.discoverableBlueprints.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
                live["blueprintDiscovery"] = [
                    "choices": discovery.compactMap { discoverable[$0] }.map(Self.choiceJSON),
                ]
            } else {
                live["blueprintDiscovery"] = ["choices": [[String: Any]]()]
            }
        }

        if let selection = observation.collectorSelection {
            live["collectorSelection"] = [
                "menuID": selection.menuID, "id": selection.id, "cost": selection.cost,
                "investedCells": selection.investedCells, "unlocked": selection.unlocked,
                "available": selection.available,
                "choice": Self.choiceOrNull(catalog.items[selection.id]),
            ] as [String: Any]
        }

        live["spawnChoices"] = catalog.equipment.filter { item in
            guard let dlc = item.dlc, !dlc.isEmpty else { return true }
            return ownedDLC.contains(dlc)
        }.map { Self.choiceJSON($0.choice) }

        if let witness = observation.wardrobeWitness {
            let owner = WardrobeOwner(pid: pid, runID: observation.runID,
                                      profileGeneration: observation.permanentRunes.profileGeneration,
                                      witness: witness, ownedDLC: ownedDLC)
            if owner != wardrobeOwner {
                let active = DeadCellsLiveCatalog.WardrobeWitness(
                    generation: witness.generation, outfitID: witness.outfitID, headID: witness.headID)
                if let selection = catalog.wardrobeChoices(witness: active, ownedDLC: ownedDLC, head: false) {
                    live["outfitSelection"] = Self.selectionJSON(selection)
                }
                if let selection = catalog.wardrobeChoices(witness: active, ownedDLC: ownedDLC, head: true) {
                    live["headSelection"] = Self.selectionJSON(selection)
                }
            }
            wardrobeOwner = owner
        } else {
            wardrobeOwner = nil
        }
        return live
    }

    private static func choiceJSON(_ choice: DeadCellsLiveCatalog.Choice) -> [String: Any] {
        ["id": choice.id, "title": choice.title, "names": choice.names,
         "category": choice.category.map { $0 as Any } ?? NSNull()]
    }

    private static func choiceOrNull(_ choice: DeadCellsLiveCatalog.Choice?) -> Any {
        guard let choice else { return NSNull() }
        return choiceJSON(choice)
    }

    private static func mutationJSON(_ mutation: DeadCellsLiveCatalog.Mutation) -> [String: Any] {
        var row = choiceJSON(mutation.choice)
        row["canAdd"] = mutation.canAdd
        return row
    }

    private static func selectionJSON(_ selection: DeadCellsLiveCatalog.WardrobeSelection) -> [String: Any] {
        [
            "generation": selection.generation, "currentID": selection.currentID,
            "current": choiceOrNull(selection.current),
            "choices": selection.choices.map { ["id": $0.id, "title": $0.title, "names": $0.names] as [String: Any] },
        ]
    }
}
