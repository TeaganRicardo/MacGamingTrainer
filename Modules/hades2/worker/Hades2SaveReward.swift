import Foundation

struct Hades2SaveReward {
    static let conflict = SaveFailure("invalid_request", "hades2.saveEditor.error.typedLuaConflict",
        "Save Editor explicit reward and another action affect the same saved owner; revise or remove one intent.")

    let name: String
    let policy: Hades2SaveSources.Reward
    let before: Bool
    var id: String { "questClaim:" + name }
    var resource: String { policy.resource }
    var counters: [[String]] {
        [["GameState", "Resources", resource], ["GameState", "LifetimeResourcesGained", resource],
         ["CurrentRun", "ResourcesGained", resource]]
    }
    var status: [String] { ["GameState", "QuestStatus", name] }
    var completed: [String] { ["GameState", "QuestsCompleted", name] }
    static let last = ["GameState", "UnviewedLastResourceGained"]

    func check(_ raw: Hades2SaveAdvanced.RawPaths) throws {
        for path in [status, completed] + counters + policy.callbackPaths { try raw.check(path) }
        if !policy.ignoreLast { try raw.check(Self.last) }
    }
    struct Stage {
        let grant: Bool
        let evidence: Hades2SaveSources.Reward
    }

    private static func counter(_ field: LuaValue?) throws -> Int {
        guard let field else { return 0 }
        guard case .number(let bits) = field, let amount = Hades2SaveGift.count(Double(bitPattern: bits)) else {
            throw Hades2SaveSources.invalid("Reward counter is not an exact non-negative integer.")
        }
        return amount
    }

    init(_ identifier: String, file: Hades2SaveDocument, source: Hades2SaveSources) throws {
        do {
            try self.init(validating: identifier, file: file, source: source)
        } catch is Hades2SaveDocument.Lookup {
            throw Hades2SaveSources.invalid("Ambiguous or unsupported quest reward record.")
        }
    }

    private init(validating identifier: String, file: Hades2SaveDocument, source: Hades2SaveSources) throws {
        name = String(identifier.dropFirst("questClaim:".count))
        policy = try source.reward(for: name)
        switch try file.claimField(["GameState", "QuestStatus", name]) {
        case nil, .null: before = false
        case .string(let data): before = data.elementsEqual("CashedOut".utf8)
        default: throw Hades2SaveSources.invalid("Save Editor quest reward status has an incompatible type.")
        }
        for path in counters { _ = try Self.counter(file.claimField(path)) }
        if !policy.ignoreLast {
            switch try file.claimField(Self.last) {
            case nil, .null, .string: break
            default: throw Hades2SaveSources.invalid("Incompatible last-resource record.")
            }
        }
        switch try file.claimField(completed) {
        case .boolean, .null, nil: break
        default: throw Hades2SaveSources.invalid("Save Editor value does not match its writable Lua type: boolean")
        }
        if let path = policy.callbackPaths.first, let traits = try file.claimField(path) {
            if case .null = traits { return }
            guard case .table = traits else { throw Hades2SaveSources.invalid("Unknown callback owner.") }
            var total = 0.0
            var array = [Int: LuaValue]()
            var duplicates = Set<Int>()
            for (key, item) in traits.entries {
                if case .number(let bits) = key, let i = Int(exactly: Double(bitPattern: bits)),
                   array.updateValue(item, forKey: i) != nil { duplicates.insert(i) }
            }
            for i in 1...(array.count + 1) {
                guard !duplicates.contains(i) else { throw Hades2SaveSources.invalid("Ambiguous callback trait.") }
                guard let item = array[i] else { break }
                if case .null = item { break }
                switch try item.child("GiftPointHealthMultiplier") {
                case nil, .null: break
                case .number(let bits) where Double(bitPattern: bits).isFinite: total += Double(bitPattern: bits)
                default: throw Hades2SaveSources.invalid("Unsupported reward callback multiplier.")
                }
            }
            guard total <= 0 else {
                throw Hades2SaveSources.invalid("A positive GiftPointHealthMultiplier requires processed native health-trait setup; edit the resource and quest status directly instead.")
            }
        }
    }

    private static func descriptor(_ name: String, labels: [String: String], zh: Bool) -> SaveObject {
        let english = BackendFiles.localizedText("hades2.worker.saveReward.grant.reward.and.mark.claimed", "en")
        return ["id": "questClaim:" + name, "domain": "questRewards", "rawId": name,
                "path": ["GameState", "QuestStatus", name], "entityId": "quest:" + name,
                "entityName": labels[name] ?? name, "group": BackendFiles.localizedText("hades2.worker.saveReward.fated.list.rewards", zh ? "zh-CN" : "en"),
                "name": zh ? BackendFiles.localizedText("hades2.worker.saveReward.grant.reward.and.mark.claimed", "zh-CN") : english, "englishName": english,
                "valueType": "boolean", "choices": [false, true]]
    }

