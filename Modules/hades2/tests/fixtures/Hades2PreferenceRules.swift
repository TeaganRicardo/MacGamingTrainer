import Foundation

@main struct Hades2PreferenceRules {
    typealias Fields = [String: Any]

    static func main() throws {
        let raw: Fields = [
            "statLocks": ["grasp": 30.0, "enemyHealth": 175.5, "dodge": 101, "unknown": 5, "crit": Double.nan],
            "vitalLocks": ["health": ["current": 120, "max": 160, "ignored": 1], "mana": ["current": 0, "max": 90],
                           "armor": ["current": 25, "max": 999], "broken-health": ["current": 1, "max": 1]],
            "resourceLocks": ["Money": 999, "MetaCurrency": 12.0, "bad-string": "oops", "bad-float": 2.5,
                              "bad-negative": -1, "bad-bool": true, "": 4] as Fields,
            "rerollsLock": 7.0, "elementLocks": ["Fire": 8, "Aether": 3.0, "Void": 2, "Water": "oops"] as Fields,
            "nextRoomReward": "WeaponUpgrade",
        ]
        let clean = Hades2Preferences.normalize(raw, 14)
        precondition((clean["statLocks"] as! NSDictionary).isEqual(to: ["grasp": 30, "enemyHealth": 175.5]), "\(clean)")
        precondition(clean["vitalLocks"] as? [String: [String: Double]] == [
            "health": ["current": 120, "max": 160], "mana": ["current": 0, "max": 90], "armor": ["current": 25],
        ])
        precondition(clean["resourceLocks"] as? [String: Int] == ["Money": 999, "MetaCurrency": 12])
        precondition(clean["rerollsLock"] as? Int == 7)
        precondition(clean["elementLocks"] as? [String: Int] == ["Fire": 8, "Aether": 3])
        precondition(clean["nextRoomReward"] == nil && clean["nextRoomRewardToken"] == nil)

        let partial = Hades2Preferences.normalize(["vitalLocks": ["health": ["current": 50],
            "mana": ["current": 10], "armor": ["current": 5]]], 14)
        precondition(partial["vitalLocks"] as? [String: [String: Double]] == ["armor": ["current": 5]])
        let invalid = Hades2Preferences.normalize([
            "statLocks": ["grasp": 30.5, "enemyHealth": 9],
            "vitalLocks": ["health": ["current": 0, "max": 100], "mana": ["current": 20, "max": Double.infinity],
                           "armor": ["current": -1]],
            "resourceLocks": ["Money": 1_000_000], "rerollsLock": 2.9, "elementLocks": ["Earth": 1_000_000],
        ], 14)
        for key in ["statLocks", "vitalLocks", "resourceLocks", "elementLocks"] {
            precondition((invalid[key] as? Fields)?.isEmpty == true, key)
        }
        precondition(invalid["rerollsLock"] is NSNull)

        let toggles: Fields = ["gardenQoL": true, "infiniteMoney": true, "infiniteRerolls": true,
                               "resourceLocks": ["Money": 25, "Ore": 7], "rerollsLock": 3]
        let old = Hades2Preferences.normalize(toggles, 9)
        precondition(old["gardenQoL"] == nil && old["mature_garden"] == nil)
        precondition(old["infiniteMoney"] as? Bool == false && old["infiniteRerolls"] as? Bool == false)
        precondition(old["resourceLocks"] as? [String: Int] == ["Money": 25, "Ore": 7] && old["rerollsLock"] as? Int == 3)
        let current = Hades2Preferences.normalize(toggles, 14)
        precondition(current["resourceLocks"] as? [String: Int] == ["Ore": 7] && current["rerollsLock"] is NSNull)
        let enabled = try Hades2Preferences.applying(.setDesired, ["feature": "infiniteMoney", "value": true], to: old)
        let rerolls = try Hades2Preferences.applying(.setDesired, ["feature": "infiniteRerolls", "value": true], to: enabled)
        precondition(NSDictionary(dictionary: rerolls).isEqual(to: current))
    }
}
