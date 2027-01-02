import Foundation

/// Preserve all game-owned fields, including explicit nulls and the order of the Generate menu.
struct HadesCatalog {
    typealias Row = [String: Any]
    private let entries: [Row]
    private let traitsByID: [String: Row]
    let resources: [Row]
    let gainResourceChoices: [Row]
    private let rewardEntries: [String: Row]
    private let rewardOrder: [String]
    let rewardIDs: Set<Data>
    let resourceNames: [Data: [String: String]]
    private let common: Row
    private let descriptions: [String: Row]
    private static let kinds = ["all", "boon", "hammer", "chaos", "curse", "temporary", "special", "keepsake", "companion", "aspect"]

    init(directory: URL) throws {
        func load<T>(_ name: String) throws -> T {
            let data = try Data(contentsOf: directory.appendingPathComponent(name))
            guard let value = try JSONSerialization.jsonObject(with: data) as? T else {
                throw CocoaError(.fileReadCorruptFile)
            }
            return value
        }
        let catalog: Row = try load("catalog.json")
        let world: Row = try load("world_catalog.json")
        guard let entries = catalog["entries"] as? [Row],
              let rewards = world["rewards"] as? [String: Row],
              let order = world["rewardOrder"] as? [String],
              order.count == rewards.count, Set(order) == Set(rewards.keys),
              let traitNames = catalog["traitNames"], let traitDescriptions = catalog["traitDescriptions"] as? [String: Row],
              let terms = world["terms"] as? [String: [String: String]], let descriptions = world["descriptions"] as? [String: [String: String]] else {
            throw CocoaError(.fileReadCorruptFile)
        }
        rewardEntries = rewards
        rewardOrder = order
        self.entries = entries
        rewardIDs = Set(rewards.keys.map { Data($0.utf8) })
        var indexed = [String: Row]()
        var lookup = traitDescriptions
        for entry in entries {
            guard let id = entry["id"] as? String else { throw CocoaError(.fileReadCorruptFile) }
            indexed[id] = entry
            if let pair = entry["descriptions"] as? Row {
                lookup[id] = pair
            }
        }
        traitsByID = indexed
        self.descriptions = lookup
        let resourceCatalog: Row = try load("resource_catalog.json")
        guard let items = resourceCatalog["items"] as? [Row] else { throw CocoaError(.fileReadCorruptFile) }
        resources = items.map { item in
            let id = item["id"] as! String
            return ["id": id, "textId": String(id.dropLast()), "names": item["names"]!, "descriptions": item["descriptions"]!]
        }
        var names = [Data: [String: String]]()
        for item in resources {
            guard let key = item["id"] as? String, let labels = item["names"] as? [String: String] else {
                throw CocoaError(.fileReadCorruptFile)
            }
            names[Data(key.utf8)] = labels
        }
        var money: Row = ["id": "Money", "title": ["key": "hades.money"]]
        if let help = descriptions["Money"] { money["help"] = help }
        gainResourceChoices = [money] + resources.map { resource in
            var choice: Row = ["id": resource["id"]!, "names": resource["names"]!]
            choice["help"] = resource["descriptions"]
            return choice
        }
        resourceNames = names
        common = ["traitNames": traitNames, "traitDescriptions": traitDescriptions,
                  "worldRewards": order.map { rewards[$0]! }, "worldTerms": terms, "worldDescriptions": descriptions]
    }

    /// Build the workbench choices only for consumers that need them. Native
    /// scene and Save probes may intentionally supply a reduced catalog.
    func packChoices() throws -> (rewards: [String: [Row]], chamberObjects: [Row]) {
        let terms = common["worldTerms"] as! [String: [String: String]]
        let descriptions = common["worldDescriptions"] as! [String: [String: String]]
        let packRewards = try rewardOrder.reduce(into: [String: [Row]]()) { groups, id in
            let reward = rewardEntries[id]!
            guard let group = reward["group"] as? String, let names = reward["names"] as? [String: String] else {
                throw CocoaError(.fileReadCorruptFile)
            }
            var item: Row = ["id": id, "names": names]
            if let help = descriptions[id] { item["help"] = help }
            groups[group, default: []].append(item)
        }
        let chamberObjects = try ["trove", "well", "purge"].map { id in
            guard let names = terms[id] else { throw CocoaError(.fileReadCorruptFile) }
            var choice: Row = ["id": id, "names": names]
            if let help = descriptions[id] { choice["help"] = help }
            return choice
        }
        return (packRewards, chamberObjects)
    }

