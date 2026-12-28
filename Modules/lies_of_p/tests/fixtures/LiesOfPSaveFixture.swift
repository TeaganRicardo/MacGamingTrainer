import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Standalone direct fixture: actual shared Core Save transaction and game
/// codec, but deterministic stopped/running/faults in a disposable HOME.
enum WorkerConfiguration {
    static let manifestURL = URL(fileURLWithPath: CommandLine.arguments[3])
    static let identity = BackendProtocolExpectation(gameID: "lies_of_p", hostProtocolVersion: 1, moduleProtocolVersion: 1)
    static let backendVersion = "lies-of-p-save-fixture"
    static let gameJSON = "{}"
    static let displayName = "Lies of P fixture"
}

private struct TestFailure: Error {}
private func check(_ pass: Bool, _ message: String) throws {
    guard pass else { fputs("FAIL: " + message + "\n", stderr); throw TestFailure() }
}

private func refused(_ label: String = "request", _ command: () throws -> SaveObject) throws {
    do { _ = try command(); try check(false, label + " unexpectedly succeeded") }
    catch is SaveFailure {}
    catch is WorkerFailure {}
}

private final class Probe: SaveProvider {
    var running = false
    var mode = ""
    var fired = false
    let original: Data
    let selected: SaveKey

    init(original: Data, selected: SaveKey) {
        self.original = original
        self.selected = selected
    }

    func resolve(roots: [String: URL], declared: [SaveFile]) throws -> [SaveKey] {
        if !fired, !mode.isEmpty, let file = declared.first(where: { $0.key == selected }),
           try file.data() != original {
            fired = true
            if mode == "interrupted" { exit(73) }
            if mode == "rollback" { throw SaveFailure.restore("Synthetic failure after install.") }
        }
        return declared.map(\.key)
    }
}

