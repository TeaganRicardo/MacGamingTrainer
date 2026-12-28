import Foundation
import XCTest

final class Hades2PreferenceTests: XCTestCase {
    typealias Fields = [String: Any]

    func testDurablePreferenceNormalization() throws {
        let raw: Fields = [
            "statLocks": ["grasp": 30.0, "enemyHealth": 175.5, "dodge": 101, "unknown": 5, "crit": Double.nan],
            "vitalLocks": ["health": ["current": 120, "max": 160, "ignored": 1], "mana": ["current": 0, "max": 90],
                           "armor": ["current": 25, "max": 999], "broken-health": ["current": 1, "max": 1]],
            "resourceLocks": ["Money": 999, "MetaCurrency": 12.0, "bad-string": "oops", "bad-float": 2.5,
                              "bad-negative": -1, "bad-bool": true, "": 4] as Fields,
            "rerollsLock": 7.0, "elementLocks": ["Fire": 8, "Aether": 3.0, "Void": 2, "Water": "oops"] as Fields,
            "nextRoomReward": "WeaponUpgrade",
        ]
        let clean = try Hades2Preferences.normalize(raw, 14)
        let stats = clean["statLocks"] as! Fields
        XCTAssertTrue(Set(stats.keys) == ["grasp", "enemyHealth"] && stats["grasp"] as? Int == 30
                     && stats["enemyHealth"] as? Double == 175.5, "\(stats)")
        XCTAssertTrue(clean["vitalLocks"] as? [String: [String: Double]] == [
            "health": ["current": 120, "max": 160], "mana": ["current": 0, "max": 90], "armor": ["current": 25],
        ])
        XCTAssertTrue(clean["resourceLocks"] as? [String: Int] == ["Money": 999, "MetaCurrency": 12])
        XCTAssertTrue(clean["rerollsLock"] as? Int == 7)
        XCTAssertTrue(clean["elementLocks"] as? [String: Int] == ["Fire": 8, "Aether": 3])
        XCTAssertTrue(clean["nextRoomReward"] == nil && clean["nextRoomRewardToken"] == nil)

        let partial = try Hades2Preferences.normalize(["vitalLocks": ["health": ["current": 50],
            "mana": ["current": 10], "armor": ["current": 5]]], 14)
        XCTAssertTrue(partial["vitalLocks"] as? [String: [String: Double]] == ["armor": ["current": 5]])
        let invalid = try Hades2Preferences.normalize([
            "statLocks": ["grasp": 30.5, "enemyHealth": 9],
            "vitalLocks": ["health": ["current": 0, "max": 100], "mana": ["current": 20, "max": Double.infinity],
                           "armor": ["current": -1]],
            "resourceLocks": ["Money": 1_000_000], "rerollsLock": 2.9, "elementLocks": ["Earth": 1_000_000],
        ], 14)
        for key in ["statLocks", "vitalLocks", "resourceLocks", "elementLocks"] {
            XCTAssertTrue((invalid[key] as? Fields)?.isEmpty == true, key)
        }
        XCTAssertTrue(invalid["rerollsLock"] is NSNull)

        let toggles: Fields = ["gardenQoL": true, "infiniteMoney": true, "infiniteRerolls": true,
                               "resourceLocks": ["Money": 25, "Ore": 7], "rerollsLock": 3]
        let old = try Hades2Preferences.normalize(toggles, 9)
        XCTAssertTrue(old["gardenQoL"] == nil && old["mature_garden"] == nil)
        XCTAssertTrue(old["infiniteMoney"] as? Bool == false && old["infiniteRerolls"] as? Bool == false)
        XCTAssertTrue(old["resourceLocks"] as? [String: Int] == ["Money": 25, "Ore": 7] && old["rerollsLock"] as? Int == 3)
        let historical14 = try Hades2Preferences.normalize(toggles, 14)
        XCTAssertTrue(historical14["resourceLocks"] as? [String: Int] == ["Ore": 7] && historical14["rerollsLock"] is NSNull)
        let enabled = try Hades2Preferences.applying(.setDesired, ["feature": "infiniteMoney", "value": true], to: old)
        let rerolls = try Hades2Preferences.applying(.setDesired, ["feature": "infiniteRerolls", "value": true], to: enabled)
        let actual = try JSONSerialization.data(withJSONObject: rerolls, options: [.sortedKeys])
        let expected = try JSONSerialization.data(withJSONObject: historical14, options: [.sortedKeys])
        XCTAssertTrue(actual == expected)

        // v15 and later refuse malformed/out-of-bounds/inconsistent/unknown fields fail-closed.
        let current = Hades2Preferences.versions.upperBound
        let rejectedPayloads: [Fields] = [
            ["invincibility": 1],
            ["gameSpeed": 10.5],
            ["gameSpeed": true],
            ["boonRarity": ["target": "Mythic", "forceLegendary": false, "forceDuo": false]],
            ["statLocks": ["grasp": 30.5]],
            ["statLocks": ["enemyHealth": 9]],
            ["vitalLocks": ["health": ["current": 50, "max": 40]]],
            ["vitalLocks": ["health": ["current": 50]]],
            ["resourceLocks": ["": 1]],
            ["resourceLocks": ["Money": 1_000_000]],
            ["elementLocks": ["Void": 1]],
            ["elementLocks": ["Fire": "oops"]],
            ["gatheringProbabilities": ["fish": 101]],
            ["chaosGateProbability": -1],
            ["rerollsLock": 2.5],
            ["biomeTimerFrozen": "true"],
            ["godMode": true],
            ["unexpectedKey": true],
        ]
        for bad in rejectedPayloads {
            XCTAssertThrowsError(try Hades2Preferences.normalize(bad, 15))
            XCTAssertThrowsError(try Hades2Preferences.normalize(bad, current), "\(bad)") { error in
                XCTAssertEqual(error as? BackendStorageError, .invalidPayload)
            }
        }
    }

