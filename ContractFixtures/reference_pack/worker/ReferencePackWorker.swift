import Foundation

typealias SelectedWorkerAdapter = ReferencePackWorker

/// The smallest Worker with a declared workbench. It has no game: its values
/// live in this process, which is what an offline action needs. Its profiles
/// and its save file are real.
final class ReferencePackWorker: WorkerAdapter {
    private struct Item {
        var id: String
        var level: Int64 = 1
        var quality = "plain"
        var charms = ["ember", "ember"]
    }

    private static let goldLimit: Int64 = 9999
    private static let levels: ClosedRange<Int64> = 1...50
    private static let qualities = ["plain", "fine", "rare"]
    /// In reading order, with the group each skill belongs to.
    private static let skills = [("strike", "attack"), ("volley", "attack"), ("block", "defense")]
    private static let charms = ["ember", "frost", "echo"]
    private static let ranges: [String: ClosedRange<Double>] = [
        "health": 1...999, "maxHealth": 1...999, "arrows": 0...20, "power": 0.25...3, "gameSpeed": 0.25...3, "luck": 0...100,
    ]
    /// Luck has no percentage of its own until the player sets one.
    private static let nativeLuck = -1.0

    /// The names of the sample's items, as a real game would bring them.
    private let items: [WorkbenchState.Choice]
    private var enabled = false
    private var gold: Int64 = 100
    private var gifts: Int64 = 0
    private var values = ["health": 80, "maxHealth": 100, "arrows": 5, "power": 1, "gameSpeed": 1, "luck": nativeLuck]
    private var slots = ["main": Item(id: "sword"), "side": Item(id: "bow")]
    private var slot = "main"
    private var learned: Set<String> = []
    private let profiles: ReferencePackProfiles
    private let saves: WorkerSave<ReferencePackSave>
    private let diagnostics = WorkerDiagnosticsReport()

    init(dataDirectory: URL) throws {
        profiles = ReferencePackProfiles(dataDirectory: dataDirectory, ranges: Self.ranges, isNative: Self.isNative)
        saves = try WorkerSave(dataDirectory: dataDirectory, codec: ReferencePackSave())
        let table = WorkerConfiguration.manifestURL.deletingLastPathComponent().appendingPathComponent("items.json")
        items = try JSONDecoder().decode([WorkbenchState.Choice].self, from: Data(contentsOf: table))
    }

    func configureSessionIdentity(_ identity: BackendProtocolExpectation) { diagnostics.configure(identity: identity) }

    func close() { saves.editor.close() }

    private static func isNative(_ field: String, _ value: Double) -> Bool { field == "luck" && value == nativeLuck }

    private var workbench: WorkbenchState {
        let item = slots[slot]!
        let equipped: BackendFields = ["slot": .string(slot)]
        var controls: [String: WorkbenchState.Control] = [
            "enabled": .init(value: .bool(enabled), active: false),
            "gold": .init(value: .integer(gold), binding: ["expectedGold": .integer(gold)]),
            "gifts": .init(value: .integer(gifts)),
            "addGold": .init(
                issue: gold >= Self.goldLimit ? .init("referencePack.issue.full", arguments: [String(Self.goldLimit)]) : nil,
                binding: ["expectedGold": .integer(gold)]
            ),
            "slot": .init(value: .string(slot), choices: slots.keys.sorted().map { choice(for: slots[$0]!, slot: $0) }),
            "setLevel": .init(binding: equipped),
            "level": .init(value: .integer(item.level)),
            "setQuality": .init(binding: equipped),
            "quality": .init(value: .string(item.quality), list: "qualities"),
            "learnSkill": .init(),
            "skillGroup": .init(choices: ["attack", "defense"].map { .init(id: $0, title: .init("referencePack.skillGroup." + $0)) },
                                selected: .string("attack")),
            "skill": .init(choices: Self.skills.map { id, group in
                let known = learned.contains(id)
                return .init(id: id, title: .init("referencePack.skill." + id),
                             detail: known ? [.init("referencePack.skill.learned")] : nil, group: group, enabled: !known)
            }),
            "forgetSkills": .init(issue: learned.isEmpty ? .init("referencePack.issue.noSkills") : nil),
            "changeCharm": .init(binding: equipped),
            "charm": .init(choices: charmChoices(for: item)),
            "takeItem": .init(binding: equipped),
            "takeLevel": .init(selected: .integer(1)),
            "takeQuality": .init(list: "qualities", selected: .string("plain")),
            "item": .init(choices: items),
        ]
        for (id, value) in values {
            controls[id] = .init(value: BackendValue(number: value),
                                 readback: id == "gameSpeed" || id == "power" ? .init(kind: .setting) : nil)
        }
        controls["health"]?.ceiling = BackendValue(number: values["maxHealth"]!)
        controls["arrows"]?.capacity = Int(Self.ranges["arrows"]!.upperBound)
        return WorkbenchState(
            connected: false, status: .init("referencePack.status.offline"), controls: controls,
            lists: ["qualities": Self.qualities.map { .init(id: $0, title: .init("referencePack.quality." + $0)) }],
            settings: ["enabled": .bool(enabled), "values": .object(values.mapValues(BackendValue.init(number:)))]
        )
    }