@main struct Fixture {
    static func main() throws {
        let base = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let mode = CommandLine.arguments[2]
        let home = base.appendingPathComponent("home")
        let data = base.appendingPathComponent("storage")
        let original = try Data(contentsOf: base.appendingPathComponent("original.sav"))
        let candidate = try Data(contentsOf: base.appendingPathComponent("candidate.sav"))
        let key = SaveKey(rootID: "local", relativePath: "10001/SaveData-1_Character_1.sav")
        let sibling = SaveKey(rootID: "local", relativePath: "10001/SaveData-1_Character_2.sav")
        let spec = try JSONDecoder().decode(SaveManagement.self,
            from: Data(#"{"roots":[{"id":"local","path":"~/saves","include":["[0-9]*/*.sav"]}],"hotBackup":false,"restorePolicy":"stoppedOnly","stagedRestore":false}"#.utf8))
        let probe = Probe(original: original, selected: key)
        let service = try CoreSaveService(gameID: "lies_of_p", spec: spec, dataDirectory: data,
                                          home: home, provider: probe, running: { probe.running })
        let editor = CoreSaveEditor(service: service, codec: LiesOfPSaveCodec())
        func call(_ suffix: String, _ params: SaveObject = [:]) throws -> SaveObject {
            let command = "save_editor_" + suffix
            return try editor.dispatch(command, params: params)
        }
        func member(_ value: SaveKey) throws -> Data { try service.live(value).data() }
        func open(_ source: SaveKey? = nil, extra: SaveObject = [:]) throws -> SaveObject {
            var params: SaveObject = ["source": (source ?? key).identity, "contract": 1]
            params.merge(extra) { _, value in value }
            return try call("open", params)
        }
        func identity(_ summary: SaveObject) -> SaveObject {
            ["workspaceId": summary["workspaceId"]!, "baselineGeneration": summary["baselineGeneration"]!]
        }
        func select(_ own: SaveObject, _ target: SaveKey) throws -> SaveObject {
            try call("target", own.merging(["target": target.identity]) { _, v in v })
        }
        func stage(_ own: SaveObject, _ id: String, _ value: Any) throws -> SaveObject {
            try call("stage", own.merging(["entryId": id, "operation": "set", "value": value]) { _, v in v })
        }
        func query(_ own: SaveObject, _ domain: String, language: String = "en", search: String = "") throws -> [SaveObject] {
            let page = try call("query", own.merging(["domain": domain, "language": language, "limit": 200, "query": search]) { _, v in v })
            return page["rows"] as! [SaveObject]
        }
        func itemID(_ rows: [SaveObject], _ index: Int) -> String {
            rows.first { ($0["id"] as? String)?.hasPrefix("item:\(index):") == true }!["id"] as! String
        }

        if mode == "stale-target" {
            // The user selected this stopped-only physical member, reviewed
            // a draft, then another writer replaced its same-path contents.
            // A path check alone is insufficient: preserve the newer bytes
            // and refuse this Apply before publishing anything.
            let opened = try open()
            let own = identity(opened)
            _ = try select(own, key)
            let item = itemID(try query(own, "inventory"), 0)
            _ = try stage(own, item, 21)
            let external = try Data(contentsOf: base.appendingPathComponent("minimum.sav"))
            try external.write(to: service.live(key).url)
            var rejected = false
            do { _ = try call("apply", own) }
            catch let failure as SaveFailure { rejected = failure.code == "save_target_changed" }
            try check(rejected, "Same-path changed stopped-only destination was not refused")
            try check(try member(key) == external, "Stale Apply overwrote the external member")
            try check(try service.snapshotRows().isEmpty, "Stale Apply published a snapshot")
            // Selecting the new file into a stale document would silently
            // bind its old occurrence IDs to a different inventory.
            try refused("rebinding the same live source after replacement") { try select(own, key) }
            try refused("stale draft after re-selection") { try call("apply", own) }
            try check(try call("review", own)["count"] as? Int == 1, "conflict discarded the draft")
            let fresh = identity(try open())
            try check(try query(fresh, "inventory").first?["value"] as? Int == 1, "reopen did not refresh the source")
            _ = try stage(fresh, item, 21)
            try original.write(to: service.live(key).url)
            try refused("source changed before first destination selection") { try select(fresh, key) }
            try check(try member(key) == original && service.snapshotRows().isEmpty, "stale target selection wrote")
            print("lies_of_p_save_stale_target_ok")
            return
        }

        if mode == "after-interruption" {
            try check(try member(key) == candidate, "the unacknowledged candidate did not remain on disk")
            try check(try !service.unresolved(for: [key]).isEmpty, "lost outcome has no recovery record")
            let opened = try open(extra: ["target": key.identity])
            let own = identity(opened)
            let item = itemID(try query(own, "inventory"), 0)
            _ = try stage(own, item, 22)
            try refused { try call("apply", own) }
            try check(try member(key) == candidate, "restarted editor replayed or overwrote unknown outcome")
            print("lies_of_p_save_unknown_ok")
            return
        }

        let inventory = try call("inventory")
        let sources = inventory["sources"] as! [SaveObject]
        try check(Set(sources.compactMap { $0["relativePath"] as? String }) == [key.relativePath, sibling.relativePath],
                  "malformed, wrong-member or future save became a source")
        try check(inventory["defaultSource"] is NSNull, "a rotation member was silently selected")
        let problems = inventory["sourceIssues"] as! [SaveObject]
        let expectedIssues = (2...8).map { "10001/SaveData-\($0)_Character_1.sav" }
        try check(Set(problems.compactMap { $0["relativePath"] as? String }) == Set(expectedIssues),
                  "corrupt/wrong/future/oversized member warnings missing")
        let tooLarge = SaveKey(rootID: "local", relativePath: "10001/SaveData-5_Character_1.sav")
        try check(problems.contains { $0["relativePath"] as? String == tooLarge.relativePath
            && $0["presentation"] as? String == "liesOfP.saveEditor.unsupported" }, "oversized member diagnosis is not bounded/unsupported")
        try refused { try open(tooLarge) }
        // This is a synthetic sparse negative, not an owned player save.
        // Exclude it from the subsequent backup byte oracle.
        try FileManager.default.removeItem(at: service.live(tooLarge).url)
        let all = try service.resolve()
        let originals = try Dictionary(uniqueKeysWithValues: all.map { ($0.key, try $0.data()) })
        try refused("codec requires a versioned open") { try call("open", ["source": key.identity]) }
        let unsupportedValues: [Any] = [2, 1.0, true, NSNull()]
        for unsupported in unsupportedValues {
            try refused { try open(extra: ["contract": unsupported]) }
        }
        try refused { try open(SaveKey(rootID: "local", relativePath: "10001/SaveData-2_Character_1.sav")) }

        let opened = try open()
        let own = identity(opened)
        try check(opened["target"] is NSNull, "a destination was silently selected")
        try refused { try select(own, sibling) }
        let selected = try select(own, key)
        try check((selected["target"] as? SaveObject)?["relativePath"] as? String == key.relativePath, "wrong selected target")
        let progression = try query(own, "progression")
        if mode == "readonly" || mode == "unverified-rules" {
            try check(progression.allSatisfy { $0["editable"] as? Bool == false }, "missing or corrupt rules admitted writes")
            let unknown = try query(own, "inventory")
            try check(unknown.allSatisfy { $0["editable"] as? Bool == false }, "unverified rules admitted item writes")
            try check(try query(own, "weapons").allSatisfy { $0["editable"] as? Bool == false }, "unverified rules admitted weapon writes")
            if mode == "readonly" {
                try check(unknown.allSatisfy { ($0["name"] as? String)?.hasPrefix("Unknown item") == true },
                          "missing catalog exposed raw names")
            } else {
                try check(unknown.first?["name"] as? String == ProcessInfo.processInfo.environment["MGT_FIXTURE_ITEM_EN"],
                          "independently valid item labels became unavailable")
            }
            try refused { try stage(own, "stat:E_VITALITY", 1) }
            try refused { try stage(own, itemID(unknown, 0), 2) }
            try check(try member(key) == original, "unavailable resources mutated save")
            print("lies_of_p_save_readonly_ok")
            return
        }
        let editableStats = Set(progression.filter { $0["editable"] as? Bool == true }.compactMap { $0["id"] as? String })
        try check(progression.count == 10 && editableStats == ["stat:E_VITALITY", "stat:E_VIGOR", "stat:E_CAPACITY",
            "stat:E_MOTIVITY", "stat:E_TECHNIQUE", "stat:E_ADVANCE", "humanity"],
            "six exact investments and humanity must be writable, derived and hidden rows must not")
        if mode == "missing-catalog" {
            let items = try query(own, "inventory")
            try check(items.allSatisfy { $0["editable"] as? Bool == false }, "missing catalog admitted stack edits")
            try check(try query(own, "weapons").allSatisfy { $0["editable"] as? Bool == false }, "missing catalog admitted weapon edits")
            try refused { try stage(own, itemID(items, 0), 2) }
            try check(try stage(own, "stat:E_VITALITY", 1)["count"] as? Int == 1, "missing item names blocked progression")
            try check(try member(key) == original, "preview with missing catalog wrote")
            print("lies_of_p_save_missing_catalog_ok")
            return
        }
        try check(progression.first { $0["id"] as? String == "humanity" }?["value"] as? Int == 0 &&
                  progression.first { $0["id"] as? String == "humanityLevel" }?["value"] as? Int == 1 &&
                  !progression.contains { $0["id"] as? String == "stat:E_TENACITY" },
                  "typed absent humanity defaults or six investments misprojected")
        try refused { try stage(own, "level", 99) }
        try refused { try stage(own, "nextLevel", 999) }
        try refused { try stage(own, "humanityLevel", 3) }
        try refused { try stage(own, "humanity", 1801) }
        try refused { try stage(own, "stat:E_VITALITY", 92) }
        try refused { try stage(own, "stat:E_TENACITY", 1) }
        if mode == "progression" {
            for (name, admitted) in [("catalog-entry", true), ("catalog-alias", false)] {
                let bytes = try Data(contentsOf: base.appendingPathComponent(name + ".sav"))
                try bytes.write(to: service.live(key).url)
                let state = identity(try open(extra: ["target": key.identity]))
                let rows = try query(state, "inventory")
                let stack = itemID(rows, 0)
                try check(rows.first?["editable"] as? Bool == admitted, "stock code and Unicode alias shared bounds")
                if admitted { _ = try stage(state, stack, 2) }
                else { try refused { try stage(state, stack, 2) } }
                try check(try member(key) == bytes, "catalog identity preview changed save")
                _ = try call("close", state)
            }
            // Exact default-valued UE fields can be omitted. Known item
            // role plus both explicit IDs authorize singleton Count=1 and
            // blade grade0, but absent ID never authorizes a write.
            let defaultBytes = try Data(contentsOf: base.appendingPathComponent("default-values.sav"))
            try defaultBytes.write(to: service.live(key).url)
            let defaultOwn = identity(try open(extra: ["target": key.identity]))
            let defaultItems = try query(defaultOwn, "inventory")
            let defaultStack = itemID(defaultItems, 0)
            let defaultWeapon = itemID(defaultItems, 2) + ":reinforcement:blade"
            try check(defaultItems.first { $0["id"] as? String == defaultStack }?["value"] as? Int == 1 &&
                defaultItems.first { $0["id"] as? String == defaultStack }?["editable"] as? Bool == true, "omitted Count not admitted")
            let defaultWeapons = try query(defaultOwn, "weapons")
            try check(defaultWeapons.first { $0["id"] as? String == defaultWeapon }?["value"] as? Int == 0 &&
                defaultWeapons.first { $0["id"] as? String == defaultWeapon }?["editable"] as? Bool == true, "omitted grade not admitted")
            _ = try stage(defaultOwn, defaultStack, 2)
            _ = try stage(defaultOwn, defaultWeapon, 3)
            let defaultResult = try call("apply", defaultOwn)
            try check(defaultResult["verified"] as? Bool == true, "default insertion rejected")
            try check(try member(key) == Data(contentsOf: base.appendingPathComponent("default-values-candidate.sav")), "default insertion byte oracle mismatch")
            _ = try service.restore(defaultResult["previousSnapshotId"] as! String, preserve: true)
            try check(try member(key) == defaultBytes, "default insertion rollback mismatch")
            for invalid in ["default-missing-id", "default-sentinel-unique", "default-sentinel-complex"] {
                let noID = try Data(contentsOf: base.appendingPathComponent(invalid + ".sav"))
                try noID.write(to: service.live(key).url)
                let noIDOwn = identity(try open(extra: ["target": key.identity]))
                let noIDRows = try query(noIDOwn, "inventory")
                let noIDStack = itemID(noIDRows, 0)
                try check(noIDRows.first { $0["id"] as? String == noIDStack }?["editable"] as? Bool == false, "unassigned or omitted ID admitted")
                try refused { try stage(noIDOwn, noIDStack, 2) }
                try check(try member(key) == noID, "invalid ID edit changed save")
            }
            try original.write(to: service.live(key).url)
            let own = identity(try open(extra: ["target": key.identity]))
            let checkpointCount = try service.snapshotRows().count
            // Every visible investment can be staged, but changing Level or
            // hidden Tenacity independently cannot be admitted.
            for stat in editableStats where stat.hasPrefix("stat:") {
                try check(try stage(own, stat, 1)["count"] as? Int == 1, "known stat not editable")
                _ = try call("cancel", own)
            }
            let weapon = itemID(try query(own, "inventory"), 2)
            try refused { try stage(own, weapon + ":reinforcement:handle", 1) }
            try refused { try stage(own, weapon + ":reinforcement:blade", 1) }
            try refused { try stage(own, weapon + ":reinforcement:blade", 6) }
            _ = try stage(own, "stat:E_VITALITY", 3)
            _ = try stage(own, "stat:E_CAPACITY", 2)
            _ = try stage(own, "humanity", 243)
            let review = try stage(own, weapon + ":reinforcement:blade", 4)
            let effects = (review["actions"] as! [SaveObject]).flatMap { $0["effects"] as! [SaveObject] }
            try check(review["count"] as? Int == 4 && effects.count == 3, "coupled effects omitted or duplicated")
            let changed = Dictionary(uniqueKeysWithValues: effects.map { ($0["id"] as! String, $0["after"] as! String) })
            try check(changed == ["level": "15", "nextLevel": "902", "humanityLevel": "3"], "derived result not reviewed")
            try check(try member(key) == original && service.snapshotRows().count == checkpointCount, "progression preview wrote")
            let output = try call("apply", own)
            try check(output["verified"] as? Bool == true && output["runtimeReloaded"] as? Bool == false, "bad stopped save receipt")
            let expected = try Data(contentsOf: base.appendingPathComponent("progression.sav"))
            try check(try member(key) == expected, "combined level/investments/cost/humanity/blade byte oracle failed")
            for (physical, bytes) in originals where physical != key {
                try check(try member(physical) == bytes, "progression changed another physical member")
            }
            let checkpoint = try service.snapshot(output["previousSnapshotId"] as! String)
            try check(Set(checkpoint.files.map(\.key)) == Set(originals.keys), "progression backup not whole-group")
            for file in checkpoint.files { try check(try file.data() == originals[file.key], "backup changed baseline") }
            try refused { try stage(own, "stat:E_VITALITY", 4) }
            let reopened = try open(extra: ["target": key.identity])
            let fresh = try query(identity(reopened), "progression")
            let values = Dictionary(uniqueKeysWithValues: fresh.map { ($0["id"] as! String, $0["value"] as! Int) })
            try check(values["level"] == 15 && values["nextLevel"] == 902 && values["stat:E_VITALITY"] == 3 &&
                values["stat:E_CAPACITY"] == 2 && values["humanity"] == 243 && values["humanityLevel"] == 3,
                "reopened progression lost coupled fields")
            let weapons = try query(identity(reopened), "weapons")
            try check(weapons.first { $0["id"] as? String == weapon + ":reinforcement:handle" }?["value"] as? Int == 0 &&
                weapons.first { $0["id"] as? String == weapon + ":reinforcement:blade" }?["value"] as? Int == 4,
                "blade update changed the handle or failed reopen")
            _ = try service.restore(checkpoint.id, preserve: true)
            try check(try member(key) == original, "progression restore did not recover exact bytes")
            // Independently authored invalid and unsupported states stay
            // browseable but cannot authorize related edits.
            for (file, domain, id) in [("bad-progression", "progression", "stat:E_VITALITY"),
                ("bad-class", "progression", "stat:E_VITALITY"),
                ("bad-weapon", "weapons", weapon + ":reinforcement:blade")] {
                let bytes = try Data(contentsOf: base.appendingPathComponent(file + ".sav"))
                try bytes.write(to: service.live(key).url)
                let state = identity(try open(extra: ["target": key.identity]))
                let row = try query(state, domain).first { $0["id"] as? String == id }
                try check(row?["editable"] as? Bool == false, "unproven baseline allowed edit")
                try refused { try stage(state, id, 4) }
                try check(try member(key) == bytes, "refused invalid baseline changed")
            }
            print("lies_of_p_save_progression_ok")
            return
        }
        let rows = try query(own, "inventory")
        try check(rows.count == 6 && Set(rows.compactMap { $0["id"] as? String }).count == 6, "physical IDs merged")
        try check(rows.filter { $0["editable"] as? Bool == true }.count == 2, "weapon/singleton/FName sentinel marked writable")
        let chosen = itemID(rows, 0)
        let other = itemID(rows, 1)
        try check(chosen != other, "equal native IDs merged two occurrences")
        let chinese = try query(own, "inventory", language: "zh-CN")
        let itemEN = ProcessInfo.processInfo.environment["MGT_FIXTURE_ITEM_EN"]!
        let itemZH = ProcessInfo.processInfo.environment["MGT_FIXTURE_ITEM_ZH"]!
        try check(rows.first { $0["id"] as? String == chosen }?["name"] as? String == itemEN &&
                  chinese.first { $0["id"] as? String == chosen }?["name"] as? String == itemZH,
                  "exact bilingual catalog did not drive the stored item")
        let unknown = itemID(rows, 4)
        try check(rows.first { $0["id"] as? String == unknown }?["name"] as? String == "Unknown item #5" &&
                  chinese.first { $0["id"] as? String == unknown }?["name"] as? String == "未知物品 #5",
                  "single-locale native code did not fall back safely")
        let searched = try query(own, "inventory", language: "zh-CN", search: itemEN)
        try check(Set(searched.compactMap { $0["id"] as? String }) == [chosen, other],
                  "Chinese inventory did not search by the official English alias")
        try check(try query(own, "inventory", search: "Consume_Throw_Gear").isEmpty,
                  "raw item code remained a searchable display field")
        let weapons = try query(own, "weapons")
        let weapon = itemID(rows, 2)
        let handleID = weapon + ":reinforcement:handle"
        let bladeID = weapon + ":reinforcement:blade"
        try check(weapons.count == 2 && weapons.filter { $0["editable"] as? Bool == true }.count == 1 &&
                  weapons.allSatisfy { ($0["name"] as? String)?.hasPrefix("Azure Dragon Crescent Glaive") == true },
                  "unqualified or nonweapon reinforcement appeared as writable")
        try check(weapons.first { $0["id"] as? String == handleID }?["value"] as? Int == 0 &&
                  weapons.first { $0["id"] as? String == bladeID }?["value"] as? Int == 2,
                  "paired reinforcement order did not match stored fields")
        try refused { try stage(own, bladeID, 6) }
        try refused { try stage(own, handleID, 4) }
        let badValues: [Any] = [0, 31, 1000, true, 1.5, "21", Int64.max]
        for bad in badValues {
            try refused { try stage(own, chosen, bad) }
        }
        try refused { try stage(own, itemID(rows, 2), 2) }
        try refused { try stage(own, itemID(rows, 3), 2) }
        try refused { try stage(own, itemID(rows, 4), 6) }
        try refused { try stage(own, itemID(rows, 5), 4) }
        try refused { try stage(own, "item:999:0:0", 21) }

        let noOp = try stage(own, chosen, 12)
        try check(noOp["count"] as? Int == 0, "no-op edit retained")
        _ = try stage(own, chosen, 21)
        _ = try call("cancel", own)
        try check(try member(key) == original, "preview/cancel wrote live bytes")
        try check(try service.snapshotRows().isEmpty, "preview/cancel made a backup")
        let review = try stage(own, chosen, 21)
        try check(review["count"] as? Int == 1, "quantity stage missing")
        if mode == "interrupted" {
            probe.mode = mode
            _ = try call("apply", own)
            try check(false, "expected interruption did not fire")
        }
        try refused("malformed allowRunning") { try call("apply", own.merging(["allowRunning": 1]) { _, v in v }) }
        probe.running = true
        try refused("stopped-only by default") { try call("apply", own) }
        try refused("caller cannot widen stopped-only") { try call("apply", own.merging(["allowRunning": true]) { _, v in v }) }
        try check(try member(key) == original, "stopped-only refusal wrote")
        try check(try service.snapshotRows().isEmpty, "running refusal created backup")
        probe.running = false
        probe.mode = "rollback"
        try refused { try call("apply", own) }
        try check(probe.fired && (try member(key)) == original, "failed apply did not roll back")
        probe.mode = ""
        let result = try call("apply", own)
        try check(result["verified"] as? Bool == true && result["runtimeReloaded"] as? Bool == false, "bad receipt")
        try check(try member(key) == candidate, "byte oracle mismatch: candidate differs beyond selected count")
        for (physical, bytes) in originals where physical != key {
            try check(try member(physical) == bytes, "an unselected member changed")
        }
        let checkpoint = try service.snapshot(result["previousSnapshotId"] as! String)
        try check(Set(checkpoint.files.map(\.key)) == Set(originals.keys), "pre-edit backup omitted rotating or noncharacter siblings")
        for file in checkpoint.files {
            try check(try file.data() == originals[file.key], "pre-edit backup did not preserve baseline")
        }
        // A backup may be the source, but the destination still names the
        // exact same account and rotation member on disk.
        let backup = try open(extra: ["snapshotId": checkpoint.id])
        let backupOwn = identity(backup)
        let backupRows = try query(backupOwn, "inventory")
        try check(backupRows.first { $0["id"] as? String == chosen }?["value"] as? Int == 12,
                  "backup source did not preserve the original count")
        try refused { try select(backupOwn, sibling) }
        let backupTarget = try select(backupOwn, key)
        try check((backupTarget["target"] as? SaveObject)?["relativePath"] as? String == key.relativePath,
                  "backup source did not admit its exact physical member")
        _ = try call("close", backupOwn)
        try refused { try stage(own, chosen, 23) } // stale baseline
        let fresh = try open(extra: ["target": key.identity])
        let current = try query(identity(fresh), "inventory", language: "zh-CN")
        try check(current.first { $0["id"] as? String == chosen }?["value"] as? Int == 21, "reopened count wrong")
        try check(current.first { $0["id"] as? String == other }?["value"] as? Int == 5, "other occurrence changed")
        // Reducing a stack to the smallest admitted count must not make
        // the product's own subsequent decode treat it as an unproven singleton.
        let minimum = try Data(contentsOf: base.appendingPathComponent("minimum.sav"))
        let freshOwn = identity(fresh)
        let minimumReview = try stage(freshOwn, chosen, 1)
        try check(minimumReview["count"] as? Int == 1, "minimum admitted quantity was not staged")
        _ = try call("apply", freshOwn)
        try check(try member(key) == minimum, "minimum byte oracle mismatch")
        let minimumOpened = try open(extra: ["target": key.identity])
        let minimumOwn = identity(minimumOpened)
        let minimumRows = try query(minimumOwn, "inventory")
        let minimumRow = minimumRows.first { $0["id"] as? String == chosen }
        try check(minimumRow?["value"] as? Int == 1 && minimumRow?["editable"] as? Bool == true,
                  "applying the minimum made the same physical stack read-only")
        let minimumBounds = minimumRow?["constraints"] as? SaveObject
        try check(minimumBounds?["min"] as? Int == 1 && minimumBounds?["max"] as? Int == 30,
                  "row did not report the actual reversible stack bounds")
        let noChange = try stage(minimumOwn, chosen, 1)
        try check(noChange["count"] as? Int == 0, "no-op at the minimum was staged")
        _ = try stage(minimumOwn, chosen, 2)
        _ = try call("apply", minimumOwn)
        try check(try member(key) == Data(contentsOf: base.appendingPathComponent("raised.sav")), "one-to-two exact stock stack round trip failed")
        let raisedOwn = identity(try open(extra: ["target": key.identity]))
        _ = try stage(raisedOwn, chosen, 21)
        _ = try call("apply", raisedOwn)
        try check(try member(key) == candidate, "minimum stack could not be edited again")
        _ = try service.restore(checkpoint.id, preserve: true)
        try check(try member(key) == original, "restore did not recover prior bytes")
        print("lies_of_p_save_fixture_ok")
    }
}
