import Foundation

/// The resident catalog is the sole authority for exact acquisition: its
/// physical option ID, strategy, rarity and level capabilities travel in the
/// selected operation's binding. A detached directory is browse-only.
enum Hades2PackAcquisition {
    typealias Control = WorkbenchState.Control
    typealias Choice = WorkbenchState.Choice
    typealias Variant = WorkbenchState.InputVariant
    typealias SubjectAction = WorkbenchState.SubjectAction
    private static let unavailable = WorkbenchState.Text("host.workbench.unavailable")

    private static func text(_ value: BackendValue?) -> String? {
        Hades2PackWorkbench.string(value).flatMap { $0.isEmpty ? nil : $0 }
    }
    private static func fields(_ value: BackendValue?) -> BackendFields { Hades2PackWorkbench.object(value) }
    private static func strings(_ value: BackendValue?) -> [String] {
        if case .array(let array) = value { return array.compactMap(text) }
        return []
    }
    private static func localized(_ key: String, _ language: String) -> String { BackendFiles.localizedText(key, language) }
    private static func names(_ row: BackendFields, en: String = "englishName", zh: String = "name",
                              fallback: String = "hades2.spawn.unnamedEffect") -> [String:String] {
        let english = text(row[en]), chinese = text(row[zh])
        return ["en": english ?? chinese ?? localized(fallback, "en"),
                "zh-CN": chinese ?? english ?? localized(fallback, "zh-CN")]
    }
    private static func ordered(_ state: BackendFields) -> [BackendFields] {
        Hades2PackWorkbench.rows(state["rewards"] ?? state["boons"]).filter { $0["group"] == .string("exact") }.sorted {
            for key in ["sortSection", "sortGroup", "sortOrder"] {
                let left = $0[key]?.number ?? .infinity, right = $1[key]?.number ?? .infinity
                if left != right { return left < right }
            }
            return (text($0["id"]) ?? "") < (text($1["id"]) ?? "")
        }
    }
    private static func group(_ row: BackendFields) -> (String, [String:String]) {
        let given = fields(row["sourceGroup"])
        if let id = text(given["id"]), let en = text(given["englishTitle"]), let zh = text(given["title"]) {
            return (id, ["en":en,"zh-CN":zh])
        }
        let mode = text(row["acquisitionMode"]) ?? "", source = text(row["sourceId"]) ?? ""
        let systems = ["arcana":"CardPlural", "keepsake":"Keepsakes", "familiar":"FamiliarPlural",
                       "weaponAspect":"Aspect", "weaponBase":"Aspect", "biomeState":"Biome",
                       "seleneSpell":"SpellScreenMenu_Title", "seleneTalent":"TalentScreenMenu_Title",
                       "echoLastRunExact":"EchoChoiceMenu_LastRun", "hammerNative":"WeaponUpgradeChoiceMenu_Title"]
        if mode == "storeTrait" || ["WellShop","RoomShop","TemporaryEffects"].contains(source) {
            return ("native:WellShop_Title", ["en":localized("hades2.traits.family.temporary","en"),
                                           "zh-CN":localized("hades2.traits.family.temporary","zh-CN")])
        }
        let id = systems[mode].map { "native:" + $0 } ?? (source.isEmpty ? "trait:" + (text(row["trait"]) ?? text(row["id"])!) : "source:" + source)
        let en = text(row["englishSectionTitle"]) ?? text(row["sourceEnglishName"])
        let zh = text(row["sectionTitle"]) ?? text(row["sourceName"])
        return (id, ["en":en ?? zh ?? names(row)["en"]!, "zh-CN":zh ?? en ?? names(row)["zh-CN"]!])
    }
    private static func searchTerms(_ row: BackendFields) -> [String] {
        ["trait","targetId","targetID","sourceId","sourceName","sourceEnglishName","sectionTitle","englishSectionTitle","category","englishCategory"].compactMap { text(row[$0]) }
    }
    private static func rarity(_ value: String) -> Choice {
        let key = "hades2.rarity." + value
        if BackendFiles.localizedTextIfPresent(key, "en") != nil { return .init(id: value, title: .init(key)) }
        return .init(id: value, names: ["en":value,"zh-CN":value])
    }
    private static func defaultRarity(_ values: [String], order: [String]) -> String? {
        if values.contains("Heroic") { return "Heroic" }
        let ordered = order.filter(values.contains)
        if let index = order.firstIndex(of: "Heroic"), let below = order.prefix(index).last(where: values.contains) {
            return below
        }
        return ordered.first ?? values.first
    }
    /// Keep an ordered menu once for all rewards and blessings that share it.
    /// Its IDs are opaque on the wire, including their original UTF-8 spelling.
    private struct RarityLists {
        var lists: [String: [Choice]] = [:]
        private var ids: [[Data]: String] = [:]

