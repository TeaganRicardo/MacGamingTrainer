import Foundation

/// An explicit offline claim, not a quest-status edit or a replay of the native event.
struct HadesSaveReward {
    struct Policy: Decodable {
        let resource: String
        let amount: Int
    }

    static let prefix = "questClaim:"
    static let maximum = 9_007_199_254_740_991
    static let invalid = SaveFailure("save_editor_invalid", "hades.saveEditor.error.invalidTypedValue",
                                      "Expected a completed, unclaimed prophecy and exact reward counters.")

    let quest: String
    let policy: Policy
    let claimed: Bool
    let balance: Int
    let lifetime: Int

    var id: String { Self.prefix + quest }
    var statusPath: [HadesCatalogKey] { ["GameState", "QuestStatus", .text(Data(quest.utf8))] }
    var balancePath: [HadesCatalogKey] { ["GameState", "Resources", .text(Data(policy.resource.utf8))] }
    var lifetimePath: [HadesCatalogKey] { ["GameState", "LifetimeResourcesGained", .text(Data(policy.resource.utf8))] }

    private static func table(_ value: HadesLuaValue, _ key: HadesCatalogKey) -> HadesLuaValue? {
        value.child(key, missing: .table(arrayCount: 0, entries: []))
    }

    private static func count(_ state: HadesLuaValue, _ owner: HadesCatalogKey, _ resource: HadesCatalogKey) -> Int? {
        guard case .number(let bits) = table(state, owner)?.child(resource, missing: .number(bits: 0)),
              let count = Int(exactly: Double(bitPattern: bits)), (0...maximum).contains(count) else { return nil }
        return count
    }

    init?(quest: String, file: HadesSaveDocument) throws {
        guard let policy = try HadesSaveCatalog.shared.get().questRewards[quest],
              let state = Self.table(file.values[0], "GameState"),
              let statuses = Self.table(state, "QuestStatus"),
              case .string(let status) = statuses.child(.text(Data(quest.utf8)), missing: .none),
              status.elementsEqual("Complete".utf8) || status.elementsEqual("CashedOut".utf8)
        else { return nil }

        let key = HadesCatalogKey.text(Data(policy.resource.utf8))
        guard let balance = Self.count(state, "Resources", key),
              let lifetime = Self.count(state, "LifetimeResourcesGained", key),
              (1...Self.maximum).contains(policy.amount) else { return nil }
        self.quest = quest
        self.policy = policy
        self.balance = balance
        self.lifetime = lifetime
        claimed = status.elementsEqual("CashedOut".utf8)
    }

    static func rows(_ file: HadesSaveDocument, ids: Set<String>? = nil) throws -> [Self] {
        try HadesSaveCatalog.shared.get().questRewards.keys.sorted().compactMap { name in
            guard ids?.contains(prefix + name) ?? true else { return nil }
            return try Self(quest: name, file: file)
        }
    }

    func row(_ catalog: HadesSaveCatalog, resources: HadesCatalog, language: String) -> SaveObject {
        let zh = language == "zh-CN", english = BackendFiles.localizedText("hades.worker.saveReward.grant.reward.and.mark.claimed", "en")
        let owner = catalog.names[quest]?[language] ?? quest
        let title = resources.resourceNames[Data(policy.resource.utf8)]?[language] ?? policy.resource
        let group = BackendFiles.localizedText("hades.worker.saveReward.fated.list.rewards", zh ? "zh-CN" : "en")
        let available = !claimed && max(balance, lifetime) <= Self.maximum - policy.amount
        let warning: String
        if claimed {
            warning = BackendFiles.localizedText("hades.worker.saveReward.reward.already.claimed", zh ? "zh-CN" : "en")
        } else if available {
            warning = BackendFiles.localizedText("hades.worker.saveReward.stages.0.1.and.records.lifetime.gains.does.not.reevaluate.in.gam", zh ? "zh-CN" : "en", [String(describing: title), String(describing: policy.amount)])
        } else {
            warning = BackendFiles.localizedText("hades.worker.saveReward.granting.this.reward.would.exceed.the.save.s.integer.precision", zh ? "zh-CN" : "en")
        }
        return ["id": id, "domain": "narrative", "name": zh ? BackendFiles.localizedText("hades.worker.saveReward.grant.reward.and.mark.claimed", "zh-CN") : english,
                "englishName": english, "owner": owner, "ownerId": id, "group": group, "groupId": id,
                "valueType": "boolean", "displayValue": String(claimed), "value": HadesLuaValue.boolean(claimed).typed,
                "operations": available ? ["set"] : [], "editable": available, "hasChildren": false, "warning": warning]
    }
}
