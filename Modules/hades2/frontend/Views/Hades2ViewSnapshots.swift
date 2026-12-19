import Foundation

// Track live values separately from editable drafts in the Run Values section.
struct Hades2ViewConnectionSnapshot: Equatable {
    let connected: Bool
    let money: Double?
    let rerolls: Double?
    let health: Double?
    let maxHealth: Double?
    let mana: Double?
    let maxMana: Double?
    let armor: Double?
    let spellCharge: Double?
    let biomeTime: Double?
}

struct Hades2ViewStatSnapshot: Equatable {
    let connected: Bool
    let grasp: Double?
    let dodge: Double?
    let crit: Double?
    let chargeSpeed: Double?
    let moveSpeed: Double?
    let sprintSpeed: Double?
    let dashSpeed: Double?
    let attackSpeed: Double?
    let manaRegen: Double?
    let enemyDamage: Double?
    let enemyHealth: Double?
    let targets: [String: Double]
    let boonValues: [Hades2BoonStat: Double]
}
