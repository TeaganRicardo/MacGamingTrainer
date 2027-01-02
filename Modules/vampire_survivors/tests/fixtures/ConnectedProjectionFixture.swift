import Foundation

// The Worker's own failure type and generated command list are not part of
// this probe; the caller writes SelectedWorkerCommand from commands.json.
struct WorkerFailure: Error {
    let code, presentation: String
    init(_ code: String, _ presentation: String, arguments: [String] = []) {
        self.code = code
        self.presentation = presentation
    }
    static func invalid(_ message: String) -> Self { .init("invalid_request", message) }
}

private struct Failure: Error { let message: String }
private func check(_ condition: Bool, _ message: String) throws {
    guard condition else { throw Failure(message: message) }
}

/// Readings, requests and receipts between the page and the game library.
@main
enum ConnectedProjectionFixture {
    typealias Key = VampireSurvivorsSettings.Key
    static let run = String(repeating: "a", count: 32), profile = String(repeating: "b", count: 32)
    static let other = String(repeating: "c", count: 32)

    static func status(_ changes: [String: Any] = [:]) throws -> [String: Any] {
        var toggles: [String: Any] = [:], multipliers: [String: Any] = [:]
        for key in Key.allCases where key != .speedPoints {
            if key.boolean { toggles[key.controlID] = false } else { multipliers[key.controlID] = 100 }
        }
        let fields: [String: Any] = [
            "command": "status", "runtimeReady": true, "isOnline": false, "isPaused": false,
            "speedAvailable": true, "speed": 1.0, "toggles": toggles, "multipliers": multipliers,
            "profile": ["owner": profile, "isAdventure": false, "values": ["coins": 1234.9, "adventureStars": 7],
                        "powerUps": ["POWER": 2], "eggs": ["ANTONIO": 5]] as [String: Any],
            "run": ["owner": run, "values": ["health": 33.3, "might": Double(Float(1.1)), "level": 12, "kills": 40],
                    "equipment": [whip("weapon:0:WHIP")]] as [String: Any],
        ]
        return fields.merging(changes) { _, new in new }
    }

    static func whip(_ instance: String, level: Int = 3) -> [String: Any] {
        ["instance": instance, "id": "WHIP", "kind": "weapon", "level": level, "maxLevel": 8]
    }

    static func bytes(_ object: [String: Any]) throws -> Data { try JSONSerialization.data(withJSONObject: object) }

    static func read(_ fields: [String: Any]) throws -> VampireSurvivorsNativeStatus {
        try JSONDecoder().decode(VampireSurvivorsNativeStatus.self, from: bytes(fields))
    }

    static func with(_ group: String, _ id: String, _ value: Any) throws -> [String: Any] {
        var fields = try status(), values = fields[group] as! [String: Any]
        values[id] = value
        fields[group] = values
        return fields
    }

    static func page(_ status: VampireSurvivorsNativeStatus?, _ settings: VampireSurvivorsSettings = .init(),
                     _ catalog: VampireSurvivorsCatalog, writable: Bool = true) throws -> WorkbenchState {
        var state = WorkbenchState(connected: status?.runtimeReady == true, controls: [:])
        VampireSurvivorsProjection.project(&state, status: status, writable: writable, catalog: catalog)
        settings.project(&state, status: status)
        // Core must read every reply the Worker can send.
        let raw = try TrainerJSON.object(with: JSONEncoder().encode(state))
        return try TrainerJSON.decode(WorkbenchState.self, exact: raw)
    }

    // MARK: Settings