    func testHistoricalPercentagesAndCurrentBounds() throws {
        try withScratch(checkPercentageCompatibility)
    }

    func testCompatibleReplayKeepsLegacyBytes() throws {
        try withScratch(checkCompatibleReplay)
    }

    func testRetiredWorldFieldsDoNotReappear() throws {
        try withScratch(checkRetiredWorldFields)
    }

    func testHistoricalProfileFixtureDesiredPayloads() throws {
        try withScratch { directory in
            let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("fixtures/profiles")
            // Independent expectations from the saved profile formats, not from the current normalizer.
            let cases: [(String, Int, Bool, Double, Double, Bool)] = [
                ("profile-v3-0.1", 3, true, 2, 3, true),
                ("profile-v4-desired-v3", 3, true, 1, 4, true),
                ("profile-v4-desired-v4", 4, false, 1, 5, true),
                ("profile-v5-desired-v4", 4, true, 1, 2, false),
                ("profile-v6-desired-v13", 13, true, 3, 2, false),
            ]
            var envelopeVersions = Set<Int>()
            for (file, version, invincible, damage, money, moneyEnabled) in cases {
                let original = try Data(contentsOf: fixtures.appendingPathComponent(file + ".json"))
                let document = try BackendFiles.json(original)
                let name = try XCTUnwrap(document["name"] as? String)
                envelopeVersions.insert(try XCTUnwrap(BackendFiles.integer(document["schemaVersion"])))
                let desired = try XCTUnwrap(document["desired"] as? Fields)
                let canonical = try canonicalDesired(desired, version: version, directory: directory)
                XCTAssertEqual(canonical["invincibility"] as? Bool, invincible, name)
                XCTAssertEqual(canonical["damageMultiplier"] as? Double, damage, name)
                XCTAssertEqual(canonical["moneyMultiplier"] as? Double, money, name)
                XCTAssertEqual(canonical["moneyMultiplierEnabled"] as? Bool, moneyEnabled, name)
                XCTAssertTrue(Set(canonical.keys).isDisjoint(with: ["godMode", "gardenQoL", "damageEnabled",
                    "nextRoomReward", "nextRoomRewardToken", "nextOccurrenceTarget", "nextOccurrenceToken"]), name)

                // The full Worker test exercises Hades2Profiles' private envelope and shortcut
                // migration. Here the independently known version for pre-v5 envelopes lets
                // the portable ProfileStore test use the original fixture bytes without
                // reproducing the Worker's inference logic or its platform dependencies.
                let profiles = ProfileStore(root: directory.appendingPathComponent(file),
                    versions: 3...7, payloadKey: "desired", slugLength: 24,
                    payloadVersion: ("desiredSchemaVersion", Hades2Preferences.versions.upperBound),
                    migrate: { raw, outer in
                        guard outer < 5 else { return raw }
                        var envelope = raw
                        envelope["desiredSchemaVersion"] = version
                        return envelope
                    }, normalize: Hades2Preferences.normalize)
                try FileManager.default.createDirectory(at: profiles.root, withIntermediateDirectories: true)
                let path = profiles.path(name)
                try original.write(to: path)
                let loaded = try XCTUnwrap(try profiles.load(name)["desired"] as? Fields)
                try assertSameDesired(loaded, canonical, label: name)
                XCTAssertEqual(try Data(contentsOf: path), original, name)
            }
            XCTAssertEqual(envelopeVersions, Set(3..<7))
        }
    }

