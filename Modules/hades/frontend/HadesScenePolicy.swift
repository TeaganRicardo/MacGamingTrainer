/// Scene-dependent parts of action admission. The model separately checks
/// target ownership, pending work and command availability before sending.
struct HadesScenePolicy {
    static let temporaryReset = "hades.warning.runOwnedReset"
    static let rewardReset = "hades.warning.spawnedRewardReset"
    let scene: String
    var isHub: Bool { scene == "house" || scene == "courtyard" }

    func allowsReward(hasWorld: Bool) -> Bool { hasWorld ? scene == "run" : isHub }
    func warning(runOwned: Bool, key: String = Self.temporaryReset) -> String? {
        runOwned && isHub ? key : nil
    }

    static func isEquipment(_ kind: String) -> Bool {
        kind == "keepsake" || kind == "companion"
    }
}