    /// One picker removes what the item has and adds what it does not have.
    private func charmChoices(for item: Item) -> [WorkbenchState.Choice] {
        Self.charms.sorted { item.charms.contains($0) && !item.charms.contains($1) }.map { charm in
            let count = item.charms.count { $0 == charm }, change = count > 0 ? "remove" : "add"
            return .init(id: change + ":" + charm, title: .init("referencePack.charm." + charm),
                         section: .init("referencePack.charm." + (count > 0 ? "current" : "available")), count: count,
                         button: .init("referencePack.charm." + change), destructive: count > 0)
        }
    }

    private func choice(for item: Item, slot: String) -> WorkbenchState.Choice {
        var choice = items.first { $0.id == item.id }!
        choice.id = slot
        choice.detail = [.init("referencePack.level.detail", arguments: [String(item.level)]),
                         .init("referencePack.quality." + item.quality)]
        return choice
    }

    func response(_ request: WorkerInvocation) throws -> any WorkerResponse {
        // Core Save and its editor answer these; the sample only reads and writes the file format.
        if request.command.hasPrefix("core.save.") {
            return try saves.service.managementReply(request.command, fields: request.params)
        }
        if request.command.hasPrefix("save_editor_") {
            return WorkerReply(try saves.dispatch(request.command, params: request.moduleParameters())).wireResponse
        }
        let params = request.params
        let command = SelectedWorkerCommand(rawValue: request.command)
        switch command {
        case .status: break
        case .listProfiles, .saveProfile, .loadProfile, .deleteProfile, .manageNewerProfile:
            let result = try profiles.run(command, params: request.moduleParameters(), current: (enabled, values)) {
                (enabled, values) = $0
            }
            guard command == .loadProfile else { return WorkerReply(result).wireResponse }
            return TypedWorkerReply(body: WorkbenchReport(workbench: workbench, profiles: try result["profiles"].map(BackendValue.init),
                                                          shortcuts: try result["shortcuts"].map(BackendValue.init)),
                                    target: .independent)
        case .diagnostics:
            let checks = [("session", WorkerConfiguration.displayName), ("profiles", String(try profiles.count()))]
            return WorkerReply(["diagnostics": diagnostics.make(checks: checks.map { id, detail in
                ["id": id, "name": "referencePack.diagnostics." + id, "ok": true,
                 "detail": "referencePack.diagnostics.\(id).detail", "detailArguments": [detail]]
            }, state: ["enabled": enabled])]).wireResponse
        case .restoreSettings:
            guard let settings = profiles.settings(request.moduleParameters()) else { throw WorkerFailure.invalid("unknown settings") }
            (enabled, values) = settings
        case .liveSet: throw WorkerFailure("not_running", "referencePack.error.notRunning")
        case .setEnabled:
            guard case .bool(let value)? = params["value"] else { throw WorkerFailure.invalid("value must be a boolean") }
            enabled = value
        case .setGold:
            guard params["expectedGold"] == .integer(gold) else {
                throw WorkerFailure("stale_action", "referencePack.error.changed")
            }
            gold = try integer(params["value"], in: 0...Self.goldLimit)
        case .addGold:
            guard params["expectedGold"] == .integer(gold) else {
                throw WorkerFailure("stale_action", "referencePack.error.changed")
            }
            gold = min(Self.goldLimit, gold + (try integer(params["amount"], in: 0...Self.goldLimit)))
            gifts += 1
        case .setValue where params["field"] == .string("gifts"):
            gifts = try integer(params["value"], in: 0...Self.goldLimit)
        case .setValue:
            guard case .string(let field)? = params["field"], var range = Self.ranges[field],
                  let value = params["value"]?.number else { throw WorkerFailure.invalid("unknown value") }
            if field == "health" { range = 1...values["maxHealth"]! }
            guard range.contains(value) || Self.isNative(field, value) else { throw outside(range) }
            values[field] = value
            if field == "maxHealth" { values["health"] = min(values["health"]!, value) }
        case .selectSlot: slot = try option(params["slot"], of: slots.keys.sorted())
        case .setLevel: slots[try equippedSlot(params)]!.level = try integer(params["level"], in: Self.levels)
        case .setQuality: slots[try equippedSlot(params)]!.quality = try option(params["quality"], of: Self.qualities)
        case .learnSkill:
            learned.insert(try option(params["skill"], of: Self.skills.map(\.0).filter { !learned.contains($0) }))
        case .forgetSkills:
            // The game may have started while this offline request waited in the queue.
            guard try !saves.service.running() else {
                throw WorkerFailure("game_running", "host.backend.error.gameRunning", arguments: [WorkerConfiguration.displayName])
            }
            guard !learned.isEmpty else { throw WorkerFailure("nothing_to_do", "referencePack.issue.noSkills") }
            learned = []
        case .changeCharm:
            let slot = try equippedSlot(params)
            let change = try option(params["charm"], of: charmChoices(for: slots[slot]!).map(\.id)).split(separator: ":").map(String.init)
            if change[0] == "add" { slots[slot]!.charms.append(change[1]) }
            else { slots[slot]!.charms.remove(at: slots[slot]!.charms.firstIndex(of: change[1])!) }
        case .takeItem:
            slots[try equippedSlot(params)] = Item(
                id: try option(params["item"], of: items.map(\.id)), level: try integer(params["level"], in: Self.levels),
                quality: try option(params["quality"], of: Self.qualities)
            )
        case .disableAll:
            enabled = false
            values.merge(["power": 1, "gameSpeed": 1, "luck": Self.nativeLuck]) { $1 }
        default: throw WorkerFailure.invalid("unknown reference-pack command")
        }
        var report = workbench
        if command == .addGold {
            report.notice = .init(text: .init("referencePack.addGold.receipt"), tone: .success)
        }
        return TypedWorkerReply(body: WorkbenchReport(workbench: report), target: .independent)
    }

    /// The slot that the action was shown for. Another one may be selected by now.
    private func equippedSlot(_ params: BackendFields) throws -> String {
        guard params["slot"] == .string(slot) else { throw WorkerFailure("stale_action", "referencePack.error.choice") }
        return slot
    }

    private func option(_ value: BackendValue?, of options: [String]) throws -> String {
        guard case .string(let id)? = value, options.contains(id) else {
            throw WorkerFailure("invalid_value", "referencePack.error.choice")
        }
        return id
    }

    private func integer(_ value: BackendValue?, in range: ClosedRange<Int64>) throws -> Int64 {
        guard case .integer(let number)? = value, range.contains(number) else {
            throw outside(Double(range.lowerBound)...Double(range.upperBound))
        }
        return number
    }

    private func outside(_ range: ClosedRange<Double>) -> WorkerFailure {
        WorkerFailure("invalid_value", "referencePack.error.range",
                      arguments: [range.lowerBound, range.upperBound].map { $0.formatted(.number.grouping(.never)) })
    }
}