        mutating func list(for values: [String]) -> String {
            let key = values.map { Data($0.utf8) }
            if let existing = ids[key] { return existing }
            let id = "rarity" + String(lists.count)
            lists[id] = values.map(rarity)
            ids[key] = id
            return id
        }
    }
    private static func settings(_ rows: [BackendFields], order: [String], lists: inout RarityLists)
        -> (rarity: [String:Variant], level: [String:Variant]) {
        var rarities:[String:Variant] = [:], levels:[String:Variant] = [:]
        for row in rows {
            guard let id = text(row["id"]) else { continue }
            let values = strings(row["rarities"])
            if let preferred = defaultRarity(values, order: order) {
                rarities[id] = .init(value: values.count == 1 ? .string(preferred) : nil,
                    selected: .string(preferred), list: lists.list(for: values), inputEnabled: values.count > 1)
            } else { rarities[id] = .init(omitted: true) }
            if row["supportsLevel"] == .bool(true) {
                levels[id] = .init(selected: .integer(1))
            } else { levels[id] = .init(omitted: true) }
        }
        return (rarities, levels)
    }
    private static func evidence(_ row: BackendFields, generation: String, revision: BackendValue?, source: String? = nil) -> BackendValue {
        var fields: BackendFields = ["generation": .string(generation), "source": source.map(BackendValue.string) ?? .null,
            "id": row["id"]!, "trait": text(row["trait"]).map(BackendValue.string) ?? row["id"]!, "mode":row["acquisitionMode"] ?? .string(""),
            "rarities":row["rarities"] ?? .array([]), "supportsLevel": .bool(row["supportsLevel"] == .bool(true))]
        fields["catalogRevision"] = revision
        return .object(fields)
    }

    static func project(_ state: BackendFields, ready: Bool) -> (controls: [String: Control], lists: [String: [Choice]]) {
        let rows = ordered(state), generation = ready && state["workbenchCatalogBrowsableOnly"] != .bool(true) ? text(state["catalogGeneration"]) : nil
        let capabilities = fields(state["capabilities"]), order = strings(state["nativeRarityOrder"])
        let issue = fields(state["catalogIssue"])
        let unavailable = text(issue["key"]).map { WorkbenchState.Text($0, arguments: strings(issue["arguments"])) } ?? Self.unavailable
        let exact = rows.filter { $0["acquisitionMode"] != .string("chaosBlessing") && $0["acquisitionMode"] != .string("chaosCurse") }
        let blessings = rows.filter { $0["acquisitionMode"] == .string("chaosBlessing") }
        let curses = rows.filter { $0["acquisitionMode"] == .string("chaosCurse") }
        var sources:[Choice] = [], variants:[String:Variant] = [:], exactEvidence:BackendFields = [:], forceEvidence:BackendFields = [:]
        var forceActions:[String:SubjectAction] = [:]
        let canExact = capabilities["acquireExactReward"] == .bool(true)
        for row in exact {
            guard let id = text(row["id"]) else { continue }
            let (parent, labels) = group(row)
            if variants[parent] == nil {
                sources.append(.init(id: parent, names: labels))
                variants[parent] = .init(choices: [])
            }
            let browsable = Hades2PackScenes.isBrowsable(row)
            if browsable { sources[sources.firstIndex(where:{$0.id == parent})!].browsable = true }
            variants[parent]!.choices!.append(.init(id:id,names:names(row),help:Hades2PackScenes.description(row),sectionNames:labels,browsable:browsable ? true : nil,searchTerms:searchTerms(row)))
            let force = ["keepsake","weaponAspect","arcana"].contains(text(row["acquisitionMode"]) ?? "")
            forceActions[id] = .init(button: .init(row["acquisitionMode"] == .string("arcana") ? "hades2.spawn.forceGrant" : "hades2.spawn.forceEquip"), hidden: !force)
            if let generation, canExact {
                let value = evidence(row,generation:generation,revision:state["catalogRevision"],source:parent)
                exactEvidence[id] = value
                if force { forceEvidence[id] = value }
            }
        }
        if let first = sources.first, let target = variants[first.id]?.choices?.first {
            variants[first.id]!.selected = .string(target.id)
        }
        var lists = RarityLists()
        let exactSettings = settings(exact, order: order, lists: &lists)
        let chaosSettings = settings(blessings, order: order, lists: &lists)
        var chaosEvidence:BackendFields = [:], curseEvidence:BackendFields = [:]
        if let generation, capabilities["acquireChaosPair"] == .bool(true) {
            for row in curses where (text(row["trait"]) ?? text(row["id"])) != nil {
                if let id = text(row["id"]) { curseEvidence[id] = evidence(row,generation:generation,revision:state["catalogRevision"]) }
            }
            if !curseEvidence.isEmpty {
                for row in blessings where (text(row["trait"]) ?? text(row["id"])) != nil {
                    if let id = text(row["id"]) { chaosEvidence[id] = evidence(row,generation:generation,revision:state["catalogRevision"]) }
                }
            }
        }
        func control(_ evidence:BackendFields, more:BackendFields = [:], subjectActions:[String:SubjectAction]? = nil) -> Control {
            .init(issue:evidence.isEmpty ? unavailable:nil,
                  binding:evidence.isEmpty ? nil:["selectionEvidence":.object(evidence)].merging(more){_,n in n},
                  allowedSubjects:evidence.keys.sorted(), subjectActions:subjectActions)
        }
        func options(_ rows:[BackendFields]) -> [Choice] {
            rows.compactMap { row in
                guard let id = text(row["id"]) else { return nil }
                return .init(id:id,names:names(row),help:Hades2PackScenes.description(row),browsable:Hades2PackScenes.isBrowsable(row) ? true : nil,searchTerms:searchTerms(row))
            }
        }
        let blessingChoices=options(blessings), curseChoices=options(curses)
        return ([
            "exactSource": .init(choices:sources, selected:sources.first.map{.string($0.id)}),
            "exactReward": .init(variants:variants),
            "exactRarity": .init(variants:exactSettings.rarity, choiceOrder:order),
            "exactLevel": .init(variants:exactSettings.level),
            "acquireExactBoon":control(exactEvidence),
            "forceExactBoon":control(forceEvidence,subjectActions:forceActions),
            "chaosBlessing":.init(choices:blessingChoices,selected:blessingChoices.first.map{.string($0.id)}),
            "chaosCurse":.init(choices:curseChoices,selected:curseChoices.first.map{.string($0.id)}),
            "chaosRarity":.init(variants:chaosSettings.rarity, choiceOrder:order),
            "chaosLevel":.init(variants:chaosSettings.level),
            "acquireChaosPair":control(chaosEvidence,more:["curseEvidence":.object(curseEvidence)])
        ], lists.lists)
    }