    func row(_ text: Hades2InstalledText?, _ language: String) -> SaveObject {
        let labels = text?.index(language: language).displayNames ?? [:]
        var row = Self.descriptor(name, labels: labels, zh: language == "zh-CN")
        row["operations"] = ["set"]
        row["value"] = before
        row["displayValue"] = String(before)
        row["editable"] = !before
        return row
    }

    // These are stored observations, not permission to grant a reward or
    // edit arbitrary Lua keys. Keep the same occurrence IDs as Advanced.
    static func records(_ file: Hades2SaveDocument, text: Hades2InstalledText?, zh: Bool) -> [SaveObject] {
        typealias Key = Hades2SaveAdvanced.Key
        let browser = Hades2SaveAdvanced(zh: zh)
        let owners: [(path: [String], field: String?, en: String, cn: String)] = [
            (["GameState", "LifetimeResourcesGained"], nil, BackendFiles.localizedText("hades2.worker.saveReward.lifetime.gains", "en"), BackendFiles.localizedText("hades2.worker.saveReward.lifetime.gains", "zh-CN")),
            (["CurrentRun", "ResourcesGained"], nil, BackendFiles.localizedText("hades2.worker.saveReward.current.run.gains", "en"), BackendFiles.localizedText("hades2.worker.saveReward.current.run.gains", "zh-CN")),
            (Array(last.dropLast()), last.last, BackendFiles.localizedText("hades2.worker.saveReward.last.unviewed.resource.reward", "en"), BackendFiles.localizedText("hades2.worker.saveReward.last.unviewed.resource.reward", "zh-CN")),
        ]
        let known = Set(Hades2SaveCodec.resourceIDs)
        let en = text?.index(language: "en").displayNames ?? [:]
        let cn = text?.index(language: "zh-CN").displayNames ?? [:]
        var rows = [SaveObject]()
        for owner in owners {
            // A missing or ambiguous owner cannot identify its children.
            guard let table = try? file.claimField(owner.path), case .table(_, let entries) = table else { continue }
            let prefix = owner.path.map(Key.text)
            let duplicates = Hades2SaveAdvanced.duplicateKeys(entries)
            for (i, entry) in entries.enumerated() {
                guard case .string = entry.key, owner.field == nil || entry.key.text == owner.field else { continue }
                let key = Key(entry.key)
                var row = browser.physical(prefix, i, key, entry.value, duplicates.contains(key))
                let raw = key.display
                func title(_ label: String, _ names: [String: String]) -> String {
                    guard owner.field == nil else { return label }
                    guard known.contains(raw), let name = names[raw], !name.isEmpty else { return label + " · " + raw }
                    return label + " · " + name
                }
                let english = title(owner.en, en), chinese = title(owner.cn, cn)
                row["name"] = zh ? chinese : english
                row["englishName"] = owner.field == nil ? owner.en + " · " + raw : owner.en
                row["group"] = BackendFiles.localizedText("hades2.worker.saveReward.reward.records", zh ? "zh-CN" : "en")
                row["_search"] = [zh ? english : chinese, BackendFiles.localizedText("hades2.worker.saveReward.reward.records", zh ? "en" : "zh-CN")]
                rows.append(row)
            }
        }
        return rows
    }

    static func rows(file: Hades2SaveDocument, source: Result<Hades2SaveSources, Error>,
                     language: String, search: Bool, names: (String) -> [String: String]) throws -> [SaveObject] {
        let zh = language == "zh-CN", labels = names(language)
        let statuses = try? file.gameState().child("QuestStatus")
        var names = statuses.map(Hades2SaveQuest.observed) ?? []
        if search, case let .success(snapshot) = source { names.formUnion(snapshot.knownQuests) }
        return try names.sorted().map { name in
            var row = descriptor(name, labels: labels, zh: zh)
            do {
                let claim = try Self("questClaim:" + name, file: file, source: source.get())
                row["value"] = claim.before
                row["editable"] = !claim.before
                row["mutationKinds"] = claim.before ? [] : ["set"]
                row["rewardResource"] = claim.resource
                row["rewardAmount"] = claim.policy.amount
                if claim.before {
                    row["reason"] = BackendFiles.localizedText("hades2.worker.saveReward.already.claimed.no.duplicate.reward.is.granted", zh ? "zh-CN" : "en")
                } else {
                    let grant = (labels[claim.resource] ?? claim.resource) + " × " + String(claim.policy.amount)
                    row["reason"] = zh
                        ? BackendFiles.localizedText("hades2.worker.saveReward.offline.grant", "zh-CN") + grant + BackendFiles.localizedText("hades2.worker.saveReward.records.inventory.lifetime.and.currentrun.gains.and.marks.claime", "zh-CN")
                        : BackendFiles.localizedText("hades2.worker.saveReward.offline.grant", "en") + grant + BackendFiles.localizedText("hades2.worker.saveReward.records.inventory.lifetime.and.currentrun.gains.and.marks.claime", "en")
                    row["warning"] = row["reason"]
                }
            } catch let error as SaveFailure {
                row["value"] = NSNull()
                row["editable"] = false
                row["mutationKinds"] = [String]()
                row["reasonDiagnostic"] = error.description
                row["reason"] = zh
                    ? BackendFiles.localizedText("hades2.worker.saveReward.this.offline.grant.cannot.be.resolved", "zh-CN") + error.description + BackendFiles.localizedText("hades2.worker.saveReward.ordinary.quest.and.resource.fields.remain.editable", "zh-CN")
                    : BackendFiles.localizedText("hades2.worker.saveReward.this.offline.grant.cannot.be.resolved", "en") + error.description + BackendFiles.localizedText("hades2.worker.saveReward.ordinary.quest.and.resource.fields.remain.editable", "en")
            }
            return row
        }
    }