    static func settings(_ catalog: VampireSurvivorsCatalog) throws {
        let stock = try read(status())
        try check(stock.consistent, "a complete reading is accepted")
        var fields = try status()
        fields["toggles"] = ["invincibility": true]
        try check(!(try read(fields)).consistent, "a reading without every effect is refused")

        var desired = VampireSurvivorsSettings()
        for (key, points) in [(Key.speedPoints, 150), (.damageMultiplierPoints, 250), (.bestTreasure, 1)] {
            desired = desired.applying(.init(key: key, points: points))
        }
        let pending = try page(stock, desired, catalog)
        try check(pending.controls["gameSpeed"]?.readback?.kind == .configured &&
                  pending.controls["gameSpeed"]?.readback?.value?.number == 1, "speed shows what the game runs with")
        try check(pending.controls["damageMultiplier"]?.value?.number == 2.5 &&
                  pending.controls["damageMultiplier"]?.readback?.value?.number == 1, "a saved multiplier is not a live one")
        try check(pending.controls["bestTreasure"]?.active == nil && pending.controls["bestTreasure"]?.dormant == true,
                  "a saved switch is not a live one")
        try check(desired.restorationPlan(status: stock).map(\.key) == [.speedPoints, .bestTreasure, .damageMultiplierPoints],
                  "only what differs is restored")

        fields = try with("toggles", "bestTreasure", true)
        fields["multipliers"] = (fields["multipliers"] as! [String: Any]).merging(["damageMultiplier": 250]) { _, new in new }
        fields["speed"] = 1.5
        let applied = try page(read(fields), desired, catalog)
        try check(applied.controls["gameSpeed"]?.readback?.kind == .coefficient &&
                  applied.controls["bestTreasure"]?.active == true && applied.controls["bestTreasure"]?.dormant == false,
                  "applied settings read as live")
        try check(desired.isSatisfied(status: try read(fields)), "nothing is left to restore")

        // The library keeps an effect's setting but does not run it online.
        for online: Any in [true, NSNull()] {
            fields["isOnline"] = online
            let paused = try read(fields), shown = try page(paused, desired, catalog)
            try check(shown.controls["bestTreasure"]?.active == nil && shown.controls["bestTreasure"]?.dormant == true &&
                      shown.controls["damageMultiplier"]?.readback?.value?.number == 1, "online play rests every effect")
            try check(!Key.bestTreasure.admits(1, paused) && Key.bestTreasure.admits(0, paused),
                      "online play can only turn an effect off")
        }

        let noSpeed = try page(read(status(["speedAvailable": false, "speed": NSNull()])), desired, catalog)
        try check(noSpeed.controls["gameSpeed"]?.readback?.kind == .unavailable &&
                  noSpeed.controls["gameSpeed"]?.value?.number == 1.5, "an unread speed keeps the setting editable")
        let detached = try page(nil, desired, catalog)
        try check(detached.controls["gameSpeed"]?.readback?.kind == .setting &&
                  detached.controls["bestTreasure"]?.active == nil, "a setting without a game claims nothing")
    }

    // MARK: Page

