import Foundation

private typealias Rules = Hades2CatalogRules
private typealias Row = [String: Any]

/// Catalog and status use the same text projection. The resident layer supplies only fresh rows.
final class Hades2CatalogLocalization {
    private let text: Hades2InstalledText
    private let terminology: URL
    private let displayName: String
    private var reference: Hades2CatalogTerms?

    init(text: Hades2InstalledText, terminology: URL, displayName: String) {
        self.text = text
        self.terminology = terminology
        self.displayName = displayName
    }

    func localize(_ payload: [String: Any]) throws -> [String: Any] {
        let rewards = payload["rewards"] is [Any] ? "rewards" : "boons"
        let catalogs = [rewards, "resources", "currentRunTraits"]
        let facilities = ["facilityChoices", "facilityOptions"]
        func rows(_ domain: String) -> [Any] { payload[domain] as? [Any] ?? [] }
        // Keep the same lookup boundary for every row: an owner's raw routing key
        // can collide with an unrelated trait (e.g. Echo). Only request its native ID.
        var requested = Set<String>()
        var owners = Set<String>()
        for domain in catalogs {
            for case let row as Row in rows(domain) {
                let keys: [String]
                switch domain {
                case "resources": keys = ["id", "displayId", "sectionId"]
                case "currentRunTraits": keys = ["name", "displayId", "linkedTrait"]
                default: keys = [row.rewardKey, "displayId"]
                }
                for key in keys {
                    if let value = row.firstName(key) { requested.insert(value) }
                }
                if domain != "resources", let value = row.firstName("sourceId") { owners.insert(value) }
            }
        }
        let hasFacilities = facilities.contains { key in
            rows(key).contains { value in
                guard let id = (value as? Row)?["id"] as? String else { return false }
                return Rules.facilities[id] != nil
            }
        }
        guard !requested.isEmpty || !owners.isEmpty || hasFacilities else { return payload }

        let zh = text.index(language: "zh-CN")
        let en = text.index(language: "en")
        var result = payload
        func project(_ domain: String, _ transform: (inout Row) -> Void) {
            guard let source = payload[domain] as? [Any] else { return }
            result[domain] = source.map { item -> Any in
                guard var row = item as? Row else { return item }
                transform(&row)
                return row
            }
        }
        for domain in facilities {
            project(domain) { row in
                if let id = row["id"] as? String, let help = Rules.facilities[id] {
                    row.setDescription(for: help, zh: zh, en: en)
                }
            }
        }
        // Facility-only receipts need help text, not any catalog titles or aliases.
        guard catalogs.contains(where: { !rows($0).isEmpty }) else { return result }
        let terms = try reference ?? Hades2CatalogTerms(url: terminology)
        reference = terms
        requested.formUnion(terms.fixedIDs)
        requested.formUnion(owners.filter { terms.sourceIDs[$0] == nil })
        let labels = Hades2CatalogLabels(zh: zh, en: en, terms: terms, requested: requested)
        var missing = Set<String>()
        project(rewards) { labels.reward(&$0, missing: &missing) }
        project("resources") { labels.resource(&$0) }
        project("currentRunTraits") { labels.mounted(&$0) }
        if !missing.isEmpty {
            let key = "hades2.error.missingOfficialNames"
            var warnings = payload["warnings"] as? [Any] ?? []
            if !warnings.contains(where: { $0 as? String == key }) { warnings.append(key) }
            var arguments = payload["warningArguments"] as? Row ?? [:]
            arguments[key] = [displayName, String(missing.count)]
            result["warnings"] = warnings
            result["warningArguments"] = arguments
        }
        return result
    }
}

/// Only native terms from the module's supported-build evidence may fill missing group titles.
private struct Hades2CatalogTerms {
    struct Term: Decodable {
        let id: String
        let value: String
        let englishValue: String
    }
    struct ProductTerm: Decodable {
        let value: String
        let englishValue: String
    }
    private struct Reference: Decodable {
        let officialTerms: [String: Term]
        let nativeChoiceTitles: [String: Term]
        let officialSourceNames: [String: Term]
        let productTerms: [String: ProductTerm]
    }
    let groups: [String: Term]
    let choiceIDs: [String: String]
    let sourceIDs: [String: String]
    let fixedIDs: Set<String>
    let englishGroups: [String: String]
    let resourceSections: [String: ProductTerm]
    let defaultResourceSection: ProductTerm
    let olympianGroup: ProductTerm
    let characterRewards: ProductTerm