    func testProfileNestedSchemaBoundaries() throws {
        enum FutureVersion: Error, Equatable { case field(String, String) }
        try withScratch { directory in
            let current = Hades2Preferences.versions.upperBound
            let profiles = ProfileStore(root: directory.appendingPathComponent("profiles"),
                versions: 3...7, payloadKey: "desired", slugLength: 24,
                payloadVersion: ("desiredSchemaVersion", current), quarantineCorrupt: true,
                futureError: { FutureVersion.field($0, $1) }, normalize: Hades2Preferences.normalize)
            try FileManager.default.createDirectory(at: profiles.root, withIntermediateDirectories: true)
            let updated = "2026-09-23T00:00:00+0000"
            let legacy: Fields = ["godMode": true, "nextRoomReward": "RoomMoneyDrop"]
            let oldName = "embedded-old"
            let oldPath = profiles.path(oldName)
            let original = try JSONSerialization.data(withJSONObject: ["schemaVersion": 7, "desiredSchemaVersion": 3,
                "name": oldName, "updatedAt": updated, "desired": legacy] as Fields, options: [.sortedKeys])
            try original.write(to: oldPath)
            let loaded = try XCTUnwrap(try profiles.load(oldName)["desired"] as? Fields)
            let canonical = try canonicalDesired(legacy, version: 3, directory: directory)
            try assertSameDesired(loaded, canonical, label: oldName)
            XCTAssertEqual(loaded["invincibility"] as? Bool, true)
            XCTAssertNil(loaded["nextRoomReward"])
            XCTAssertEqual(try Data(contentsOf: oldPath), original)

            // A retired alias is valid migration input, not current authority.
            for payload: Fields in [["godMode": true], ["godMode": true, "invincibility": false]] {
                let normalized = try canonicalDesired(payload, version: 14, directory: directory)
                XCTAssertEqual(normalized["invincibility"] as? Bool, false)
                XCTAssertNil(normalized["godMode"])
            }
            let chord: Fields = ["keyCode": 7, "modifiers": 768, "keyLabel": "X"]
            let currentName = "current-v7"
            _ = try profiles.save(currentName, payload: ["invincibility": true], shortcuts: ["invincibility": chord])
            let currentDocument = try BackendFiles.json(Data(contentsOf: profiles.path(currentName)))
            XCTAssertEqual(Set(currentDocument.keys), ["schemaVersion", "desiredSchemaVersion", "name", "updatedAt", "desired", "shortcuts"])
            XCTAssertEqual(BackendFiles.integer(currentDocument["schemaVersion"]), 7)
            XCTAssertEqual(BackendFiles.integer(currentDocument["desiredSchemaVersion"]), current)
            let savedDesired = try XCTUnwrap(currentDocument["desired"] as? Fields)
            let reopened = try XCTUnwrap(try profiles.load(currentName)["desired"] as? Fields)
            try assertSameDesired(reopened, canonicalDesired(savedDesired, version: current, directory: directory), label: currentName)
            XCTAssertEqual(savedDesired["invincibility"] as? Bool, true)
            XCTAssertNil(savedDesired["godMode"])
            XCTAssertEqual((currentDocument["shortcuts"] as? [String: [String: Any]])?["invincibility"] as? NSDictionary,
                           chord as NSDictionary)

            // A nested future version is opaque even inside every supported
            // historical outer envelope; rejection must precede envelope migration.
            for outer in 3...7 {
                let name = "outer-v\(outer)-future-desired"
                let path = profiles.path(name)
                let future = String(current + 1)
                let bytes = try JSONSerialization.data(withJSONObject: ["schemaVersion": outer,
                    "desiredSchemaVersion": current + 1, "name": name, "updatedAt": updated,
                    "desired": ["future": true]] as Fields, options: [.sortedKeys]) + Data("\r\n".utf8)
                try bytes.write(to: path)
                let row = try XCTUnwrap(try profiles.list().first { $0["name"] as? String == name })
                XCTAssertEqual(row["newerPayloadVersion"] as? String, future, name)
                XCTAssertNil(row["newerSchemaVersion"], name)
                XCTAssertThrowsError(try profiles.load(name), name) {
                    XCTAssertEqual($0 as? FutureVersion, .field("newerPayloadVersion", future), name)
                }
                XCTAssertEqual(try Data(contentsOf: path), bytes, name)
                XCTAssertThrowsError(try profiles.save(name, payload: ["invincibility": false], shortcuts: [:] as Fields), name) {
                    XCTAssertEqual($0 as? FutureVersion, .field("newerPayloadVersion", future), name)
                }
                XCTAssertEqual(try Data(contentsOf: path), bytes, name)
                XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: profiles.root.path)
                    .contains { $0.hasPrefix(path.lastPathComponent + ".corrupt-") }, name)
            }
        }
    }

    private func canonicalDesired(_ payload: Fields, version: Int, directory: URL) throws -> Fields {
        let store = VersionedDocumentStore(path: directory.appendingPathComponent("desired-\(UUID()).json"),
                                           versions: Hades2Preferences.versions)
        var document = payload
        document["schemaVersion"] = version
        let bytes = try JSONSerialization.data(withJSONObject: document, options: [.sortedKeys])
        try bytes.write(to: store.path)
        let opened = try XCTUnwrap(try store.load())
        XCTAssertEqual(opened.version, version)
        XCTAssertEqual(try Data(contentsOf: store.path), bytes)
        var stripped = opened.document
        stripped.removeValue(forKey: "schemaVersion")
        return try Hades2Preferences.normalize(stripped, opened.version)
    }

    private func assertSameDesired(_ actual: Fields, _ expected: Fields, label: String) throws {
        XCTAssertEqual(try JSONSerialization.data(withJSONObject: actual, options: [.sortedKeys]),
                       try JSONSerialization.data(withJSONObject: expected, options: [.sortedKeys]), label)
    }

    private func withScratch(_ body: (URL) throws -> Void) throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("h2-durable-rules-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try body(directory)
    }

    private func checkPercentageCompatibility(_ directory: URL) throws {
        let range = Hades2Preferences.versions
        let seed: Fields = [
            "damageMultiplier": 3.75, "moneyMultiplier": 2, "resourceMultiplier": 100, "damageEnabled": true,
            "statLocks": ["enemyDamage": 150.0, "attackSpeed": 200, "manaCost": 80.1234],
        ]
        for version in [0, 6, 12, 13, 14] {
            let enabled = try Hades2Preferences.normalize(seed, version)
            let disabled = try Hades2Preferences.normalize(seed.merging(["damageEnabled": false]) { _, new in new }, version)
            XCTAssertTrue(enabled["damageMultiplier"] as? Double == 3.75)
            XCTAssertTrue(disabled["damageMultiplier"] as? Double == (version < 13 ? 1.0 : 3.75))
            XCTAssertTrue(enabled["moneyMultiplier"] as? Double == 2 && enabled["resourceMultiplier"] as? Double == 100)
            let locks = enabled["statLocks"] as! Fields
            XCTAssertTrue(locks["enemyDamage"] as? Double == 150.0 && locks["attackSpeed"] as? Double == 200)
            XCTAssertTrue(locks["manaCost"] as? Double == (version < 14 ? nil : 80.1234))
            XCTAssertTrue((enabled["boonRarity"] as? Fields)?["multiplier"] as? Double == 100)
        }
        let currentSeed: Fields = [
            "damageMultiplier": 3.75, "moneyMultiplier": 2, "resourceMultiplier": 100,
            "statLocks": ["enemyDamage": 150.0, "attackSpeed": 200, "manaCost": 80.1234],
        ]
        let currentNormalized = try Hades2Preferences.normalize(currentSeed, range.upperBound)
        XCTAssertTrue(currentNormalized["damageMultiplier"] as? Double == 3.75)
        let v15 = try Hades2Preferences.normalize(currentSeed, 15)
        XCTAssertEqual(v15["damageMultiplierLocked"] as? Bool, true)
        let released = try Hades2Preferences.applying(.setDesired,
            ["feature": "damageMultiplierLocked", "value": false], to: v15)
        XCTAssertEqual(released["damageMultiplier"] as? Double, 3.75)
        XCTAssertEqual(try Hades2Preferences.normalize(released, 16)["damageMultiplierLocked"] as? Bool, false)
        XCTAssertThrowsError(try Hades2Preferences.normalize(released, 15))
        XCTAssertThrowsError(try Hades2Preferences.normalize(["damageMultiplierLocked": 1], 16))
        let observed: Fields = ["damageMultiplier": 3.75, "damageMultiplierLocked": true,
                                "capabilities": ["setFeature": true]]
        let release = Hades2DesiredReconciler.executableCalls(desired: released, observed: observed, forceFull: false)
            .filter { $0.params["feature"] as? String == "damageMultiplier" }
        XCTAssertEqual(release.count, 1)
        XCTAssertEqual(release.first?.params["value"] as? Double, 3.75)
        XCTAssertEqual(release.first?.params["locked"] as? Bool, false)
        let profiles = ProfileStore(root: directory.appendingPathComponent("percent-profiles"),
            versions: 3...7, payloadKey: "desired", slugLength: 24,
            payloadVersion: ("desiredSchemaVersion", range.upperBound), normalize: Hades2Preferences.normalize)
        try FileManager.default.createDirectory(at: profiles.root, withIntermediateDirectories: true)
        let legacyPath = profiles.path("old-factor")
        let old: Fields = ["schemaVersion": 6, "desiredSchemaVersion": 12, "name": "old-factor",
                           "updatedAt": "2026-12-01", "desired": seed]
        let originalBytes = try JSONSerialization.data(withJSONObject: old, options: [.sortedKeys]) + Data("\r\n".utf8)
        try originalBytes.write(to: legacyPath)
        let legacy = try profiles.load("old-factor")["desired"] as! Fields
        XCTAssertTrue(legacy["damageMultiplier"] as? Double == 3.75)
        let unchanged = try Data(contentsOf: legacyPath)
        XCTAssertTrue(unchanged == originalBytes)

        _ = try profiles.save("current-factor", payload: currentSeed)
        let persisted = try BackendFiles.json(Data(contentsOf: profiles.path("current-factor")))
        let current = try profiles.load("current-factor")["desired"] as! Fields
        for desired in [current, persisted["desired"] as! Fields] {
            XCTAssertTrue(desired["damageMultiplier"] as? Double == 3.75)
            XCTAssertTrue((desired["statLocks"] as? Fields)?["manaCost"] as? Double == 80.1234)
        }
        XCTAssertTrue(persisted["schemaVersion"] as? Int == 7 && persisted["desiredSchemaVersion"] as? Int == range.upperBound)

        for id in ["damageMultiplier", "moneyMultiplier", "resourceMultiplier"] {
            for factor in [1.0, 1.5, 100.0] {
                let desired = try Hades2Preferences.applying(.setDesired, ["feature": id, "value": factor], to: current)
                XCTAssertTrue(desired[id] as? Double == factor)
            }
            for invalid in [0.99, 100.0001] {
                do {
                    _ = try Hades2Preferences.applying(.setDesired, ["feature": id, "value": invalid], to: current)
                    XCTFail("\(id) accepted \(invalid)")
                } catch let error as WorkerFailure { XCTAssertTrue(error.presentation == "hades2.error.multiplierRange") }
            }
        }
        let stats: [String: Double] = [
            "chargeSpeed": 10, "moveSpeed": 10, "sprintSpeed": 10, "dashSpeed": 10, "attackSpeed": 10,
            "castRadius": 10, "attackRange": 10, "specialRange": 10, "enemyHealth": 10, "enemyProjectileSpeed": 10,
            "manaCost": 0, "enemyDamage": 0,
        ]
        for (id, min) in stats {
            for percent in [min, 80.1234, 1000] {
                let params = try Hades2CommandValidation.validateSetStat(["stat": id, "value": percent])
                XCTAssertTrue(params["value"] as? Double == percent && params["locked"] == nil)
            }
            for invalid in [min - 0.01, 1000.0001] {
                do {
                    _ = try Hades2CommandValidation.validateSetStat(["stat": id, "value": invalid])
                    XCTFail("\(id) accepted \(invalid)")
                } catch is WorkerFailure {}
            }
        }
        print("Hades II offline percentage compatibility: profile bytes, desired versions, migration, and worker bounds")
    }

    private func checkCompatibleReplay(_ directory: URL) throws {
        // The malformed pre-versioned document used by the old fake connection.
        let original = Data("""
            {"gardenQoL":true,"resourceLocks":{"Money":"oops"},"elementLocks":{"Fire":"oops"},
            "statLocks":{"grasp":12.5},"rerollsLock":2.9}
            """.utf8) + Data("\r\n".utf8)
        let store = VersionedDocumentStore(path: directory.appendingPathComponent("compatible.json"),
                                           versions: Hades2Preferences.versions)
        try original.write(to: store.path)
        let opened = try store.load()!
        XCTAssertTrue(opened.version == 0)
        let desired = try Hades2Preferences.normalize(opened.document, opened.version)
        XCTAssertTrue(desired["gardenQoL"] == nil)
        for key in ["resourceLocks", "elementLocks", "statLocks"] {
            XCTAssertTrue((desired[key] as! Fields).isEmpty, key)
        }
        XCTAssertTrue(desired["rerollsLock"] is NSNull)

        let disabled = Dictionary(uniqueKeysWithValues: Hades2Preferences.toggles.map { ($0, false) })
        var observed: Fields = [
            "capabilities": ["setFeature": true, "setStats": true, "setResource": true,
                             "setElements": true, "setRerolls": true],
            "desiredFeatures": disabled, "statAvailable": ["grasp": true],
            "stats": ["grasp": ["value": 20, "locked": false] as Fields],
            "resources": [["id": "Money", "count": 7, "locked": false] as Fields],
            "elements": [["id": "Fire", "count": 1, "locked": false] as Fields],
            "rerolls": 2, "rerollsLocked": false,
            "damageMultiplier": 1, "damageMultiplierLocked": false, "moneyMultiplier": 2, "resourceMultiplier": 2,
            "boonRarity": ["target": "Heroic", "multiplier": 100, "forceLegendary": false, "forceDuo": false] as Fields,
        ]
        let forced = Hades2DesiredReconciler.executableCalls(desired: desired, observed: observed, forceFull: true)
        XCTAssertTrue(Set(forced.map(\.command)) == [
            "set_feature", "set_boon_rarity", "set_gathering_probabilities", "set_chaos_gate_probability",
        ], "\(forced)")
        XCTAssertTrue(Hades2DesiredReconciler.executableCalls(desired: desired, observed: observed, forceFull: false).isEmpty)

        var compatible = opened.document
        compatible["godMode"] = true
        let wanted = try Hades2Preferences.normalize(compatible, opened.version)
        let calls = Hades2DesiredReconciler.executableCalls(desired: wanted, observed: observed, forceFull: false)
        XCTAssertTrue(calls.count == 1 && calls[0].command == "set_feature", "\(calls)")
        XCTAssertTrue(Hades2DesiredReconciler.objectsEqual(calls[0].params, ["feature": "invincibility", "value": true]))
        let notApplied = Hades2DesiredReconciler.evaluate(desired: wanted, after: observed, executedBatch: true)
        XCTAssertTrue(!notApplied.confirmed && notApplied.mismatches == ["feature:invincibility"])
        observed["desiredFeatures"] = disabled.merging(["invincibility": true]) { _, current in current }
        let accepted = Hades2DesiredReconciler.evaluate(desired: wanted, after: observed, executedBatch: true)
        XCTAssertTrue(accepted.confirmed && accepted.mismatches.isEmpty)
        XCTAssertTrue(Hades2DesiredReconciler.executableCalls(desired: wanted, observed: observed, forceFull: false).isEmpty)
        // Reconnect compares a stored lock with the Trainer target, even when
        // the effective movement includes a native 30% bonus.
        var withLock = wanted
        withLock["statLocks"] = ["moveSpeed": 150]
        observed["statAvailable"] = ["moveSpeed": true]
        observed["stats"] = ["moveSpeed": ["value": 100, "locked": false, "observedPercent": 130] as Fields]
        let replay = Hades2DesiredReconciler.executableCalls(desired: withLock, observed: observed, forceFull: false)
        XCTAssertTrue(replay.count == 1 && replay[0].command == "set_stat")
        XCTAssertTrue(Hades2DesiredReconciler.objectsEqual(replay[0].params, ["stat": "moveSpeed", "locked": true, "value": 150]))
        observed["stats"] = ["moveSpeed": ["value": 150, "target": 150, "locked": true, "observedPercent": 195] as Fields]
        XCTAssertTrue(Hades2DesiredReconciler.executableCalls(desired: withLock, observed: observed, forceFull: false).isEmpty)
        XCTAssertTrue(Hades2DesiredReconciler.evaluate(desired: withLock, after: observed, executedBatch: true).confirmed)
        let unchanged = try Data(contentsOf: store.path)
        XCTAssertTrue(unchanged == original)
        print("Hades II compatible input: invalid locks excluded from forced replay, alias plan and fake readback verified")
    }

    private func checkRetiredWorldFields(_ directory: URL) throws {
        let retired = [
            "nextRoomReward": "WeaponUpgrade", "nextRoomRewardToken": "reward-token",
            "nextOccurrenceTarget": "npc:Nemesis", "nextOccurrenceToken": "occurrence-token",
        ]
        func clean(_ fields: Fields) -> Bool {
            Set(fields.keys).isDisjoint(with: retired.keys) && fields["gameSpeed"] as? Double == 1.75
        }
        let versions = Hades2Preferences.versions
        let defaults = try Hades2Preferences.normalize([:], versions.upperBound)
        XCTAssertTrue(Set(defaults.keys).isDisjoint(with: retired.keys))

        var payload: Fields = retired
        payload["gameSpeed"] = 1.75
        let desired = VersionedDocumentStore(path: directory.appendingPathComponent("desired-state.json"), versions: versions)
        for version in [3, 4, 8, 9, 11, 12, 13, 14] {
            var raw = payload
            raw["schemaVersion"] = version
            let bytes = try JSONSerialization.data(withJSONObject: raw) + Data("\r\n".utf8)
            try bytes.write(to: desired.path)
            let opened = try desired.load()!
            let unchanged = try Data(contentsOf: desired.path)
            XCTAssertTrue(opened.version == version && unchanged == bytes)
            let normalized = try Hades2Preferences.normalize(opened.document, opened.version)
            XCTAssertTrue(clean(normalized), "Desired schema \(version) kept obsolete world intent or lost game speed")
            try desired.save(normalized)
            let saved = try desired.load()!
            XCTAssertTrue(saved.version == versions.upperBound && clean(saved.document))
        }
        XCTAssertThrowsError(try Hades2Preferences.normalize(payload, versions.upperBound))

        let profiles = ProfileStore(root: directory.appendingPathComponent("profiles"),
            versions: 3...7, payloadKey: "desired", slugLength: 24,
            payloadVersion: ("desiredSchemaVersion", versions.upperBound), normalize: Hades2Preferences.normalize)
        let canonicalPayload: Fields = ["gameSpeed": 1.75, "statLocks": ["moveSpeed": 130, "castRadius": 120]]
        _ = try profiles.save("current", payload: canonicalPayload)
        let written = try BackendFiles.json(Data(contentsOf: profiles.path("current")))
        XCTAssertTrue(written["schemaVersion"] as? Int == 7 && written["desiredSchemaVersion"] as? Int == versions.upperBound)
        let current = try profiles.load("current")
        XCTAssertTrue(clean(written["desired"] as! Fields) && clean(current["desired"] as! Fields))

        let currentLocks = (current["desired"] as! Fields)["statLocks"]
        XCTAssertTrue(Hades2DesiredReconciler.objectsEqual(currentLocks, ["moveSpeed": 130, "castRadius": 120]))

        let path = profiles.path("legacy")
        // Desired schema 11 predates castRadius (introduced in schema 14).
        var legacyPayload = payload
        legacyPayload["statLocks"] = ["moveSpeed": 130, "castRadius": 120]
        let legacy: Fields = ["schemaVersion": 6, "desiredSchemaVersion": 11, "name": "legacy",
                              "updatedAt": "2026-11-09T00:00:00Z", "desired": legacyPayload]
        let bytes = try JSONSerialization.data(withJSONObject: legacy) + Data("\r\n".utf8)
        try bytes.write(to: path)
        let loaded = try profiles.load("legacy")
        let unchanged = try Data(contentsOf: path)
        XCTAssertTrue(clean(loaded["desired"] as! Fields) && unchanged == bytes)
        let oldLocks = (loaded["desired"] as! Fields)["statLocks"]
        XCTAssertTrue(Hades2DesiredReconciler.objectsEqual(oldLocks, ["moveSpeed": 130]))
        print("Hades II offline world fields: defaults, eight desired versions, current profile and unchanged legacy profile")
    }
}
