import Foundation

/// Unified two-card Inventory workbench (Acquire Items + Manage Held Items)
/// routing strictly to the existing exact native Figurine, Relic and Tribute
/// requests without inventing any new native mutation authority.
enum DemonicMahjongInventoryWorkbench {
    enum Category: String, CaseIterable {
        case spirit, relic, offering

        var titleKey: String { "demonicMahjong.category." + rawValue }
        var names: [String: String] {
            [
                "en": BackendFiles.localizedText(titleKey, "en"),
                "zh-CN": BackendFiles.localizedText(titleKey, "zh-CN"),
            ]
        }
        var section: WorkbenchState.Text { .init(titleKey) }
    }

    private static let spiritKeys: Set<String> = ["mapSpiritOwner", "mapSpiritVersion", "mapSpiritOwned"]
    private static let relicKeys: Set<String> = ["mapRelicOwner", "mapRelicVersion", "mapRelicOwned"]
    private static let offeringKeys: Set<String> = ["mapOfferingOwner", "mapOfferingVersion", "mapOfferingOwned"]
    private static let allMapBindingKeys = spiritKeys.union(relicKeys).union(offeringKeys)

    private static func extract(_ keys: Set<String>, from params: BackendFields,
                                allowed: Set<String>) throws -> BackendFields {
        guard Set(params.keys).isSubset(of: allowed) else {
            throw WorkerFailure.invalid("Unexpected inventory request parameters.")
        }
        var result: BackendFields = [:]
        for key in keys {
            guard let value = params[key] else { throw WorkerFailure.invalid("Missing inventory owner binding.") }
            result[key] = value
        }
        return result
    }

    private static func stripPrefix(_ value: String, expected: String) throws -> String {
        let prefix = expected + ":"
        guard value.hasPrefix(prefix) else { throw WorkerFailure.invalid("Mismatched inventory item category.") }
        return String(value.dropFirst(prefix.count))
    }

    static func acquireMutation(_ params: BackendFields) throws -> DemonicMahjongMutation {
        guard case .string(let rawCategory) = params["category"], let category = Category(rawValue: rawCategory),
              case .string(let rawID) = params["id"] else {
            throw WorkerFailure.invalid("Invalid inventory acquisition request.")
        }
        let itemID = try stripPrefix(rawID, expected: category.rawValue)
        let allowed = allMapBindingKeys.union(["category", "id"])
        switch category {
        case .spirit:
            var mapped = try extract(spiritKeys, from: params, allowed: allowed)
            mapped["id"] = .string(itemID)
            return try DemonicMahjongMapSpirits.Request(mapped).mutation()
        case .relic:
            var mapped = try extract(relicKeys, from: params, allowed: allowed)
            mapped["operation"] = .string("add")
            mapped["id"] = .string(itemID)
            return try DemonicMahjongMapRelics.Request(mapped).mutation()
        case .offering:
            var mapped = try extract(offeringKeys, from: params, allowed: allowed)
            mapped["operation"] = .string("add")
            mapped["id"] = .string(itemID)
            return try DemonicMahjongMapOfferings.Request(mapped).mutation()
        }
    }