    /// Only the workbench needs the localized trait projection; Save and native catalog probes do not.
    func packTraits(in packDirectory: URL) throws -> HadesPackTraitCatalog {
        try HadesPackTraitCatalog(entries: entries, names: common["traitNames"] as! [String: [String: String]],
                                  descriptions: descriptions, packDirectory: packDirectory)
    }

    func traitEntry(_ id: String) -> Row? {
        traitsByID[id]
    }

    func traitDescription(_ id: String) -> Row {
        descriptions[id] ?? [:]
    }

    static func folded(_ value: String) -> String {
        value.folding(options: .caseInsensitive, locale: Locale(identifier: "en_US_POSIX"))
    }

    func reply(_ params: Row) throws -> Row {
        guard let language = (params["language"] ?? "zh-CN") as? String, ["zh-CN", "en"].contains(language),
              let kind = (params["kind"] ?? "all") as? String, Self.kinds.contains(kind),
              let query = (params["query"] ?? "") as? String else {
            throw WorkerFailure("invalid_value", "hades.error.invalidValue")
        }
        func localized(_ row: Row) throws -> Row {
            var result = row
            for (source, target) in [("names", "name"), ("descriptions", "description"), ("sourceNames", "sourceName")] {
                if source == "sourceNames" && row[source] == nil { continue }
                guard let text = (row[source] as? [String: String])?[language] else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                result[target] = text
            }
            return result
        }
        let terms = Self.folded(query).split(whereSeparator: \.isWhitespace)
        let matches = try entries.filter { entry in
            guard kind == "all" || entry["kind"] as? String == kind else { return false }
            if terms.isEmpty { return true }
            guard let id = entry["id"] as? String else { throw CocoaError(.fileReadCorruptFile) }
            var fields = [id]
            for key in ["names", "descriptions", "sourceNames"] {
                guard let pair = entry[key] as? [String: String] else { throw CocoaError(.fileReadCorruptFile) }
                fields += pair.values
            }
            let text = Self.folded(fields.joined(separator: " "))
            return terms.allSatisfy { text.contains($0) }
        }
        var result = common
        result["catalog"] = try matches.map(localized)
        result["resourceCatalog"] = try resources.map(localized)
        return result
    }
}

/// The declared page projects the shipped catalog once and groups runtime
/// effect controls by physical instance, never by a display name.
struct HadesPackTraitCatalog {
    typealias Row = HadesCatalog.Row
    typealias Names = [String: String]
    let lists: [String: [Row]]
    private let names: [String: Names]
    private let descriptions: [String: Row]
    private let entries: [String: Row]
    let acquisitionInputs: [String: Row]
    private let acquisitionSubjects: [String: [String]]
    private let acquisitionActions: [String: [String: Row]]
    private let strings: [String: Names]

    struct Replacement {
        let previous: String
        let successor: String
    }

    // The caller supplies its verified process ID; the catalogue itself
    // projects only game evidence and has no Backend storage dependency.
    func add(to report: inout Row, receipt: Row, observedPID: Int32? = nil, replacement: Replacement? = nil) {
        report["lists"] = lists.merging([Self.aspectList: aspects(receipt)]) { _, held in held }
        var fields = report["controls"] as! [String: Row]
        fields.merge(controls(receipt, observedPID: observedPID, replacement: replacement)) { _, new in new }
        report["controls"] = fields
    }