    static func readings(_ catalog: VampireSurvivorsCatalog) throws {
        let live = try page(read(status()), .init(), catalog)
        try check(live.controls["health"]?.value?.number == 33.3 && live.controls["might"]?.value?.number == 1.1 &&
                  live.controls["coins"]?.value == .integer(1234), "readings are shown as the game keeps them")
        try check(live.controls["health"]?.binding == ["runOwner": .string(run)] &&
                  live.controls["coins"]?.binding == ["profileOwner": .string(profile)], "values belong to their owner")
        try check(live.controls["kills"]?.value == .integer(40) &&
                  live.controls["kills"]?.binding == ["runOwner": .string(run)], "the kill count belongs to the run")
        try check(live.controls["armor"]?.value == nil && live.controls["armor"]?.binding == nil &&
                  live.controls["armor"]?.issue != nil, "an unread value cannot be edited")
        let level = live.controls["equippedLevel"]?.variants?["weapon:0:WHIP"]
        try check(level?.minimum == .integer(3) && level?.ceiling == .integer(8), "held equipment is only raised")
        try check(live.controls["clearCharacterEggs"]?.allowedSubjects == ["ANTONIO"], "only held eggs can be cleared")
        let pair = ["weapon:0:WHIP", "weapon:1:WHIP"]
        let twins = try page(read(with("run", "equipment", pair.map { whip($0) })), .init(), catalog)
        try check(twins.controls["removeEquipment"]?.allowedSubjects == ["weapon:0:WHIP"] &&
                  twins.controls["setEquipmentLevel"]?.allowedSubjects == pair, "only the first of a type can be removed")
        for (eggs, shown) in [(5, "5"), (1.5, "1.5"), (16_777_216, "16777216"), (1e20, "1e+20")] as [(Double, String)] {
            let list = try page(read(with("profile", "eggs", ["ANTONIO": eggs])), .init(), catalog).lists?["characters"]
            try check(list?.first { $0.id == "ANTONIO" }?.detail?.first?.arguments == [shown], "egg count \(eggs)")
        }

        for fields in [try status(["isOnline": true]), try status(["isOnline": NSNull()])] {
            let online = try page(read(fields), .init(), catalog)
            try check(online.controls["health"]?.value?.number == 33.3 &&
                      online.controls.values.allSatisfy { $0.binding == nil } &&
                      online.controls["health"]?.issue?.key == "vampireSurvivors.issue.onlineDisabled",
                      "online play shows readings and refuses edits")
        }
        try check(try page(read(status()), .init(), catalog, writable: false).controls.values.allSatisfy { $0.binding == nil },
                  "a held route owns nothing")

        let detached = try page(nil, .init(), catalog)
        try check(detached.controls.values.allSatisfy { $0.binding == nil } && detached.controls["health"]?.value == nil,
                  "no game, no readings")
        for list in ["equipment", "arcanas", "characters", "stages", "secrets", "powerUps", "pickups", "events",
                     "collection"] {
            let rows = detached.lists?[list] ?? []
            try check(!rows.isEmpty && rows.allSatisfy { $0.names?["zh-CN"]?.isEmpty == false && $0.menu == nil },
                      "catalog stays browsable: " + list)
        }
        try check(Set(detached.controls.keys) == Set(live.controls.keys), "a control never disappears")

        // The Collection names every weapon and item, and both of the same name.
        let found = Set(detached.lists?["collection"]?.map(\.id) ?? [])
        try check(found.isSuperset(of: catalog.weapons.keys.map { "WeaponType." + $0 }) &&
                  found.isSuperset(of: ["ItemType.ROAST", "ItemType.RELIC_GRIMOIRE", "ItemType.FB_RAPIDFIRE",
                                        "WeaponType.FB_RAPIDFIRE"]) &&
                  detached.controls["unlockTarget"]?.variants?["collection"]?.list == "collection",
                  "single-item progression covers the whole Collection")
        try check(detached.lists?["collection"]?.allSatisfy { $0.button?.key == "vampireSurvivors.button.collectEntry" } == true &&
                  detached.lists?["characters"]?.allSatisfy { $0.button == nil } == true,
                  "collection choices collect; ordinary choices retain Unlock")
        try check(detached.lists?["pickups"]?.contains { ["COIN", "COINBAG1", "GEM"].contains($0.id) } == false,
                  "no pickup the game refuses to make")
    }

    // MARK: Requests