    static func parameters(command: String, params: [String:Any], state: BackendFields) throws -> [String:Any] {
        let chaos = command == "acquire_chaos_pair", force = params["packGroup"] as? String == "forceExact"
        let rowID = chaos ? "acquireChaosPair":force ? "forceExactBoon":"acquireExactBoon"
        let stale = WorkerFailure("stale_action","host.workbench.unavailable")
        guard Hades2PackScenes.isReady(state),
              let chosen = params[chaos ? "blessing" : "reward"] as? String,
              let raw = params["selectionEvidence"] as? [String:Any], let original = raw[chosen] else { throw stale }

        // Use the same admission and evidence rules as the displayed menu.
        // Only the selected option (and the curse of a pair) can authorize
        // this request. Never let a duplicate ID choose an arbitrary row.
        var required = Set([chosen])
        if chaos {
            guard let curse = params["curse"] as? String, required.insert(curse).inserted else { throw stale }
        }
        var selected: [BackendValue] = []
        for row in Hades2PackWorkbench.rows(state["rewards"] ?? state["boons"]) where row["group"] == .string("exact") {
            guard let id = text(row["id"]), let index = required.firstIndex(of: id) else { continue }
            guard required[index].utf8.elementsEqual(id.utf8) else { throw stale }
            selected.append(.object(row))
        }
        guard selected.count == required.count else { throw stale }
        var currentState = state
        currentState["rewards"] = .array(selected)
        let controls = project(currentState, ready: true).controls
        guard let current = fields(controls[rowID]?.binding?["selectionEvidence"])[chosen],
              try BackendValue(original).sameWireIdentity(as: current) else { throw stale }
        let actual=fields(current), permitted=strings(actual["rarities"])
        var native:[String:Any] = [:]
        if chaos {
            guard let curse=params["curse"] as? String,
                  let rawCurse=params["curseEvidence"] as? [String:Any],let previous=rawCurse[curse],
                  let currentCurse=fields(controls[rowID]?.binding?["curseEvidence"])[curse],
                  try BackendValue(previous).sameWireIdentity(as: currentCurse),
                  let bless=text(actual["trait"]), let curseTrait=text(fields(currentCurse)["trait"]) else { throw stale }
            native["blessing"]=bless; native["curse"]=curseTrait
        } else {
            guard params["source"] as? String == text(actual["source"]) else { throw stale }
            native["reward"]=chosen
            if force { native["force"]=true }
        }
        if permitted.isEmpty {
            guard params["rarity"] == nil else { throw stale }
        } else {
            guard let rarity=params["rarity"] as? String,permitted.contains(rarity) else { throw stale }
            native["rarity"]=rarity
        }
        if actual["supportsLevel"] == .bool(true) {
            guard let level=BackendFiles.integer(params["level"]),(1...999_999).contains(level) else { throw stale }
            native["level"]=level
        } else if params["level"] != nil { throw stale }
        return native
    }
}