    init(url: URL) throws {
        let registry = try JSONDecoder().decode(Reference.self, from: Data(contentsOf: url))
        var byID: [String: Term] = [:]
        for table in [registry.officialTerms, registry.nativeChoiceTitles, registry.officialSourceNames] {
            for term in table.values {
                guard byID.updateValue(term, forKey: term.id) == nil else { throw CocoaError(.fileReadCorruptFile) }
            }
        }
        groups = byID
        func product(_ key: String) throws -> ProductTerm {
            guard let term = registry.productTerms[key] else { throw CocoaError(.fileReadCorruptFile) }
            return term
        }
        var groupLabels: [String: String] = [:]
        for key in Rules.productGroupKeys {
            let term = try product(key)
            groupLabels[term.value] = term.englishValue
        }
        englishGroups = groupLabels
        resourceSections = try Rules.resourceSectionKeys.mapValues(product)
        defaultResourceSection = try product("resources")
        olympianGroup = try product("olympianGroup")
        characterRewards = try product("characterRewards")
        // Selene's talent menu is an acquisition mode, not a separate NPC.
        choiceIDs = registry.nativeChoiceTitles.filter { $0.key != "SeleneTalents" }.mapValues(\.id)
        sourceIDs = registry.officialSourceNames.mapValues(\.id)
        var ids: Set<String> = ["Boon", Rules.hammer, Rules.talent, Rules.echoPrevious]
        ids.formUnion(sourceIDs.values)
        ids.formUnion(choiceIDs.values)
        ids.formUnion(Rules.systems.values)
        ids.formUnion(Rules.categoryTitles.values)
        ids.formUnion(Rules.linked.values)
        ids.formUnion(Rules.variants.values.map(\.base))
        fixedIDs = ids
    }
}

private extension Dictionary where Key == String, Value == Any {
    var rewardKey: String { self["kind"] as? String == "trait" ? "trait" : "id" }

    func firstName(_ keys: String...) -> String? {
        for key in keys {
            if let value = self[key] as? String, !value.isEmpty { return value }
        }
        return nil
    }

    // Do not combine languages from different leaves, or use NPC lore for a missing description.
    mutating func setDescription(for id: String, zh: Hades2TextIndex, en: Hades2TextIndex) {
        self["officialDescription"] = nil
        let arcana = self["family"] as? String == "arcana" ? firstName("sourceId") : nil
        let linked = Rules.linked[id]
        let candidates = Rules.preferLinked.contains(id) ? [arcana, linked] : [arcana, firstName("displayId"), id, linked]
        for case let candidate? in candidates where !candidate.isEmpty {
            var translations: [String: Row] = [:]
            for (language, index) in [("en", en), ("zh-CN", zh)] {
                if let value = index.description(for: candidate) {
                    translations[language] = ["text": value.text, "textId": value.textId,
                                              "unavailableValues": value.unavailableValues]
                }
            }
            if !translations.isEmpty {
                self["officialDescription"] = translations
                break
            }
        }
    }
}

private struct Hades2CatalogLabels {
    let zh: Hades2TextIndex
    let en: Hades2TextIndex
    let terms: Hades2CatalogTerms
    let requested: Set<String>

    private typealias Pair = (zh: String?, en: String?)
    private typealias Fallback = (zh: String, zhSource: String, en: String, enSource: String)

    private func names(_ id: String?) -> Pair {
        guard let id, requested.contains(id) else { return (nil, nil) }
        func title(_ index: Hades2TextIndex) -> String? {
            guard let raw = index.displayNames[id] else { return nil }
            let title = Hades2TextRendering.clean(raw)
            return title.isEmpty ? nil : title
        }
        return (title(zh), title(en))
    }

    private func fallback(_ id: String, trait: Bool, english: String? = nil, runtime: String? = nil) -> Fallback {
        if let linked = Rules.linked[id] {
            let title = names(linked)
            if let label = title.zh {
                return (label, "official_linked_zh", title.en ?? id, title.en == nil ? "identifier" : "official_linked_en")
            }
        }
        if let variant = Rules.variants[id] {
            let base = names(variant.base)
            if let label = base.zh {
                return (variant.zh + label, "provisional_zh", base.en.map { variant.en + $0 } ?? id,
                        base.en == nil ? "identifier" : "provisional_en")
            }
        }
        if let value = Rules.provisional[id] { return (value.zh, "provisional_zh", value.en, "provisional_en") }
        if let english { return (english, "official_en", english, "official_en") }
        if let runtime, !runtime.isEmpty && runtime != id { return (runtime, "runtime_fallback", id, "identifier") }
        if trait { return (BackendFiles.localizedText("hades2.worker.catalogLocalization.unnamed.effect", "zh-CN"), "trainer_generic_zh", BackendFiles.localizedText("hades2.worker.catalogLocalization.unnamed.effect", "en"), "trainer_generic_en") }
        return (id, "identifier", id, "identifier")
    }

    private func englishGroup(_ value: String?) -> String {
        guard let value else { return "" }
        return names(Rules.categoryTitles[value]).en ?? terms.englishGroups[value] ?? ""
    }