    static func replaceMutation(_ params: BackendFields) throws -> DemonicMahjongMutation {
        guard case .string(let rawInstance) = params["instance"],
              case .string(let rawReplacement) = params["replacement"] else {
            throw WorkerFailure.invalid("Invalid inventory replacement request.")
        }
        let allowed = allMapBindingKeys.union(["instance", "replacement"])
        if rawInstance.hasPrefix("spirit:") {
            var mapped = try extract(spiritKeys, from: params, allowed: allowed)
            mapped["instance"] = .string(String(rawInstance.dropFirst("spirit:".count)))
            mapped["replacement"] = .string(try stripPrefix(rawReplacement, expected: "spirit"))
            let request = try DemonicMahjongMapSpirits.ReplaceRequest(mapped)
            guard request.newId != 0 else { throw WorkerFailure.invalid("Missing Figurine replacement.") }
            return try request.mutation()
        }
        if rawInstance.hasPrefix("relic:") {
            var mapped = try extract(relicKeys, from: params, allowed: allowed)
            mapped["operation"] = .string("replace")
            mapped["instance"] = .string(String(rawInstance.dropFirst("relic:".count)))
            mapped["replacement"] = .string(try stripPrefix(rawReplacement, expected: "relic"))
            return try DemonicMahjongMapRelics.Request(mapped).mutation()
        }
        if rawInstance.hasPrefix("offering:") {
            var mapped = try extract(offeringKeys, from: params, allowed: allowed)
            mapped["operation"] = .string("replace")
            mapped["instance"] = .string(String(rawInstance.dropFirst("offering:".count)))
            mapped["replacement"] = .string(try stripPrefix(rawReplacement, expected: "offering"))
            return try DemonicMahjongMapOfferings.Request(mapped).mutation()
        }
        throw WorkerFailure.invalid("Unsupported held item replacement.")
    }

    static func removeMutation(_ params: BackendFields) throws -> DemonicMahjongMutation {
        guard case .string(let rawInstance) = params["instance"] else {
            throw WorkerFailure.invalid("Invalid inventory removal request.")
        }
        let allowed = allMapBindingKeys.union(["spiritOwner", "instance"])
        if rawInstance.hasPrefix("matchSpirit:") {
            var mapped = try extract(["spiritOwner"], from: params, allowed: allowed)
            mapped["instance"] = .string(String(rawInstance.dropFirst("matchSpirit:".count)))
            return try DemonicMahjongInventory.RemoveSpiritRequest(mapped).mutation()
        }
        if rawInstance.hasPrefix("spirit:") {
            var mapped = try extract(spiritKeys, from: params, allowed: allowed)
            mapped["instance"] = .string(String(rawInstance.dropFirst("spirit:".count)))
            let request = try DemonicMahjongMapSpirits.ReplaceRequest(mapped)
            guard request.newId == 0 else { throw WorkerFailure.invalid("Unexpected Figurine replacement.") }
            return try request.mutation()
        }
        if rawInstance.hasPrefix("relic:") {
            var mapped = try extract(relicKeys, from: params, allowed: allowed)
            mapped["operation"] = .string("remove")
            mapped["instance"] = .string(String(rawInstance.dropFirst("relic:".count)))
            return try DemonicMahjongMapRelics.Request(mapped).mutation()
        }
        if rawInstance.hasPrefix("offering:") {
            var mapped = try extract(offeringKeys, from: params, allowed: allowed)
            mapped["operation"] = .string("remove")
            mapped["instance"] = .string(String(rawInstance.dropFirst("offering:".count)))
            return try DemonicMahjongMapOfferings.Request(mapped).mutation()
        }
        throw WorkerFailure.invalid("Unsupported held item removal.")
    }

    private static func displayNames(_ item: DemonicMahjongInventory.Item, category: String, index: Int,
                                     catalog: DemonicMahjongInventory.NameTerms) -> [String: String]? {
        guard let term = item.nameTerm, term.hasPrefix("\(category)/Individual/\(item.id)_"),
              let translation = catalog[term], let en = translation["en"], !en.isEmpty,
              let zh = translation["zh-CN"], !zh.isEmpty else { return nil }
        return ["en": "\(index + 1) · \(en)", "zh-CN": "\(index + 1) · \(zh)"]
    }

    private static func browseSpirits(_ names: DemonicMahjongInventory.NameTerms) -> [WorkbenchState.Choice] {
        names.keys.filter { $0.hasPrefix("LingYong/Individual/") }.sorted().compactMap { term in
            names[term].flatMap { DemonicMahjongInventory.browseChoice(id: "spirit:" + term, names: $0) }
        }
    }