    private static func text(_ key: String, _ args: [String]? = nil) -> Row {
        var result: Row = ["key": key]
        result["arguments"] = args
        return result
    }

    /// The one list that depends on the run: an Aspect is marked while the
    /// Hero holds something that the game never offers together with it.
    static let aspectList = "exact:aspect"
    private func aspects(_ receipt: Row) -> [Row] {
        let held = Set((receipt["traits"] as? [Row] ?? []).compactMap { $0["name"] as? String })
        return lists[Self.aspectList]!.map { row in
            let unsuited = entries[row["id"] as! String]!["unsuitedTraits"] as! [String]
            guard !held.isDisjoint(with: unsuited) else { return row }
            return row.merging(["warnings": [Self.text("hades.warning.aspectUnsuited")]]) { _, new in new }
        }
    }

    private static func group(_ entry: Row) -> String {
        let kind = entry["kind"] as! String
        // Several Aspects share one name, so their weapons head the sections.
        if kind == "aspect" { return kind }
        let id = entry["id"] as! String
        if kind == "boon", entry["isDuo"] as? Bool == true { return "boon:duo" }
        let sources = entry["sources"] as? [String] ?? []
        if kind == "curse", sources == ["TrialUpgrade"] { return "chaos:TrialUpgrade" }
        return "\(kind):\(sources.isEmpty ? id : sources.sorted().joined(separator: "|"))"
    }

    private static func groupNames(_ entry: Row) -> Names {
        entry["sourceGroupNames"] as? Names ?? entry["sourceNames"] as? Names ?? entry["names"] as! Names
    }

    private static func tooltip(_ descriptions: Row?, strings: [String: Names]) -> Names {
        var labels: Names = [:]
        for (language, value) in descriptions ?? [:] {
            guard let value = value as? String, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            labels[language] = value.replacingOccurrences(of: "……", with: "").contains("…")
                ? value + "\n\n" + strings[language]!["hades.description.variableValues"]!
                : value
        }
        return labels
    }

    private static func variant(_ id: String) -> String? {
        switch id {
        case "BouldyBlessing_Armor": "hades.bouldyVariant.armor"
        case "BouldyBlessing_Attack": "hades.bouldyVariant.attack"
        case "BouldyBlessing_Money": "hades.bouldyVariant.money"
        case "BouldyBlessing_None": "hades.bouldyVariant.ambiguity"
        case "BouldyBlessing_Ranged": "hades.bouldyVariant.cast"
        case "BouldyBlessing_Special": "hades.bouldyVariant.special"
        case "BouldyBlessing_Speed": "hades.bouldyVariant.speed"
        default: nil
        }
    }