    struct Receipt {
        let claim: Hades2SaveReward
        let effect: SaveObject

        func localized(_ text: Hades2InstalledText?, _ language: String) -> SaveObject {
            var row = effect
            let path = row["path"] as! [String]
            let labels = ["Resources": (BackendFiles.localizedText("hades2.worker.saveReward.resource.balance", "zh-CN"), BackendFiles.localizedText("hades2.worker.saveReward.resource.balance", "en")),
                          "LifetimeResourcesGained": (BackendFiles.localizedText("hades2.worker.saveReward.lifetime.resource.gains", "zh-CN"), BackendFiles.localizedText("hades2.worker.saveReward.lifetime.resource.gains", "en")),
                          "ResourcesGained": (BackendFiles.localizedText("hades2.worker.saveReward.currentrun.resource.gains", "zh-CN"), BackendFiles.localizedText("hades2.worker.saveReward.currentrun.resource.gains", "en")),
                          "QuestsCompleted": (BackendFiles.localizedText("hades2.worker.saveReward.quest.completion.history", "zh-CN"), BackendFiles.localizedText("hades2.worker.saveReward.quest.completion.history", "en")),
                          "UnviewedLastResourceGained": (BackendFiles.localizedText("hades2.worker.saveReward.last.gained.resource.indicator", "zh-CN"), BackendFiles.localizedText("hades2.worker.saveReward.last.gained.resource.indicator", "en"))]
            let pair = labels[path[1]]!
            var name = language == "zh-CN" ? pair.0 : pair.1
            if path.count == 3 { name += " · " + (text?.index(language: language).displayNames[path[2]] ?? path[2]) }
            row["name"] = name
            return row
        }
    }

    // Apply once in canonical ID order. Physical effect ownership is a separate
    // decision: use the last staged contributor to that exact counter/scalar.
    static func project(_ claims: [Self], in file: inout Hades2SaveDocument) throws -> [Receipt] {
        guard !claims.isEmpty else { return [] }
        let source = file
        var owners = [[String]: Self]()
        for claim in claims {
            owners[claim.completed] = claim
            for path in claim.counters { owners[path] = claim }
        }
        for claim in claims.sorted(by: { $0.id < $1.id }) {
            for path in claim.counters {
                let count = try counter(file.claimField(path)) + claim.policy.amount
                guard count <= Hades2SaveCodec.maxInteger else { throw Hades2SaveSources.invalid("Reward total exceeds Lua integer range.") }
                try file.writeClaim(path, .number(bits: Double(count).bitPattern))
            }
            if !claim.policy.ignoreLast {
                try file.writeClaim(last, .string(Data(claim.resource.utf8)))
                owners[last] = claims.last { !$0.policy.ignoreLast && $0.resource == claim.resource }
            }
            try file.writeClaim(claim.status, .string(Data("CashedOut".utf8)))
            try file.writeClaim(claim.completed, .boolean(true))
        }
        return try owners.keys.sorted(by: { $0.lexicographicallyPrecedes($1) }).compactMap { path in
            func item(_ doc: Hades2SaveDocument) throws -> NSObject {
                switch try doc.claimField(path) {
                case nil, .null: return NSNull()
                case .boolean(let value): return NSNumber(value: value)
                case .number(let bits): return NSNumber(value: Double(bitPattern: bits))
                case .string(let data):
                    if let text = String(data: data, encoding: .utf8) { return text as NSString }
                    fallthrough
                default: throw Hades2SaveSources.invalid("Unsupported reward record.")
                }
            }
            let before = try item(source), after = try item(file)
            guard !before.isEqual(after) else { return nil }
            return Receipt(claim: owners[path]!, effect: [
                "id": "linked:questReward:" + path.joined(separator: "/"),
                "domain": "questRewards", "rawId": path.last!,
                "name": "Quest reward · " + path.dropFirst().joined(separator: " / "),
                "path": path, "operation": "set", "before": before, "after": after,
            ])
        }
    }
}
