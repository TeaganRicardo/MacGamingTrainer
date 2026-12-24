import Foundation

/// Game Speed bounds. The backend checks the same range in `adapter.py`.
enum DeadCellsGameSpeed {
    static let range = 0.25...3.0
    static let defaultValue = 1.0
    static let step = 0.1

    static func text(_ value: Double) -> String {
        String(format: "%.1f", value)
    }
}

enum DeadCellsLocalMultiplier: String, CaseIterable {
    case movementSpeed, damageMultiplier

    static let range = 0.25 ... 3.0
}

extension DeadCellsWorkbenchMultiplier {
    init(_ field: DeadCellsLocalMultiplier) {
        switch field {
        case .movementSpeed: self = .movementSpeed
        case .damageMultiplier: self = .damageMultiplier
        }
    }
}

enum DeadCellsRequest {
    case status
    case restoreDesired([String: Any])
    case setInfiniteHealth(Bool)
    case setGameSpeed(Double)
    case setLocalMultiplier(DeadCellsLocalMultiplier, Double)
    case setCellsMultiplier(Int)
    case setDropChance(field: String, value: Int)
    case setDesiredToggle(field: String, value: Bool)
    case disableAll
    case listProfiles
    case saveProfile(name: String, shortcuts: [String: Any])
    case loadProfile(name: String)
    case deleteProfile(name: String)
    case diagnostics
    /// Only `liveState` may connect. `liveObserve` is the read that Core's restart lock still allows.
    case liveLaunch, liveState, liveReadOnlyState, liveObserve, liveDisable, liveResetAll
    case liveApplyPreferences(pid: Int32, runID: Int)
    case liveSet(field: String, value: Any)
    case liveAmmo(runID: Int, slot: String, token: Int, value: Int)
    case liveEncounter(action: String, runID: Int, sceneID: Int, exitID: String?)
    case workshopCatalog(source: URL)
    case workshopPreview(source: URL, changes: [String: Any])
    case liveAddScroll(runID: Int)
    case liveRefillFlasks(runID: Int)
    case liveRefreshShop(runID: Int, sceneID: Int)
    case liveRestockShop(runID: Int, sceneID: Int)
    case liveGearLevel(runID: Int, slot: String, token: Int, level: Int)
    case liveGearQuality(runID: Int, slot: String, token: Int, quality: Int)
    case liveReforge(runID: Int, slot: String, token: Int)
    case liveMakeLegendary(runID: Int, slot: String, token: Int)
    case liveSpawnEquipment(runID: Int, sceneID: Int, id: String, level: Int, quality: Int)
    case liveMutation(action: String, runID: Int, id: String)
    case liveResetMutations(runID: Int)
    case liveWearOutfit(runID: Int, generation: Int, id: String)
    case liveWearHead(runID: Int, generation: Int, id: String)
    case liveGrantRune(runID: Int, profileGeneration: Int, runeID: String)
    case liveCompleteCollector(runID: Int, profileGeneration: Int, menuID: Int, id: String)
    case liveBlueprintDiscovery(runID: Int, profileGeneration: Int, id: String)
    case liveAffix(action: String, runID: Int, slot: String, token: Int, id: String)
    case exportWorkshop(source: URL, destination: URL, changes: [String: Any])

    var command: DeadCellsCommand {
        switch self {
        case .status: .status
        case .restoreDesired: .restoreDesired
        case .setInfiniteHealth, .setGameSpeed, .setLocalMultiplier, .setCellsMultiplier, .setDesiredToggle, .setDropChance: .setDesired
        case .disableAll: .disableAll
        case .listProfiles: .listProfiles
        case .saveProfile: .saveProfile
        case .loadProfile: .loadProfile
        case .deleteProfile: .deleteProfile
        case .diagnostics: .diagnostics
        case .liveLaunch: .liveLaunch
        case .liveState, .liveReadOnlyState: .liveState
        case .liveObserve: .liveObserve
        case .liveDisable, .liveResetAll: .liveDisable
        case .liveApplyPreferences: .liveApplyPreferences
        case .liveSet, .liveAmmo: .liveSet
        case .liveEncounter: .liveEncounter
        case .workshopCatalog, .workshopPreview: .workshopCatalog
        case .liveAddScroll: .liveAddScroll
        case .liveRefillFlasks: .liveRefillFlasks
        case .liveRefreshShop: .liveRefreshShop
        case .liveRestockShop: .liveRestockShop
        case .liveGearLevel: .liveGearLevel
        case .liveGearQuality: .liveGearQuality
        case .liveReforge: .liveReforge
        case .liveMakeLegendary: .liveMakeLegendary
        case .liveSpawnEquipment: .liveSpawnEquipment
        case .liveMutation: .liveMutation
        case .liveResetMutations: .liveResetMutations
        case .liveWearOutfit: .liveOutfit
        case .liveWearHead: .liveHead
        case .liveGrantRune: .liveGrantRune
        case .liveCompleteCollector: .liveCompleteCollector
        case .liveBlueprintDiscovery: .liveBlueprintDiscovery
        case .liveAffix: .liveAffix
        case .exportWorkshop: .exportWorkshop
        }
    }