    static func requests(_ catalog: VampireSurvivorsCatalog, workbench: Any) throws {
        func request(_ command: String, _ params: BackendFields, owner: String? = nil) throws -> VampireSurvivorsRequest {
            guard let command = SelectedWorkerCommand(rawValue: command) else { throw Failure(message: command) }
            var params = params
            if ["set_profile_value", "set_powerup_rank", "max_powerup_rank", "max_all_powerups", "add_golden_eggs",
                "clear_character_eggs", "unlock_single", "bulk_progression"].contains(command.rawValue) {
                params["profileOwner"] = .string(owner ?? profile)
            } else {
                params["runOwner"] = .string(owner ?? run)
            }
            return try VampireSurvivorsRequest(command, params: params, catalog: catalog)
        }
        func refused(_ command: String, _ params: BackendFields, owner: String? = nil) throws {
            do { _ = try request(command, params, owner: owner) } catch is WorkerFailure { return }
            throw Failure(message: "accepted \(command) \(params)")
        }

        // The page's own limits are the Worker's limits.
        var edits = 0, actions = 0
        func walk(_ node: Any) throws {
            if let list = node as? [Any] { try list.forEach(walk) }
            guard let fields = node as? [String: Any] else { return }
            let action = fields["action"] as? [String: Any], command = action?["command"] as? String ?? ""
            let fixed = (action?["params"] as? [String: String] ?? [:]).mapValues(BackendValue.string)
            if ["set_run_value", "set_profile_value"].contains(command) {
                let percent = fields["percent"] as? [String: Any], scale = percent == nil ? 1.0 : 100
                guard let limits = percent ?? fields["count"] as? [String: Any],
                      let low = (limits["minimum"] as? NSNumber)?.doubleValue,
                      let high = (limits["maximum"] as? NSNumber)?.doubleValue else { throw Failure(message: "limits") }
                for (points, valid) in [(low, true), (high, true), (low - 1, false), (high + 1, false)] {
                    let params = fixed.merging(["value": BackendValue(number: points / scale)]) { old, _ in old }
                    if valid { _ = try request(command, params) } else { try refused(command, params) }
                }
                edits += 1
            } else if ["run_action", "bulk_progression", "max_all_powerups"].contains(command) {
                try check(try request(command, fixed).packet.utf8.count < 512, "fits one packet")
                actions += 1
            }
            try fields.values.forEach(walk)
        }
        try walk(workbench)
        try check(edits == VampireSurvivorsValue.run.count + VampireSurvivorsValue.profile.count &&
                  actions == VampireSurvivorsProjection.runActions.count + VampireSurvivorsCatalog.unlockCategories.count + 1,
                  "every value and action is on the page once")

        let instance: BackendValue = .string("weapon:0:WHIP")
        let packets: [(String, BackendFields, String)] = [
            ("set_run_value", ["field": .string("level"), "value": .integer(20)], "run_value:\(run):level:20"),
            ("set_run_value", ["field": .string("kills"), "value": .integer(999_999_999)], "run_value:\(run):kills:999999999"),
            ("set_run_value", ["field": .string("might"), "value": .init(number: 1.5)], "run_value:\(run):might:1.5"),
            ("set_equipment_level", ["instance": instance, "level": .integer(5)], "set_equipment_level:\(run):weapon:0:WHIP:5"),
            ("max_equipment_level", ["instance": instance], "set_equipment_level:\(run):weapon:0:WHIP:8"),
            ("remove_equipment", ["instance": instance], "remove_equipment:\(run):weapon:0:WHIP"),
            ("acquire_equipment", ["item": .string("POWER"), "level": .integer(5)], "acquire_equipment:\(run):passive:POWER:5"),
            ("grant_arcana", ["arcana": .string("4")], "grant_arcana:\(run):4"),
            ("spawn_treasure", ["chest": .string("normal")], "spawn_treasure:\(run):normal"),
            ("spawn_pickup", ["pickup": .string("ROAST")], "spawn_pickup:\(run):ROAST"),
            ("trigger_random_event", ["event": .string("CANDYBOX")], "trigger_random_event:\(run):CANDYBOX"),
            ("set_powerup_rank", ["powerup": .string("POWER"), "rank": .integer(0)], "set_powerup_rank:\(profile):POWER=0"),
            ("max_powerup_rank", ["powerup": .string("POWER")], "set_powerup_rank:\(profile):POWER=5"),
            ("add_golden_eggs", ["character": .string("ANTONIO"), "amount": .integer(100)],
             "add_golden_eggs:\(profile):ANTONIO:100"),
            ("clear_character_eggs", ["character": .string("ANTONIO")], "clear_character_eggs:\(profile):ANTONIO"),
            ("unlock_single", ["category": .string("stages"), "target": .string("FOREST")],
             "unlock_single:\(profile):stages:FOREST"),
            ("unlock_single", ["category": .string("collection"), "target": .string("ItemType.FB_RAPIDFIRE")],
             "unlock_single:\(profile):collection:ItemType.FB_RAPIDFIRE"),
        ]
        for (command, params, packet) in packets {
            let edit = try request(command, params)
            try check(edit.packet == packet, "\(edit.packet) is not \(packet)")
            let mutation = try edit.mutation()
            try check(mutation.admits(try read(status())) && !mutation.admits(try read(status(["isOnline": true]))) &&
                      !(try request(command, params, owner: other).mutation().admits(try read(status()))),
                      "only the shown owner, offline: " + command)
            try check(VampireSurvivorsRequest.recovered(method: command, context: mutation.proofContext) == edit &&
                      VampireSurvivorsRequest.recovered(method: "other", context: mutation.proofContext) == nil,
                      "the journal keeps the whole request")
            try refused(command, params.merging(["extra": .integer(1)]) { old, _ in old })
            try refused(command, params, owner: "not-an-owner")
        }
        for (command, params) in [
            ("set_run_value", ["field": .string("level"), "value": .init(number: 1.5)]),
            ("remove_equipment", ["instance": .string("weapon:x:WHIP")]),
            ("acquire_equipment", ["item": .string("NOT_AN_ITEM"), "level": .integer(1)]),
            ("grant_arcana", ["arcana": .string("101")]),
            ("trigger_random_event", ["event": .string("NOT_AN_EVENT")]),
            ("spawn_pickup", ["pickup": .string("COIN")]),
            ("unlock_single", ["category": .string("collection"), "target": .string("FB_RAPIDFIRE")]),
            ("set_powerup_rank", ["powerup": .string("POWER"), "rank": .integer(6)]),
            ("add_golden_eggs", ["character": .string("ANTONIO"), "amount": .integer(0)]),
            ("unlock_single", ["category": .string("achievements"), "target": .string("FOREST")]),
        ] as [(String, BackendFields)] { try refused(command, params) }
    }