    private static func browseRelics(_ names: DemonicMahjongInventory.NameTerms,
                                     idTerms: DemonicMahjongMapRelics.IDTerms) -> [WorkbenchState.Choice] {
        idTerms.keys.sorted().compactMap { id in
            guard let term = idTerms[id], let labels = names[term] else { return nil }
            return DemonicMahjongInventory.browseChoice(id: "relic:" + id, names: labels)
        }
    }

    private static func browseOfferings(_ names: DemonicMahjongInventory.NameTerms,
                                        catalog: DemonicMahjongSavedInventory.Catalog) -> [WorkbenchState.Choice] {
        catalog.offeringLevels.keys.sorted().flatMap { id -> [WorkbenchState.Choice] in
            (catalog.offeringLevels[id] ?? []).enumerated().compactMap { level, term in
                names[term].flatMap { DemonicMahjongInventory.browseChoice(id: "offering:\(id):\(level)", names: $0) }
            }
        }
    }

    static func project(_ state: inout WorkbenchState,
                        inventory: DemonicMahjongInventory.Status?,
                        spiritProgress: DemonicMahjongSpiritProgress.Status?,
                        mapSpirits: DemonicMahjongMapSpirits.Status?,
                        mapRelics: DemonicMahjongMapRelics.Status?,
                        mapOfferings: DemonicMahjongMapOfferings.Status?,
                        writable: Bool,
                        names: DemonicMahjongInventory.NameTerms,
                        relicTerms: DemonicMahjongMapRelics.IDTerms,
                        offeringCatalog: DemonicMahjongSavedInventory.Catalog) {
        let notConnected = WorkbenchState.Text("demonicMahjong.issue.notConnected")
        let mapOnly = state.connected ? WorkbenchState.Text("demonicMahjong.issue.mapOnly") : notConnected
        let noHeldItems = state.connected ? WorkbenchState.Text("demonicMahjong.issue.noHeldItems") : notConnected
        let slotsFull = WorkbenchState.Text("demonicMahjong.issue.slotsFull")

        // 0. Read-only match capacity observations (overridden by Economy when on map).
        let currentInventory = state.connected && inventory?.consistent == true && inventory?.ownerObservation == .present ? inventory : nil
        for (id, value) in [("spiritSlots", currentInventory?.spiritSlots),
                            ("offeringSlots", currentInventory?.offeringSlots),
                            ("spiritStorageSlots", currentInventory?.spiritStorageSlots)] {
            state.controls[id] = .init(value: value.map { .integer(Int64($0)) }, issue: mapOnly)
        }

        let liveSpirits = state.connected && mapSpirits?.consistent == true ? mapSpirits : nil
        let liveRelics = state.connected && mapRelics?.consistent == true ? mapRelics : nil
        let liveOfferings = state.connected && mapOfferings?.consistent == true ? mapOfferings : nil

        let spiritTermKeys = names.keys.filter { $0.hasPrefix("LingYong/Individual/") }.sorted()
        func spiritLabels(_ term: Int32) -> [String: String]? {
            guard spiritTermKeys.indices.contains(Int(term)), let labels = names[spiritTermKeys[Int(term)]],
                  let en = labels["en"], let zh = labels["zh-CN"], !en.isEmpty, !zh.isEmpty else { return nil }
            return ["en": en, "zh-CN": zh]
        }
        func relicLabels(_ id: Int32, index: Int? = nil) -> [String: String]? {
            guard let term = relicTerms[String(id)], let labels = names[term],
                  let en = labels["en"], let zh = labels["zh-CN"], !en.isEmpty, !zh.isEmpty else { return nil }
            guard let index else { return ["en": en, "zh-CN": zh] }
            return ["en": "\(index + 1) · \(en)", "zh-CN": "\(index + 1) · \(zh)"]
        }
        func offeringLabels(_ row: [Int32], index: Int? = nil) -> [String: String]? {
            guard let terms = offeringCatalog.offeringLevels[String(row[0])], terms.indices.contains(Int(row[1])),
                  let labels = names[terms[Int(row[1])]], let en = labels["en"], let zh = labels["zh-CN"],
                  !en.isEmpty, !zh.isEmpty else { return nil }
            guard let index else { return ["en": en, "zh-CN": zh] }
            return ["en": "\(index + 1) · \(en)", "zh-CN": "\(index + 1) · \(zh)"]
        }

        let spiritCatalogChoices: [WorkbenchState.Choice] = (liveSpirits?.eligible ?? []).compactMap { row in
            spiritLabels(row[1]).map { DemonicMahjongInventory.catalogChoice(id: "spirit:\(row[0]):\(row[1])", names: $0) }
        }
        let relicCatalogChoices: [WorkbenchState.Choice] = (liveRelics?.eligible ?? []).compactMap { id in
            relicLabels(id).map { .init(id: "relic:\(id)", names: $0) }
        }
        let offeringCatalogChoices: [WorkbenchState.Choice] = (liveOfferings?.eligible ?? []).compactMap { row in
            offeringLabels(row).map { DemonicMahjongInventory.catalogChoice(id: "offering:\(row[0]):\(row[1])", names: $0) }
        }

        // 1. Card 1: Acquire Items (cross-category searchable editor).
        let categoryChoices = Category.allCases.map { WorkbenchState.Choice(id: $0.rawValue, names: $0.names) }
        var acquireVariants: [String: WorkbenchState.InputVariant] = [:]
        var acquireBinding: BackendFields = [:]
        var acquireAllowed: [String] = []
        var acquireSubjectActions: [String: WorkbenchState.SubjectAction] = [:]

        func populateAcquire(_ category: Category, livePresent: Bool, canAdd: Bool,
                             liveChoices: [WorkbenchState.Choice], browse: () -> [WorkbenchState.Choice],
                             binding: BackendFields?) {
            if livePresent {
                acquireVariants[category.rawValue] = .init(selected: liveChoices.first.map { .string($0.id) },
                                                           choices: liveChoices,
                                                           issue: liveChoices.isEmpty ? mapOnly : nil)
                if writable, canAdd, let binding, !liveChoices.isEmpty {
                    acquireBinding.merge(binding) { _, new in new }
                    acquireAllowed.append(contentsOf: liveChoices.map(\.id))
                } else if !liveChoices.isEmpty {
                    let reason = !canAdd ? slotsFull : mapOnly
                    for choice in liveChoices { acquireSubjectActions[choice.id] = .init(issue: reason) }
                }
            } else {
                let browsable = browse()
                acquireVariants[category.rawValue] = .init(choices: browsable, issue: browsable.isEmpty ? mapOnly : nil)
            }
        }
        populateAcquire(.spirit, livePresent: liveSpirits != nil, canAdd: liveSpirits?.canAdd == true,
                        liveChoices: spiritCatalogChoices, browse: { browseSpirits(names) }, binding: liveSpirits?.binding)
        populateAcquire(.relic, livePresent: liveRelics != nil, canAdd: liveRelics?.canAdd == true,
                        liveChoices: relicCatalogChoices, browse: { browseRelics(names, idTerms: relicTerms) }, binding: liveRelics?.binding)
        populateAcquire(.offering, livePresent: liveOfferings != nil, canAdd: liveOfferings?.canAdd == true,
                        liveChoices: offeringCatalogChoices, browse: { browseOfferings(names, catalog: offeringCatalog) }, binding: liveOfferings?.binding)

        var acquireSelectionOwner: BackendFields = [:]
        if let b = liveSpirits?.binding { acquireSelectionOwner.merge(b) { _, new in new } }
        if let b = liveRelics?.binding { acquireSelectionOwner.merge(b) { _, new in new } }
        if let b = liveOfferings?.binding { acquireSelectionOwner.merge(b) { _, new in new } }

        state.controls["acquireItemCategory"] = .init(choices: categoryChoices, selected: .string(Category.spirit.rawValue),
            selectionOwner: acquireSelectionOwner.isEmpty ? nil : acquireSelectionOwner)
        state.controls["acquireItemChoice"] = .init(variants: acquireVariants)
        let anyMapPresent = liveSpirits != nil || liveRelics != nil || liveOfferings != nil
        let anyFull = (liveSpirits?.canAdd == false) || (liveRelics?.canAdd == false) || (liveOfferings?.canAdd == false)
        let acquireTopIssue: WorkbenchState.Text? = acquireAllowed.isEmpty
            ? (anyMapPresent && anyFull ? slotsFull : mapOnly)
            : nil
        state.controls["acquireInventoryItem"] = .init(
            issue: acquireTopIssue,
            binding: acquireAllowed.isEmpty ? nil : acquireBinding,
            allowedSubjects: acquireAllowed,
            subjectActions: acquireSubjectActions.isEmpty ? nil : acquireSubjectActions
        )

        // 2. Card 2: Manage Held Items (unified held spirits, relics & offerings).
        var ownedChoices: [WorkbenchState.Choice] = []
        var replacementVariants: [String: WorkbenchState.InputVariant] = [:]
        var replaceAllowed: [String] = []
        var replaceBinding: BackendFields = [:]
        var replaceSubjectActions: [String: WorkbenchState.SubjectAction] = [:]
        var removeAllowed: [String] = []
        var removeBinding: BackendFields = [:]
        var removeSubjectActions: [String: WorkbenchState.SubjectAction] = [:]
        var manageSelectionOwner: BackendFields = [:]

        var lists = state.lists ?? [:]
        if !spiritCatalogChoices.isEmpty { lists["mahjong-spirit-catalog"] = spiritCatalogChoices }

        // 2a. Figurines: map spirits take precedence on the map; match spirits apply during a match.
        if let liveSpirits {
            manageSelectionOwner.merge(liveSpirits.binding) { _, new in new }
            let rows: [(Int, String, WorkbenchState.Choice)] = (liveSpirits.ownedTerms ?? []).enumerated().compactMap { index, term in
                guard let localized = spiritLabels(term) else { return nil }
                let subject = "spirit:" + liveSpirits.subject(index)
                var choice = DemonicMahjongInventory.catalogChoice(id: subject, names: localized.mapValues { "\(index + 1) · \($0)" })
                choice.section = Category.spirit.section
                return (index, subject, choice)
            }
            ownedChoices.append(contentsOf: rows.map(\.2))
            for (index, subject, _) in rows {
                let id = liveSpirits.owned[index]
                let unique = (1..<10000).contains(id) && liveSpirits.owned.filter({ $0 == id }).count == 1
                if unique, liveSpirits.canReplace == true, writable {
                    removeAllowed.append(subject)
                    removeBinding.merge(liveSpirits.binding) { _, new in new }
                } else {
                    removeSubjectActions[subject] = .init(issue: mapOnly)
                }
                if unique, liveSpirits.canReplace == true, !spiritCatalogChoices.isEmpty {
                    replacementVariants[subject] = .init(selected: spiritCatalogChoices.first.map { .string($0.id) },
                                                         list: "mahjong-spirit-catalog")
                    if writable {
                        replaceAllowed.append(subject)
                        replaceBinding.merge(liveSpirits.binding) { _, new in new }
                    } else {
                        replaceSubjectActions[subject] = .init(issue: mapOnly)
                    }
                } else {
                    replacementVariants[subject] = .init(issue: mapOnly)
                    replaceSubjectActions[subject] = .init(issue: mapOnly)
                }
            }
        } else if let currentInventory, let list = currentInventory.spiritItems, let count = currentInventory.spiritCount {
            if let owner = currentInventory.spiritOwner { manageSelectionOwner["spiritOwner"] = .string(owner) }
            for (index, item) in list.items.enumerated() {
                guard let labels = displayNames(item, category: "LingYong", index: index, catalog: names) else { continue }
                let raw = currentInventory.spiritOwner.map { "\($0):\(list.version):\(item.instance):\(item.id):\(count)" }
                    ?? "observed:\(item.instance)"
                let subject = "matchSpirit:" + raw
                var choice = DemonicMahjongInventory.catalogChoice(id: subject, names: labels)
                choice.section = Category.spirit.section
                ownedChoices.append(choice)
                replacementVariants[subject] = .init(issue: mapOnly)
                replaceSubjectActions[subject] = .init(issue: mapOnly)
                if writable, let owner = currentInventory.spiritOwner {
                    removeAllowed.append(subject)
                    removeBinding["spiritOwner"] = .string(owner)
                } else {
                    removeSubjectActions[subject] = .init(issue: mapOnly)
                }
            }
        }

        // 2b. Relics
        if let liveRelics {
            manageSelectionOwner.merge(liveRelics.binding) { _, new in new }
            for index in liveRelics.owned.indices {
                guard let labels = relicLabels(liveRelics.owned[index], index: index) else { continue }
                let subject = "relic:" + liveRelics.subject(index)
                ownedChoices.append(.init(id: subject, names: labels, section: Category.relic.section))
                if writable {
                    removeAllowed.append(subject)
                    removeBinding.merge(liveRelics.binding) { _, new in new }
                } else {
                    removeSubjectActions[subject] = .init(issue: mapOnly)
                }
                let currentID = "relic:\(liveRelics.owned[index])"
                let options = relicCatalogChoices.filter { $0.id != currentID }
                if !options.isEmpty {
                    replacementVariants[subject] = .init(selected: options.first.map { .string($0.id) }, choices: options)
                    if writable {
                        replaceAllowed.append(subject)
                        replaceBinding.merge(liveRelics.binding) { _, new in new }
                    } else {
                        replaceSubjectActions[subject] = .init(issue: mapOnly)
                    }
                } else {
                    replacementVariants[subject] = .init(issue: mapOnly)
                    replaceSubjectActions[subject] = .init(issue: mapOnly)
                }
            }
        } else if let rows = currentInventory?.relicItems {
            for (index, item) in rows.items.enumerated() {
                guard let labels = displayNames(item, category: "Relic", index: index, catalog: names) else { continue }
                let subject = "matchRelic:\(item.instance)"
                var choice = DemonicMahjongInventory.catalogChoice(id: subject, names: labels)
                choice.section = Category.relic.section
                ownedChoices.append(choice)
                replacementVariants[subject] = .init(issue: mapOnly)
                replaceSubjectActions[subject] = .init(issue: mapOnly)
                removeSubjectActions[subject] = .init(issue: mapOnly)
            }
        }

        // 2c. Tributes (Offerings)
        if let liveOfferings {
            manageSelectionOwner.merge(liveOfferings.binding) { _, new in new }
            let removable = Set(liveOfferings.removable.map(liveOfferings.subject))
            for index in liveOfferings.owned.indices {
                let row = liveOfferings.owned[index]
                guard let labels = offeringLabels(row, index: index) else { continue }
                let rawSubject = liveOfferings.subject(index)
                let subject = "offering:" + rawSubject
                var choice = DemonicMahjongInventory.catalogChoice(id: subject, names: labels)
                choice.section = Category.offering.section
                ownedChoices.append(choice)
                let canModify = removable.contains(rawSubject)
                if writable && canModify {
                    removeAllowed.append(subject)
                    removeBinding.merge(liveOfferings.binding) { _, new in new }
                } else {
                    removeSubjectActions[subject] = .init(issue: mapOnly)
                }
                let currentID = "offering:\(row[0]):\(row[1])"
                let options = offeringCatalogChoices.filter { $0.id != currentID }
                if canModify && !options.isEmpty {
                    replacementVariants[subject] = .init(selected: options.first.map { .string($0.id) }, choices: options)
                    if writable {
                        replaceAllowed.append(subject)
                        replaceBinding.merge(liveOfferings.binding) { _, new in new }
                    } else {
                        replaceSubjectActions[subject] = .init(issue: mapOnly)
                    }
                } else {
                    replacementVariants[subject] = .init(issue: mapOnly)
                    replaceSubjectActions[subject] = .init(issue: mapOnly)
                }
            }
        } else if let rows = currentInventory?.offeringItems {
            for (index, item) in rows.items.enumerated() {
                guard let labels = displayNames(item, category: "Offering", index: index, catalog: names) else { continue }
                let subject = "matchOffering:\(item.instance)"
                var choice = DemonicMahjongInventory.catalogChoice(id: subject, names: labels)
                choice.section = Category.offering.section
                ownedChoices.append(choice)
                replacementVariants[subject] = .init(issue: mapOnly)
                replaceSubjectActions[subject] = .init(issue: mapOnly)
                removeSubjectActions[subject] = .init(issue: mapOnly)
            }
        }

        if !lists.isEmpty { state.lists = lists }
        state.controls["ownedItem"] = .init(
            issue: ownedChoices.isEmpty ? noHeldItems : nil,
            choices: ownedChoices,
            selected: ownedChoices.first.map { .string($0.id) },
            selectionOwner: manageSelectionOwner.isEmpty ? nil : manageSelectionOwner
        )
        state.controls["replacementItem"] = .init(
            issue: replacementVariants.isEmpty ? mapOnly : nil,
            variants: replacementVariants.isEmpty ? nil : replacementVariants
        )
        state.controls["replaceInventoryItem"] = .init(
            issue: replaceAllowed.isEmpty ? mapOnly : nil,
            binding: replaceAllowed.isEmpty ? nil : replaceBinding,
            allowedSubjects: replaceAllowed,
            subjectActions: replaceSubjectActions.isEmpty ? nil : replaceSubjectActions
        )
        let removeFallbackIssue = ownedChoices.isEmpty ? noHeldItems : mapOnly
        state.controls["removeInventoryItem"] = .init(
            issue: removeAllowed.isEmpty ? removeFallbackIssue : nil,
            binding: removeAllowed.isEmpty ? nil : removeBinding,
            allowedSubjects: removeAllowed,
            subjectActions: removeSubjectActions.isEmpty ? nil : removeSubjectActions
        )

        // 2d. Optional figurine growth / charge row (omitted for every unsupported item).
        let matchOnly = state.connected ? WorkbenchState.Text("demonicMahjong.issue.matchOnly") : notConnected
        let validProgress = state.connected ? spiritProgress.flatMap { $0.consistent(inventory: currentInventory) ? $0 : nil } : nil
        let progressBinding: BackendFields? = validProgress.map { ["spiritOwner": .string($0.owner)] }
        let spiritCount = currentInventory?.spiritCount
        for (kind, inputID, actionID) in [(DemonicMahjongSpiritProgress.Kind.growth, "spiritGrowthInput", "setSpiritGrowth"),
                                          (.charge, "spiritChargeInput", "setSpiritCharge")] {
            var variants: [String: WorkbenchState.InputVariant] = [:]
            var allowed: [String] = []
            for choice in ownedChoices { variants[choice.id] = .init(omitted: true) }
            if let validProgress, let spiritCount {
                for row in validProgress.rows where row.kind == kind {
                    let physical = "matchSpirit:\(validProgress.owner):\(validProgress.version):\(row.instance):\(row.id):\(spiritCount)"
                    guard variants[physical] != nil, let value = row.value else { continue }
                    let ceiling = kind == .growth
                        ? BackendValue.real(Double(Float.greatestFiniteMagnitude))
                        : .integer(Int64(row.maximum!))
                    variants[physical] = .init(value: value, minimum: .integer(0), ceiling: ceiling, inputEnabled: writable)
                    if writable { allowed.append(physical) }
                }
            }
            state.controls[inputID] = .init(issue: variants.isEmpty ? matchOnly : nil,
                                            variants: variants.isEmpty ? nil : variants)
            state.controls[actionID] = .init(issue: allowed.isEmpty ? matchOnly : nil,
                                             binding: allowed.isEmpty ? nil : progressBinding,
                                             allowedSubjects: allowed)
        }
    }
}
