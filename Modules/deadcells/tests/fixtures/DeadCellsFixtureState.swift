import Foundation

/// Explicit typed test inputs for partial native layout witnesses (not a
/// production decoder and never emitted by a Worker).
func deadCellsFixtureState(pid: Int32 = 4242, run: Int = 91, profile: Int = 0,
                           values: [String: DeadCellsLiveValue] = [:], metricOwner: Int32? = nil,
                           locks: [String: Int]? = nil, grants: [DeadCellsLiveObservation.RuneGrant] = [],
                           loadout: [DeadCellsLiveObservation.LoadoutItem] = [], scene: Int = 0,
                           wardrobe: DeadCellsLiveObservation.WardrobeWitness? = nil, dlc: [String] = [],
                           catalog: DeadCellsLiveCatalog = .init(rows: [:], names: [:]),
                           preEntry: MetricPreEntry? = nil) -> DeadCellsLiveState {
    let rows = DeadCellsLiveFields.fields.compactMap { field in
        values[field.id].map { DeadCellsLiveObservation.Row(field: field, value: $0,
                                                editable: DeadCellsLiveFields.editableFields.contains(field.id)) }
    }
    let observation = DeadCellsLiveObservation(sequence: 1, runID: run, metricLocks: locks, metricOwner: metricOwner,
        rows: rows, permanentRunes: .init(profileGeneration: profile, grants: grants), loadout: loadout,
        collectorSelection: nil, wardrobeWitness: wardrobe, ammunition: [:], mutations: [], ownedDLC: dlc,
        encounter: .init(sceneID: scene, levelID: "-", remainingEnemies: nil, totalEnemies: nil, mapRevealed: false, shopRerollAvailable: false),
        spawnedItem: nil, spawnedLevel: nil, outcome: "-", detail: "-", blueprintDiscovery: nil)
    return .ready(observation, pid: pid, catalog: catalog, preEntry: preEntry)
}


/// Build the exact production Workbench reports once with the portable Worker
/// fixture. The mounted Core consumes the real wire shape without compiling
/// Worker implementation types into the Core UI harness.
func deadCellsLayoutReports() -> [String: [String: Any]] {
    var reports: [String: [String: Any]] = [:]
    func report(_ name: String, _ state: DeadCellsLiveState) {
        reports[name] = DeadCellsPackWorkbench(live: state, desired: [:], waiting: false,
                                               descriptions: [:], statusKey: nil).report
    }
    report("noRunes", deadCellsFixtureState())
    report("emptyGrants", deadCellsFixtureState(profile: 50))
    let runeCatalog = DeadCellsLiveCatalog(rows: ["item": [
        ["id": "vine", "name": "Vine Rune"], ["id": "teleport", "name": "Teleportation Rune"],
        ["id": "ram", "name": "Ram Rune"],
    ]], names: [:])
    report("grants", deadCellsFixtureState(profile: 50, grants: [
        .init(id: "vine", available: true, owned: false, active: false),
        .init(id: "teleport", available: true, owned: true, active: false),
        .init(id: "ram", available: false, owned: false, active: false),
    ], catalog: runeCatalog))
    let equipmentCatalog = DeadCellsLiveCatalog(rows: ["item": [
        ["id": "QuickSword", "name": "Balanced Blade", "group": 4, "droppable": true],
        ["id": "WolfTrap", "name": "Wolf Trap", "group": 3, "droppable": true],
    ]], names: [:])
    var equipment: [DeadCellsLiveObservation.LoadoutItem] = [
        .init(slot: "weapon1", token: 71, itemID: "QuickSword", level: 3, affixes: ["QualityUp"], inactiveAffixes: [], compatibleAffixes: []),
        .init(slot: "skill1", token: 72, itemID: "WolfTrap", level: 6, affixes: [], inactiveAffixes: [], compatibleAffixes: []),
    ]
    report("equipment", deadCellsFixtureState(loadout: equipment, catalog: equipmentCatalog))
    equipment[1] = .init(slot: "skill1", token: 73, itemID: "WolfTrap", level: 7, affixes: [], inactiveAffixes: [], compatibleAffixes: [])
    report("replacement", deadCellsFixtureState(loadout: equipment, catalog: equipmentCatalog))
    report("acquisition", deadCellsFixtureState(run: 92, scene: 37, catalog: equipmentCatalog))
    report("noAcquisition", deadCellsFixtureState(run: 92, scene: 37))
    return reports
}
