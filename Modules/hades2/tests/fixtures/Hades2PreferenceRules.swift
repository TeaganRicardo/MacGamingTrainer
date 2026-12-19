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
        let stats = clean["statLocks"] as! Fields
        precondition(Set(stats.keys) == ["grasp", "enemyHealth"] && stats["grasp"] as? Int == 30
                     && stats["enemyHealth"] as? Double == 175.5, "\(stats)")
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
        let actual = try JSONSerialization.data(withJSONObject: rerolls, options: [.sortedKeys])
        let expected = try JSONSerialization.data(withJSONObject: current, options: [.sortedKeys])
        precondition(actual == expected)

        let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        try checkRetiredWorldFields(directory)
        try checkDesiredSchemaBoundary(directory)
        try checkCompatibleReplay(directory)
    }

    static func checkCompatibleReplay(_ directory: URL) throws {
        // The malformed pre-versioned document used by the old fake connection.
        let original = Data("""
            {"gardenQoL":true,"resourceLocks":{"Money":"oops"},"elementLocks":{"Fire":"oops"},
            "statLocks":{"grasp":12.5},"rerollsLock":2.9}
            """.utf8) + Data("\r\n".utf8)
        let store = VersionedDocumentStore(path: directory.appendingPathComponent("compatible.json"),
                                           versions: Hades2Preferences.versions)
        try original.write(to: store.path)
        let opened = try store.load()!
        precondition(opened.version == 0)
        let desired = Hades2Preferences.normalize(opened.document, opened.version)
        precondition(desired["gardenQoL"] == nil)
        for key in ["resourceLocks", "elementLocks", "statLocks"] {
            precondition((desired[key] as! Fields).isEmpty, key)
        }
        precondition(desired["rerollsLock"] is NSNull)

        let disabled = Dictionary(uniqueKeysWithValues: Hades2Preferences.toggles.map { ($0, false) })
        var observed: Fields = [
            "capabilities": ["setFeature": true, "setStats": true, "setResource": true,
                             "setElements": true, "setRerolls": true],
            "desiredFeatures": disabled, "statAvailable": ["grasp": true],
            "stats": ["grasp": ["value": 20, "locked": false] as Fields],
            "resources": [["id": "Money", "count": 7, "locked": false] as Fields],
            "elements": [["id": "Fire", "count": 1, "locked": false] as Fields],
            "rerolls": 2, "rerollsLocked": false,
            "damageMultiplier": 1, "moneyMultiplier": 2, "resourceMultiplier": 2,
            "boonRarity": ["target": "Heroic", "multiplier": 100, "forceLegendary": false, "forceDuo": false] as Fields,
        ]
        let forced = Hades2DesiredReconciler.executableCalls(desired: desired, observed: observed, forceFull: true)
        precondition(Set(forced.map(\.command)) == [
            "set_feature", "set_boon_rarity", "set_gathering_probabilities", "set_chaos_gate_probability",
        ], "\(forced)")
        precondition(Hades2DesiredReconciler.executableCalls(desired: desired, observed: observed, forceFull: false).isEmpty)

        var compatible = opened.document
        compatible["godMode"] = true
        let wanted = Hades2Preferences.normalize(compatible, opened.version)
        let calls = Hades2DesiredReconciler.executableCalls(desired: wanted, observed: observed, forceFull: false)
        precondition(calls.count == 1 && calls[0].command == "set_feature", "\(calls)")
        precondition(Hades2DesiredReconciler.objectsEqual(calls[0].params, ["feature": "invincibility", "value": true]))
        let notApplied = Hades2DesiredReconciler.evaluate(desired: wanted, after: observed, executedBatch: true)
        precondition(!notApplied.confirmed && notApplied.mismatches == ["feature:invincibility"])
        observed["desiredFeatures"] = disabled.merging(["invincibility": true]) { _, current in current }
        let accepted = Hades2DesiredReconciler.evaluate(desired: wanted, after: observed, executedBatch: true)
        precondition(accepted.confirmed && accepted.mismatches.isEmpty)
        precondition(Hades2DesiredReconciler.executableCalls(desired: wanted, observed: observed, forceFull: false).isEmpty)
        let unchanged = try Data(contentsOf: store.path)
        precondition(unchanged == original)
        print("Hades II compatible input: invalid locks excluded from forced replay, alias plan and fake readback verified")
    }

    static func checkDesiredSchemaBoundary(_ directory: URL) throws {
        let versions = Hades2Preferences.versions
        let root = directory.appendingPathComponent("schemas", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        let path = root.appendingPathComponent("desired-state.json")
        let newer = VersionedDocumentStore(path: path, versions: versions, quarantineCorrupt: true)
        let future = versions.upperBound + 1
        let opaque = Data("{\"schemaVersion\":\(future), \"godMode\":true,\"unowned\":123456789012345678901}\r\n".utf8)
        try opaque.write(to: path)

        let defaults = Hades2Preferences.normalize([:], versions.upperBound)
        let set = try Hades2Preferences.applying(.setDesired, ["feature": "invincibility", "value": true], to: defaults)
        let reset = try Hades2Preferences.applying(.resetDesired, [:], to: set)
        let operations: [() throws -> Void] = [
            { _ = try newer.load() }, { try newer.save(set) }, { try newer.save(reset) },
        ]
        for operation in operations {
            do {
                try operation()
                preconditionFailure("newer desired-state format was accepted")
            } catch BackendStorageError.unsupportedVersion(let version) {
                precondition(version == future)
            }
            let unchanged = try Data(contentsOf: path)
            precondition(unchanged == opaque, "future desired-state bytes changed")
        }
        let afterFuture = try FileManager.default.contentsOfDirectory(atPath: root.path)
        precondition(!afterFuture.contains { $0.contains(".corrupt-") }, "future schema was treated as corruption")

        for (label, json) in [("string", "\"14\""), ("null", "null"), ("bool", "true")] {
            let filename = "invalid-\(label).json"
            let invalid = VersionedDocumentStore(path: root.appendingPathComponent(filename),
                versions: versions, quarantineCorrupt: true)
            let bytes = Data("{\"schemaVersion\":\(json), \"godMode\":true}\r\n".utf8)
            try bytes.write(to: invalid.path)
            let load = try invalid.load()
            precondition(load == nil && !FileManager.default.fileExists(atPath: invalid.path.path), label)
            let files = try FileManager.default.contentsOfDirectory(atPath: root.path)
            let quarantined = files.filter { $0.hasPrefix(filename + ".corrupt-") }
            precondition(quarantined.count == 1, label)
            let preserved = try Data(contentsOf: root.appendingPathComponent(quarantined[0]))
            precondition(preserved == bytes, label)
        }
        print("Hades II durable schema: future reads, edits and resets refused; three invalid version types quarantined byte-for-byte")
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