    // MARK: Receipts

    static func receipts(_ catalog: VampireSurvivorsCatalog) throws {
        func proves(_ request: VampireSurvivorsRequest, _ status: [String: Any], confirmed: Bool = true,
                    entries: [String: String]? = nil, command: String? = nil) throws -> Bool {
            var receipt: [String: Any] = ["command": command ?? String(request.packet.prefix { $0 != ":" }),
                                          "confirmed": confirmed, "status": status]
            receipt["entries"] = entries
            return try request.mutation().decode(bytes(receipt)) != nil
        }
        let level = try VampireSurvivorsRequest(.setRunValue, params: [
            "runOwner": .string(run), "field": .string("level"), "value": .integer(20)], catalog: catalog)
        let after = try with("run", "values", ["level": 20])
        try check(try proves(level, after) && !proves(level, status()) && !proves(level, after, confirmed: false) &&
                  !proves(level, after, command: "status"), "a value is proved by its reading")

        // The same reading in another run or profile proves nothing here.
        func owned(_ group: String, by owner: String, _ fields: [String: Any]) throws -> [String: Any] {
            var fields = fields, values = fields[group] as! [String: Any]
            values["owner"] = owner
            fields[group] = values
            return fields
        }
        let instance: BackendValue = .string("weapon:1:WHIP")
        let commands: [(SelectedWorkerCommand, String, BackendFields, [String: Any])] = [
            (.setRunValue, "run", ["field": .string("level"), "value": .integer(20)], after),
            (.runAction, "run", ["action": .string("openMerchant")], try status()),
            (.spawnPickup, "run", ["pickup": .string("ROAST")], try status()),
            (.acquireEquipment, "run", ["item": .string("WHIP"), "level": .integer(3)], try status()),
            (.removeEquipment, "run", ["instance": instance], try status()),
            (.setEquipmentLevel, "run", ["instance": instance, "level": .integer(6)],
             try with("run", "equipment", [whip("weapon:0:WHIP"), whip("weapon:1:WHIP", level: 6)])),
            (.setProfileValue, "profile", ["field": .string("adventureStars"), "value": .integer(7)], try status()),
            (.addGoldenEggs, "profile", ["character": .string("ANTONIO"), "amount": .integer(5)], try status()),
            (.clearCharacterEggs, "profile", ["character": .string("ANTONIO")], try with("profile", "eggs", [:])),
            (.unlockSingle, "profile", ["category": .string("stages"), "target": .string("FOREST")], try status()),
            (.bulkProgression, "profile", ["category": .string("stages")], try status()),
        ]
        for (command, group, params, reading) in commands {
            var params = params
            params[group + "Owner"] = .string(group == "run" ? run : profile)
            let request = try VampireSurvivorsRequest(command, params: params, catalog: catalog)
            try check(try proves(request, reading), "its own owner's receipt: " + command.rawValue)
            try check(try !proves(request, owned(group, by: other, reading)) &&
                      !proves(request, reading.merging([group: NSNull()]) { _, new in new }),
                      "another owner's receipt: " + command.rawValue)
            guard let replacement = VampireSurvivorsRequest.recovered(
                method: command.rawValue, context: try request.mutation().proofContext) else { throw Failure(message: "recovered") }
            try check(try proves(replacement, reading) && !proves(replacement, owned(group, by: other, reading)),
                      "a replacement Worker judges alike: " + command.rawValue)
        }
        let raise = try VampireSurvivorsRequest(.setEquipmentLevel, params: [
            "runOwner": .string(run), "instance": instance, "level": .integer(6)], catalog: catalog)
        try check(try !proves(raise, with("run", "equipment", [whip("weapon:0:WHIP", level: 6), whip("weapon:1:WHIP")])),
                  "the same level on another copy is not this one's")
        let acquire = try VampireSurvivorsRequest(.acquireEquipment, params: [
            "runOwner": .string(run), "item": .string("WHIP"), "level": .integer(5)], catalog: catalog)
        try check(try !proves(acquire, status()) && proves(acquire, with("run", "equipment", [whip("weapon:0:WHIP", level: 5)])),
                  "a new item is proved at its level")
        let eggs = try VampireSurvivorsRequest(.addGoldenEggs, params: [
            "profileOwner": .string(profile), "character": .string("ANTONIO"), "amount": .integer(6)], catalog: catalog)
        try check(try !proves(eggs, status()), "fewer eggs than were added")

        let rank = try VampireSurvivorsRequest(.maxAllPowerups, params: ["profileOwner": .string(profile)], catalog: catalog)
        let all = Dictionary(uniqueKeysWithValues: catalog.powerups.keys.map { ($0, catalog.powerUpMaxRank($0)) })
        try check(try proves(rank, with("profile", "powerUps", all)) && !proves(rank, status()), "every rank is read back")

        let effect = VampireSurvivorsRequest.effect(.init(key: .bestTreasure, points: 1), method: "set_toggle")
        try check(effect.packet == "set_effect:bestTreasure:1" && effect.preferences == ["bestTreasure": 1],
                  "an effect carries the choice it saves")
        try check(try proves(effect, with("toggles", "bestTreasure", true)) && !proves(effect, status()),
                  "an effect is proved by its reading")

        let plan: [VampireSurvivorsSettings.Delta] = [.init(key: .speedPoints, points: 150), .init(key: .bestTreasure, points: 1)]
        guard let restore = VampireSurvivorsRequest.restore(plan) else { throw Failure(message: "restore") }
        try check(restore.packet == "restore_preferences:gameSpeed=150,bestTreasure=1" &&
                  VampireSurvivorsRequest.restore([]) == nil, "one packet restores what differs")
        var restored = try with("toggles", "bestTreasure", true)
        let partial = ["gameSpeed": "not_started", "bestTreasure": "confirmed"]
        try check(try proves(restore, restored, entries: partial), "an effect that did not start is not a failure")
        try check(try !proves(restore, restored, entries: ["bestTreasure": "confirmed"]) &&
                  !proves(restore, restored, entries: ["gameSpeed": "confirmed", "bestTreasure": "confirmed"]) &&
                  !proves(restore, restored, entries: ["gameSpeed": "unconfirmed", "bestTreasure": "confirmed"]),
                  "a restore needs an outcome and a reading for each setting")
        restored["speed"] = 1.5
        try check(try proves(restore, restored, entries: ["gameSpeed": "confirmed", "bestTreasure": "confirmed"]),
                  "a complete restore")

        let clear = VampireSurvivorsRequest.clear(resettingPreferences: false)
        try check(try proves(clear, status()) && !proves(clear, restored) && clear.preferences == nil,
                  "clearing is proved by neutral readings and keeps saved settings")
        try check(try clear.mutation().admits(read(status(["isOnline": true]))), "effects can always be cleared")
    }

    static func main() throws {
        let files = try CommandLine.arguments.dropFirst().map { try Data(contentsOf: URL(fileURLWithPath: $0)) }
        let catalog = try JSONDecoder().decode(VampireSurvivorsCatalog.self, from: files[0])
        try settings(catalog)
        try readings(catalog)
        try requests(catalog, workbench: JSONSerialization.jsonObject(with: files[1]))
        try receipts(catalog)
        print("vampire_survivors_connected_projection_ok")
    }
}