    init(entries: [Row], names: [String: Names], descriptions: [String: Row], packDirectory: URL) throws {
        self.names = names
        self.descriptions = descriptions
        self.entries = Dictionary(uniqueKeysWithValues: entries.map { ($0["id"] as! String, $0) })
        struct Locale: Decodable { let entries: Names }
        let strings: [String: Names] = try Dictionary(uniqueKeysWithValues: ["en", "zh-CN"].map { language in
            let bytes = try Data(contentsOf: packDirectory.appendingPathComponent("hades.\(language).json"))
            return (language, try JSONDecoder().decode(Locale.self, from: bytes).entries)
        })
        self.strings = strings
        let kindOrder = ["boon", "hammer", "temporary", "special", "keepsake", "companion", "aspect"]
        let exact = entries.filter { kindOrder.contains($0["kind"] as! String) }
        let bySource = Dictionary(grouping: exact, by: Self.group)
        let sources = bySource.keys.sorted { left, right in
            let lhs = kindOrder.firstIndex(of: bySource[left]!.first!["kind"] as! String)!
            let rhs = kindOrder.firstIndex(of: bySource[right]!.first!["kind"] as! String)!
            return lhs == rhs ? left.localizedStandardCompare(right) == .orderedAscending : lhs < rhs
        }
        let blessings = entries.filter { $0["kind"] as? String == "chaos" }
        let curses = entries.filter { $0["kind"] as? String == "curse" }
        var lists: [String: [Row]] = [:]
        func choice(_ entry: Row, curse: Bool = false) -> Row {
            let id = entry["id"] as! String
            let labels = entry["names"] as! Names
            var row: Row = ["id": id, "names": labels, "help": Self.tooltip(entry["descriptions"] as? Row, strings: strings)]
            if !curse, entry["acquirable"] as? Bool == false { row["enabled"] = false }
            if let variant = Self.variant(id),
               entries.contains(where: { other in
                   other["id"] as? String != id && Self.variant(other["id"] as! String) != nil
                       && (other["names"] as? Names)?.values.contains(where: labels.values.contains) == true
               }) {
                row["detail"] = [Self.text(variant)]
            }
            return row
        }
        func rarityList(_ rarities: [String]) -> String {
            let key = "traitRarity:" + rarities.joined(separator: "|")
            if lists[key] == nil { lists[key] = rarities.map { ["id": $0, "title": Self.text("hades.rarity." + $0)] } }
            return key
        }
        func rarityVariants(_ rows: [Row]) -> [String: Row] {
            let order = ["Common", "Rare", "Epic", "Heroic", "Duo", "Legendary"]
            return Dictionary(uniqueKeysWithValues: rows.map { row in
                let supported = row["rarities"] as! [String]
                let initial = order.prefix(4).last(where: supported.contains) ?? order.first(where: supported.contains)
                var result: Row = ["list": rarityList(supported)]
                result["selected"] = initial
                if supported.count == 1, let only = supported.first {
                    result["value"] = only
                    result["inputEnabled"] = false
                }
                return (row["id"] as! String, result)
            })
        }
        lists["exactSources"] = sources.map { source in
            source == "aspect" ? ["id": source, "title": Self.text("hades.aspect")]
                : ["id": source, "names": Self.groupNames(bySource[source]!.first!)]
        }
        var exactVariants = [String: Row]()
        for source in sources {
            let options = bySource[source]!
            let key = "exact:" + source
            lists[key] = options.map { entry in
                var row = choice(entry)
                row["sectionNames"] = Self.groupNames(entry)
                return row
            }
            var variant: Row = ["list": key]
            if source == sources.first { variant["selected"] = options.first?["id"] }
            exactVariants[source] = variant
        }
        lists["chaosBlessings"] = blessings.map { choice($0) }
        lists["chaosCurses"] = curses.map { choice($0, curse: true) }
        let levelVariants = Dictionary(uniqueKeysWithValues: exact.map { row in
            let editable = row["supportsLevel"] as? Bool == true
            let value: Row = editable ? ["selected": 1] : ["value": 1, "inputEnabled": false]
            return (row["id"] as! String, value)
        })
        var controls: [String: Row] = [
            "exactSource": ["list": "exactSources"],
            "exactTrait": ["variants": exactVariants],
            "exactRarity": ["variants": rarityVariants(exact), "choiceOrder": ["Common", "Rare", "Epic", "Heroic", "Duo", "Legendary"]],
            "exactLevel": ["variants": levelVariants],
            "chaosBlessing": ["list": "chaosBlessings"],
            "chaosCurse": ["list": "chaosCurses"],
            "chaosRarity": ["variants": rarityVariants(blessings), "choiceOrder": ["Common", "Rare", "Epic", "Heroic", "Duo", "Legendary"]],
            "chaosEncounters": ["selected": 3],
        ]
        let aspects = bySource["aspect"]!.map { $0["id"] as! String }
        acquisitionSubjects = [
            "acquireExact": exact.filter { $0["acquirable"] as? Bool != false && $0["kind"] as? String != "aspect" }
                .map { $0["id"] as! String },
            "applyAspect": aspects,
            "acquireChaos": blessings.filter { $0["acquirable"] as? Bool != false }.map { $0["id"] as! String },
        ]
        // An Aspect is applied to the equipped weapon, never acquired.
        acquisitionActions = [
            "acquireExact": Dictionary(uniqueKeysWithValues: aspects.map { ($0, ["hidden": true]) }),
            "applyAspect": Dictionary(uniqueKeysWithValues: exact.map { entry in
                (entry["id"] as! String, entry["kind"] as? String == "aspect"
                    ? ["button": Self.text("hades.forceEquip")] : ["hidden": true])
            }),
        ]
        controls["exactSource"]!["selected"] = sources.first
        controls["chaosBlessing"]!["selected"] = blessings.first?["id"]
        controls["chaosCurse"]!["selected"] = curses.first?["id"]
        acquisitionInputs = controls
        self.lists = lists
    }

