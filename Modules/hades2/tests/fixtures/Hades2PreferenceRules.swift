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

        try checkRetiredWorldFields(URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true))
    }

    static func checkRetiredWorldFields(_ directory: URL) throws {
        let retired = [
            "nextRoomReward": "WeaponUpgrade", "nextRoomRewardToken": "reward-token",
            "nextOccurrenceTarget": "npc:Nemesis", "nextOccurrenceToken": "occurrence-token",
        ]
        func clean(_ fields: Fields) -> Bool {
            Set(fields.keys).isDisjoint(with: retired.keys) && fields["gameSpeed"] as? Double == 1.75
        }
        let versions = Hades2Preferences.versions
        let defaults = Hades2Preferences.normalize([:], versions.upperBound)
        precondition(Set(defaults.keys).isDisjoint(with: retired.keys))

        var payload: Fields = retired
        payload["gameSpeed"] = 1.75
        let desired = VersionedDocumentStore(path: directory.appendingPathComponent("desired-state.json"), versions: versions)
        for version in [3, 4, 8, 9, 11, 12, 13, versions.upperBound] {
            var raw = payload
            raw["schemaVersion"] = version
            let bytes = try JSONSerialization.data(withJSONObject: raw) + Data("\r\n".utf8)
            try bytes.write(to: desired.path)
            let opened = try desired.load()!
            let unchanged = try Data(contentsOf: desired.path)
            precondition(opened.version == version && unchanged == bytes)
            let normalized = Hades2Preferences.normalize(opened.document, opened.version)
            precondition(clean(normalized), "Desired schema \(version) kept obsolete world intent or lost game speed")
            try desired.save(normalized)
            let saved = try desired.load()!
            precondition(saved.version == versions.upperBound && clean(saved.document))
        }

        let profiles = ProfileStore(root: directory.appendingPathComponent("profiles"),
            versions: 3...7, payloadKey: "desired", slugLength: 24,
            payloadVersion: ("desiredSchemaVersion", versions.upperBound), normalize: Hades2Preferences.normalize)
        _ = try profiles.save("current", payload: payload)
        let written = try BackendFiles.json(Data(contentsOf: profiles.path("current")))
        precondition(written["schemaVersion"] as? Int == 7 && written["desiredSchemaVersion"] as? Int == versions.upperBound)
        let current = try profiles.load("current")
        precondition(clean(written["desired"] as! Fields) && clean(current["desired"] as! Fields))

        let path = profiles.path("legacy")
        let legacy: Fields = ["schemaVersion": 6, "desiredSchemaVersion": 11, "name": "legacy",
                              "updatedAt": "2026-11-09T00:00:00Z", "desired": payload]
        let bytes = try JSONSerialization.data(withJSONObject: legacy) + Data("\r\n".utf8)
        try bytes.write(to: path)
        let loaded = try profiles.load("legacy")
        let unchanged = try Data(contentsOf: path)
        precondition(clean(loaded["desired"] as! Fields) && unchanged == bytes)
        print("Hades II offline world fields: defaults, eight desired versions, current profile and unchanged legacy profile")
    }
}