    var params: [String: Any] {
        switch self {
        case .restoreDesired(let settings):
            return settings
        case .setInfiniteHealth(let value):
            return ["feature": DeadCellsCheats.infiniteHealth.id, "value": value]
        case .setDesiredToggle(let field, let value):
            return ["feature": field, "value": value]
        case .liveResetAll:
            return ["resetDesired": true]
        case .liveApplyPreferences(let pid, let runID):
            return ["pid": pid, "runId": runID]
        case .liveReadOnlyState:
            return ["readOnly": true]
        case .setDropChance(let field, let value):
            return ["feature": field, "value": value]
        case .setGameSpeed(let value):
            return ["feature": DeadCellsCheats.gameSpeed.id, "value": value]
        case .setLocalMultiplier(let field, let value):
            return ["feature": field.rawValue, "value": value]
        case .setCellsMultiplier(let value):
            return ["feature": "cellsMultiplier", "value": value]
        case .saveProfile(let name, let shortcuts):
            return ["name": name, "shortcuts": shortcuts]
        case .loadProfile(let name), .deleteProfile(let name):
            return ["name": name]
        case .exportWorkshop(let source, let destination, let changes):
            return ["source": source.path, "destination": destination.path, "changes": changes]
        case .liveAmmo(let runID, let slot, let token, let value):
            return ["field": "ammo", "runId": runID, "slot": slot, "token": token, "value": value]
        case .liveSet(let field, let value):
            return ["field": field, "value": value]
        case .liveEncounter(let action, let runID, let sceneID, let exitID):
            var params: [String: Any] = ["action": action, "runId": runID, "sceneId": sceneID]
            if let exitID { params["id"] = exitID }
            return params
        case .liveMutation(let action, let runID, let id):
            return ["action": action, "runId": runID, "id": id]
        case .liveAffix(let action, let runID, let slot, let token, let id):
            return ["action": action, "runId": runID, "slot": slot, "token": token, "id": id]
        case .liveAddScroll(let runID):
            return ["runId": runID]
        case .liveRefillFlasks(let runID):
            return ["runId": runID]
        case .liveRefreshShop(let runID, let sceneID), .liveRestockShop(let runID, let sceneID):
            return ["runId": runID, "sceneId": sceneID]
        case .liveGearLevel(let runID, let slot, let token, let level):
            return ["runId": runID, "slot": slot, "token": token, "level": level]
        case .liveGearQuality(let runID, let slot, let token, let quality):
            return ["runId": runID, "slot": slot, "token": token, "quality": quality]
        case .liveSpawnEquipment(let runID, let sceneID, let id, let level, let quality):
            return ["runId": runID, "sceneId": sceneID, "id": id, "level": level, "quality": quality]
        case .liveReforge(let runID, let slot, let token), .liveMakeLegendary(let runID, let slot, let token):
            return ["runId": runID, "slot": slot, "token": token]
        case .liveResetMutations(let runID):
            return ["runId": runID]
        case .liveWearOutfit(let runID, let generation, let id), .liveWearHead(let runID, let generation, let id):
            return ["runId": runID, "generation": generation, "id": id]
        case .liveGrantRune(let runID, let generation, let runeID):
            return ["runId": runID, "profileGeneration": generation, "runeId": runeID]
        case .liveBlueprintDiscovery(let runID, let generation, let id):
            return ["runId": runID, "profileGeneration": generation, "action": "discover", "id": id]
        case .liveCompleteCollector(let runID, let generation, let menuID, let id):
            return ["runId": runID, "profileGeneration": generation, "menuID": menuID, "id": id]
        case .workshopCatalog(let source):
            return ["source": source.path]
        case .workshopPreview(let source, let changes):
            return ["source": source.path, "preview": changes]
        case .status, .disableAll, .listProfiles, .diagnostics, .liveLaunch, .liveState, .liveObserve, .liveDisable:
            return [:]
        }
    }
}
