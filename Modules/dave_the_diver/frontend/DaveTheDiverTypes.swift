import Foundation

/// Unity can replace the room, player, equipment or service report while
/// the host is in the background and the process lifetime stays the same.
struct DaveScene: Equatable {
    let generation: UInt32
    let region: Int

    init?(_ payload: [String: Any]) {
        guard let raw = payload["generation"] as? Int, let generation = UInt32(exactly: raw),
              let region = payload["region"] as? Int, (0...3).contains(region) else { return nil }
        self.generation = generation
        self.region = region
    }

    var ready: Bool { region != 0 }
}

enum DaveShortcut: String {
    case oxygen, damage, ammo, infiniteDrones, infiniteTraps, weightless, stealth, perfectCatch
    case infiniteWasabi, infiniteStamina, patientCustomers, keepMenuPortions
    case autoHarpoon, freezeFish, infiniteItems
    case moneyMultiplier, itemMultiplier, noMaterialConsume, perfectServiceResult, fishFarmIgnoreDensity
    case decreaseGameSpeed, increaseGameSpeed, disableAll
}