    func controls(_ receipt: Row, observedPID: Int32?, replacement: Replacement?) -> [String: Row] {
        var result = acquisitionInputs
        let connected = receipt["connected"] as? Bool == true
        let target = receipt["target"] as? [String: String]
        let ready = connected && receipt["heroReady"] as? Bool == true && target?["heroId"]?.isEmpty == false
        let reason = Self.text(connected ? "hades.error.heroNotReady" : "hades.error.notConnected")
        let authority: Row = ready ? ["binding": ["target": target!]] : ["issue": reason]
        for (operation, subjects) in acquisitionSubjects {
            result[operation] = authority
            result[operation]!["allowedSubjects"] = ready ? subjects : []
            result[operation]!["subjectActions"] = acquisitionActions[operation]
        }
        // The House and the Courtyard equip Aspects themselves; only a run needs this.
        if ready, receipt["scene"] as? String != "run" {
            result["applyAspect"]!["issue"] = Self.text("hades.error.forceEquipmentUnavailable")
            result["applyAspect"]!["allowedSubjects"] = [String]()
        }

        let reported = ready ? receipt["traits"] as? [Row] ?? [] : []
        // The resident's instance IDs, not display names, must identify each
        // editable effect. A partial/malformed list authorizes none of them.
        var instances = Set<Data>()
        let knownTraits = reported.allSatisfy { row in
            guard let id = row["instanceId"] as? String, !id.isEmpty, let name = row["name"] as? String, !name.isEmpty,
                  row["rarity"] is String, row["level"] is Int else { return false }
            return instances.insert(Data(id.utf8)).inserted
        }
        let traits = knownTraits ? reported : []
        var options: [Row] = []
        var levels = [String: Row](), rarities = [String: Row](), uses = [String: Row]()
        var permitted = [String: [String]](), subjectActions = [String: [String: Row]]()
        let operations = ["setTraitLevel", "setTraitRarity", "removeTrait", "setTraitUses", "refreshTrait", "expireTrait"]
        for action in operations { permitted[action] = []; subjectActions[action] = [:] }
        for trait in traits {
            let id = trait["instanceId"] as! String
            let name = trait["name"] as! String
            let entry = entries[name]
            let level = trait["level"] as! Int
            let rarity = trait["rarity"] as! String
            let definition = entry?["names"] as? Names ?? names[name]
            var choice: Row = ["id": id, "detail": [Self.text("hades.trait.levelDetail", [String(level)]), Self.text("hades.rarity." + rarity)]]
            if let definition { choice["names"] = definition }
            else { choice["title"] = Self.text("hades.unknownTrait") }
            if let entry { choice["sectionNames"] = Self.groupNames(entry) }
            choice["help"] = Self.tooltip(descriptions[name], strings: strings)
            options.append(choice)

            let canEdit = trait["canEdit"] as? Bool == true
            let supportsLevel = entry?["supportsLevel"] as? Bool != false
            let available = entry?["rarities"] as? [String] ?? [rarity]
            let nextRarity = available.firstIndex(of: rarity).flatMap { index in
                available.indices.contains(index + 1) ? available[index + 1] : nil
            } ?? rarity
            let limitation = (trait["limitation"] as? String).flatMap { $0.isEmpty ? nil : Self.text("hades.limitation." + $0) }
            var levelVariant: Row = ["value": level, "selected": canEdit && supportsLevel ? min(100, level + 1) : level,
                                     "inputEnabled": canEdit && supportsLevel]
            var rarityVariant: Row = ["value": rarity, "selected": canEdit ? nextRarity : rarity, "inputEnabled": canEdit,
                                      "choices": available.map { ["id": $0, "title": Self.text("hades.rarity." + $0)] }]
            if !canEdit {
                levelVariant["issue"] = limitation
                rarityVariant["issue"] = limitation
            } else if !supportsLevel { levelVariant["issue"] = Self.text("hades.error.unsupportedTrait") }
            subjectActions["setTraitLevel"]![id] = levelVariant["issue"].map { ["issue": $0] }
            subjectActions["setTraitRarity"]![id] = rarityVariant["issue"].map { ["issue": $0] }
            levels[id] = levelVariant
            rarities[id] = rarityVariant
            if canEdit && supportsLevel { permitted["setTraitLevel"]!.append(id) }
            if canEdit { permitted["setTraitRarity"]!.append(id) }
            let canRemove = trait["canRemove"] as? Bool == true
            let canExpire = trait["canExpire"] as? Bool == true
            let canRefresh = trait["canRefresh"] as? Bool == true
            if canRemove { permitted["removeTrait"]!.append(id) }
            if canExpire && canRemove { permitted["expireTrait"]!.append(id) }
            if canRefresh { permitted["refreshTrait"]!.append(id) }
            var remove: Row = ["destructive": true]
            if !canRemove { remove["issue"] = limitation }
            if canExpire && trait["blessing"] is String { remove["button"] = Self.text("hades.cancelCurse") }
            else if entry?["kind"] as? String == "temporary" { remove["button"] = Self.text("hades.cancelTemporaryEffect") }
            else if level > 1, let definition {
                remove["buttonNames"] = definition.reduce(into: Names()) { names, pair in
                    names[pair.key] = strings[pair.key]!["hades.removeAllMatching"]!.replacingOccurrences(of: "{0}", with: pair.value)
                }
            }
            subjectActions["removeTrait"]![id] = remove
            subjectActions["expireTrait"]![id] = ["hidden": !canExpire,
                "button": Self.text(trait["blessing"] is String ? "hades.activateBlessing" : "host.control.expireNow")]
            subjectActions["refreshTrait"]![id] = ["hidden": !canRefresh]
            if let amount = trait["remainingUses"] as? Int {
                let canSet = trait["canSetUses"] as? Bool == true
                uses[id] = ["value": amount, "inputEnabled": canSet]
                if canSet { permitted["setTraitUses"]!.append(id) }
                subjectActions["setTraitUses"]![id] = ["hidden": false]
            } else {
                uses[id] = ["omitted": true]
                subjectActions["setTraitUses"]![id] = ["hidden": true]
            }
        }
        var selection: Row = ["choices": options]
        selection["selected"] = options.first?["id"]
        if ready, let pid = observedPID, pid > 0, !options.isEmpty {
            selection["selectionOwner"] = ["pid": pid, "heroId": target!["heroId"]!] as Row
            if let replacement,
               !options.contains(where: { ($0["id"] as? String)?.utf8.elementsEqual(replacement.previous.utf8) == true }),
               options.contains(where: { ($0["id"] as? String)?.utf8.elementsEqual(replacement.successor.utf8) == true }) {
                selection["selectionReplacement"] = ["previous": replacement.previous, "successor": replacement.successor]
            }
        }
        result["currentTrait"] = selection
        result["currentLevel"] = ["variants": levels]
        result["currentRarity"] = ["variants": rarities]
        result["currentUses"] = ["variants": uses]
        for action in operations {
            var state = authority
            state["allowedSubjects"] = permitted[action]!
            state["subjectActions"] = subjectActions[action]!
            result[action] = state
        }
        return result
    }
}