    private func sourceID(_ source: String?) -> String? {
        source.map { terms.sourceIDs[$0] ?? $0 }
    }

    /// The grouping key describes a native reward screen or owner, never a routing strategy.
    private func group(_ row: Row) -> [String: String]? {
        func native(_ textID: String?, item: Bool = false) -> [String: String]? {
            guard let textID else { return nil }
            let title = names(textID)
            let recorded = terms.groups[textID]
            guard let zh = title.zh ?? recorded?.value, let en = title.en ?? recorded?.englishValue else { return nil }
            return ["id": (item ? "item:" : "native:") + textID, "title": zh, "englishTitle": en, "nativeTitleId": textID]
        }

        let mode = row.firstName("acquisitionMode")
        let family = row.firstName("family")
        let source = row.firstName("sourceId")
        if (mode == "storeTrait" || source == "WellShop" || source == "RoomShop" || family == "temporary"),
           let well = native("WellShop_Title") { return well }
        let id: String?
        if mode == "echoLastRunExact" { id = Rules.echoPrevious }
        else if mode == "seleneTalent" || family == "hexTalent" { id = Rules.talent }
        else if mode == "seleneSpell" || family == "hex" { id = terms.choiceIDs["Selene"] }
        else if mode == "chaosBlessing" || mode == "chaosCurse" || family == "chaos" { id = terms.choiceIDs["Chaos"] }
        else if mode == "hammerNative" || family == "hammer" { id = Rules.hammer }
        else if source == "Echo" { id = terms.choiceIDs["Echo"] }
        else { id = family.flatMap { Rules.systems[$0] } ?? sourceID(source) }
        return native(id) ?? native(row.firstName("displayId", "trait", "name", "id"), item: true)
    }

    func resource(_ row: inout Row) {
        guard let id = row["id"] as? String else { return }
        if !id.isEmpty { row.setDescription(for: id, zh: zh, en: en) }
        let display = row.firstName("displayId") ?? id
        row["displayId"] = display
        let title = names(display)
        row["name"] = title.zh ?? title.en ?? BackendFiles.localizedText("hades2.worker.catalogLocalization.unknown.resource.0", "zh-CN", [String(describing: id)])
        row["englishName"] = title.en ?? title.zh ?? BackendFiles.localizedText("hades2.worker.catalogLocalization.unknown.resource.0", "en", [String(describing: id)])
        row["officialName"] = title.zh != nil || title.en != nil
        row["nameSource"] = title.zh != nil ? "official_zh" : (title.en != nil ? "official_en_fallback" : "trainer_generic_zh")
        row["englishNameSource"] = title.en != nil ? "official_en" : (title.zh != nil ? "official_zh_fallback" : "trainer_generic_en")

        let section = row["sectionId"] as? String ?? ""
        var kind = row.firstName("sectionKind") ?? "resources"
        if terms.resourceSections[kind] == nil { kind = "resources" }
        let labels = terms.resourceSections[kind] ?? terms.defaultResourceSection
        let heading = names(section)
        row["sectionId"] = section
        row["sectionKind"] = kind
        row["sectionTitle"] = heading.zh ?? labels.value
        row["englishSectionTitle"] = heading.en ?? labels.englishValue
        row["sectionTitleSource"] = heading.zh == nil ? "trainer_product_zh" : "official_zh"
        row["englishSectionTitleSource"] = heading.en == nil ? "trainer_product_en" : "official_en"
    }

    func reward(_ row: inout Row, missing: inout Set<String>) {
        guard let id = row[row.rewardKey] as? String else { return }
        row.setDescription(for: id, zh: zh, en: en)
        for key in ["name", "englishName", "sourceName", "sourceEnglishName", "sectionTitle",
                    "englishSectionTitle", "category", "englishCategory", "nativeChoiceTitle", "nativeChoiceEnglishTitle"] {
            if let value = row[key] as? String { row[key] = Hades2TextRendering.clean(value) }
        }
        let mode = row.firstName("acquisitionMode") ?? ""
        let family = row.firstName("family")
        let managed = Rules.managed.contains(mode)
        let source = row.firstName("sourceId")
        var title: Pair = Rules.preferLinked.contains(id) ? (nil, nil) : names(row.firstName("displayId") ?? id)
        if let variant = Rules.variants[id], let label = title.zh, label == names(variant.base).zh { title.zh = nil }
        if family == "arcana" {
            let card = names(source)
            title = (card.zh ?? title.zh, card.en ?? title.en)
        }
        let derived = managed && family != "arcana" ? Rules.derived[id] : nil
        if let english = title.en {
            row["englishName"] = english
            row["englishNameSource"] = "official_en"
        }
        if let derived {
            row["name"] = derived.zh
            row["englishName"] = derived.en
            row["nameSource"] = "trainer_product_zh"
            row["englishNameSource"] = "trainer_product_en"
            row["officialName"] = false
        } else if let label = title.zh {
            row["name"] = label
            row["nameSource"] = "official_zh"
            row["officialName"] = true
            if row.firstName("englishName") == nil {
                row["englishName"] = id
                row["englishNameSource"] = "identifier"
            }
        } else {
            let trait = row.rewardKey == "trait"
            let value = fallback(id, trait: trait, english: title.en, runtime: row.firstName("name"))
            row["name"] = value.zh
            row["nameSource"] = value.zhSource
            row["englishName"] = value.en
            row["englishNameSource"] = value.enSource
            row["officialName"] = false
            if trait { missing.insert(id) }
        }

        row["englishCategory"] = englishGroup(row.firstName("category"))
        row["englishSectionTitle"] = englishGroup(row.firstName("sectionTitle"))
        let kind = row.firstName("group")
        if kind == "olympian" {
            let boon = names("Boon")
            row["category"] = boon.zh ?? BackendFiles.localizedText("hades2.worker.catalogLocalization.boon.of.olympus", "zh-CN")
            row["englishCategory"] = boon.en ?? BackendFiles.localizedText("hades2.worker.catalogLocalization.boon.of.olympus", "en")
            row["sectionTitle"] = terms.olympianGroup.value
            row["englishSectionTitle"] = terms.olympianGroup.englishValue
            return
        }
        guard kind == "special" || kind == "exact" else { return }
        let owner = names(mode == "hammerNative" ? Rules.hammer : sourceID(source))
        if let label = owner.zh { row["sourceName"] = label }
        if let label = owner.en { row["sourceEnglishName"] = label }
        if let derived, family == "familiar" {
            if let label = owner.zh { row["name"] = label + " · " + derived.zh }
            if let label = owner.en { row["englishName"] = label + " · " + derived.en }
        }
        let choice = names(source.flatMap { terms.choiceIDs[$0] })
        if kind == "special" || row["nativeChoice"] as? Bool == true {
            if let label = choice.zh { row["nativeChoiceTitle"] = label }
            if let label = choice.en { row["nativeChoiceEnglishTitle"] = label }
        }
        if kind == "special" {
            row["category"] = terms.characterRewards.value
            row["englishCategory"] = terms.characterRewards.englishValue
            let heading = managed ? choice : owner
            if let label = heading.zh { row["sectionTitle"] = label }
            else if managed && row["sectionTitle"] == nil { row["sectionTitle"] = "" }
            if let label = heading.en { row["englishSectionTitle"] = label }
        } else {
            // Exact rows always use the final bilingual group, even if neither title exists.
            let labels = group(row)
            row["sourceGroup"] = labels ?? NSNull() as Any
            row["sectionTitle"] = labels?["title"] ?? ""
            row["englishSectionTitle"] = labels?["englishTitle"] ?? ""
        }
    }

    func mounted(_ row: inout Row) {
        guard let id = row.firstName("name") else { return }
        row.setDescription(for: id, zh: zh, en: en)
        let family = row.firstName("family")
        let source = row.firstName("sourceId")
        let owner = names(source.flatMap { family == "hammer" ? Rules.hammer : sourceID($0) })
        row["sourceName"] = owner.zh ?? ""
        row["sourceEnglishName"] = owner.en ?? ""
        var title = names(row.firstName("displayId") ?? id)
        let derived = family == "arcana" ? nil : Rules.derived[id]
        if let derived {
            title = (derived.zh, derived.en)
        } else if title.zh == nil && title.en == nil {
            let value = fallback(id, trait: true)
            if !["trainer_generic_zh", "identifier"].contains(value.zhSource) { title.zh = value.zh }
            if !["trainer_generic_en", "identifier"].contains(value.enSource) { title.en = value.en }
        }
        if family == "arcana" {
            title = (owner.zh ?? title.zh, owner.en ?? title.en)
        } else if family == "familiar", let derived {
            if let label = owner.zh { title.zh = label + " · " + derived.zh }
            if let label = owner.en { title.en = label + " · " + derived.en }
        }
        // name remains the mounted routing identity. Never overwrite it with display text.
        row["displayName"] = title.zh ?? ""
        row["englishName"] = title.en ?? ""
        row["sourceGroup"] = group(row) ?? NSNull() as Any
        var linkedZH = ""
        var linkedEN = ""
        if let linked = row.firstName("linkedTrait") {
            let linkedName = names(linked)
            if let label = linkedName.zh ?? linkedName.en {
                linkedZH = label
                linkedEN = linkedName.en ?? label
            } else {
                let value = fallback(linked, trait: true)
                linkedZH = value.zh
                linkedEN = value.en
            }
        }
        row["linkedDisplayName"] = linkedZH
        row["linkedEnglishName"] = linkedEN
    }
}
