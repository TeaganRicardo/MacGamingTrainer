import Foundation

/// Unified Progression workbench projections (Characters + Collections & Patterns)
/// routing strictly to the existing exact native Role, Collection, Eligibility
/// and Pattern requests without inventing new mutation authority.
enum DemonicMahjongProgressionWorkbench {
    enum CollectionCategory: String, CaseIterable {
        case spirit, relic, offering, tile, pattern

        var titleKey: String { "demonicMahjong.category." + rawValue }
        var names: [String: String] {
            [
                "en": BackendFiles.localizedText(titleKey, "en"),
                "zh-CN": BackendFiles.localizedText(titleKey, "zh-CN"),
            ]
        }
        var catalogBindingKey: String { rawValue + "Catalog" }
        var eligibilityBindingKey: String { rawValue + "EligibilityCatalog" }
        var discoveryDomain: DemonicMahjongCollectionDiscovery.Domain? {
            switch self {
            case .spirit: .spirit
            case .relic: .relic
            case .offering: .offering
            case .tile: .tile
            case .pattern: nil
            }
        }
        var eligibilityDomain: DemonicMahjongEligibility.Domain? {
            switch self {
            case .spirit: .spirit
            case .relic: .relic
            default: nil
            }
        }
    }

    static let knownRoleIDs: [Int32] = [
        1, 2, 4, 5, 7, 8, 9, 10, 11, 12, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28,
        29, 31, 32, 33, 34, 35, 36, 37, 38, 39, 40, 41, 42, 43, 44, 45, 46, 47, 48, 49, 50, 51,
    ]
    static let knownPatternIDs: [Int32] = [
        1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22,
        24, 25, 26, 27, 28, 29, 30, 32, 33, 34, 35, 36, 37, 38, 39, 40, 41, 42, 43, 44,
        45, 46, 47, 48, 49, 50, 51, 52, 53, 54, 55, 56, 57, 58, 59, 60, 61, 62, 63, 64,
        65, 66, 67, 68, 69, 70, 71, 72, 73, 74, 75, 76, 77, 78, 79, 80, 81, 82, 83, 84,
        85, 86, 87, 88, 89, 90, 91, 92, 93, 94, 95, 96, 97, 98, 99, 100, 101, 102, 103,
        104, 105, 106, 107, 108, 109, 110, 111, 112, 113, 114, 115, 116, 117, 118, 119,
        120, 121, 122, 123, 124, 139, 140,
    ]
    static let knownTileCollectionIDs: [Int32] = [
        1, 2, 3, 4, 5, 8, 9, 10, 11, 12, 29, 33, 34, 35, 37, 9999,
        10014, 10015, 10016, 10017, 10018, 10019, 10020, 10021, 10022, 10023,
        10024, 10025, 10026, 10027, 10028, 10030, 10031, 10032, 10036, 10037, 10038,
    ]
    private static let duplicatePatternIDs: Set<Int32> = [113, 124]
    private static let duplicateTileCollectionIDs: Set<Int32> = [9999, 10032]

    private static let allCatalogKeys = Set(CollectionCategory.allCases.map(\.catalogBindingKey))
    private static let allEligibilityKeys: Set<String> = [
        CollectionCategory.spirit.eligibilityBindingKey,
        CollectionCategory.relic.eligibilityBindingKey,
    ]

    private static func roleNames(_ id: Int32) -> [String: String] {
        var names = [String: String]()
        for language in ["zh-CN", "en"] {
            names[language] = BackendFiles.localizedTextIfPresent("demonicMahjong.saveEditor.role." + String(id), language)
                ?? BackendFiles.localizedText("demonicMahjong.saveEditor.characterID", language, [String(id)])
        }
        return names
    }

    private static func patternNames(_ id: Int32) -> [String: String] {
        var names = [String: String]()
        for language in ["zh-CN", "en"] {
            names[language] = BackendFiles.localizedTextIfPresent("demonicMahjong.pattern." + String(id), language)
                ?? BackendFiles.localizedText("demonicMahjong.input.patternID", language, [String(id)])
        }
        return names
    }

    private static func tileCollectionNames(_ id: Int32) -> [String: String] {
        var names = [String: String]()
        for language in ["zh-CN", "en"] {
            names[language] = BackendFiles.localizedTextIfPresent("demonicMahjong.tileCollection." + String(id), language)
                ?? BackendFiles.localizedText("demonicMahjong.input.collectionID", language, [String(id)])
        }
        return names
    }

    private static func tileDisambiguation(_ id: Int32) -> [WorkbenchState.Text] {
        guard duplicateTileCollectionIDs.contains(id) else { return [] }
        return [.init(id < 10000 ? "demonicMahjong.choice.tileVariantTag" : "demonicMahjong.choice.tileSpiritTag")]
    }

    private static func patternDisambiguation(_ id: Int32) -> [WorkbenchState.Text] {
        duplicatePatternIDs.contains(id) ? [.init("demonicMahjong.choice.entryId", arguments: [String(id)])] : []
    }

    static func discoverEntryMutation(_ params: BackendFields) throws -> DemonicMahjongMutation {
        let allowed = allCatalogKeys.union(["profileOwner", "category", "id"])
        guard Set(params.keys).isSubset(of: allowed),
              case .string(let rawCategory) = params["category"],
              let category = CollectionCategory(rawValue: rawCategory),
              case .string(let rawID) = params["id"],
              let owner = params["profileOwner"],
              let catalog = params[category.catalogBindingKey] else {
            throw WorkerFailure.invalid("Invalid collection entry unlock request.")
        }
        let prefix = category.rawValue + ":"
        guard rawID.hasPrefix(prefix) else { throw WorkerFailure.invalid("Mismatched collection category.") }
        let entryID = String(rawID.dropFirst(prefix.count))
        if category == .pattern {
            return try DemonicMahjongPatterns.Request(method: "unlock_pattern", params: [
                "profileOwner": owner,
                "patternCatalog": catalog,
                "id": .string(entryID),
            ]).mutation()
        }
        guard let domain = category.discoveryDomain else { throw WorkerFailure.invalid("Unsupported collection domain.") }
        return try DemonicMahjongCollectionDiscovery.Request(method: domain.method, params: [
            "profileOwner": owner,
            "collectionCatalog": catalog,
            "id": .string(entryID),
        ]).mutation()
    }

    static func unlockAvailabilityMutation(_ params: BackendFields) throws -> DemonicMahjongMutation {
        let allowed = allEligibilityKeys.union(["profileOwner", "category", "id"])
        guard Set(params.keys).isSubset(of: allowed),
              case .string(let rawCategory) = params["category"],
              let category = CollectionCategory(rawValue: rawCategory),
              let domain = category.eligibilityDomain,
              case .string(let rawID) = params["id"],
              let owner = params["profileOwner"],
              let catalog = params[category.eligibilityBindingKey] else {
            throw WorkerFailure.invalid("Invalid collection availability request.")
        }
        let prefix = category.rawValue + ":"
        guard rawID.hasPrefix(prefix) else { throw WorkerFailure.invalid("Mismatched availability category.") }
        let entryID = String(rawID.dropFirst(prefix.count))
        return try DemonicMahjongEligibility.Request(method: domain.method, params: [
            "profileOwner": owner,
            "eligibilityCatalog": catalog,
            "id": .string(entryID),
        ]).mutation()
    }

    /// Unified Character card merging Character Unlock and Character Levels.
    static func projectCharacters(_ state: inout WorkbenchState,
                                  owner: String?,
                                  catalog: DemonicMahjongRoleUnlock.Status?,
                                  rows: [DemonicMahjongRoles.Row]?,
                                  writable: Bool) {
        let unavailable = WorkbenchState.Text(state.connected ? "demonicMahjong.issue.profileUnavailable" : "demonicMahjong.issue.notConnected")
        let validOwner = state.connected ? owner.flatMap { DemonicMahjongProgression.validToken($0) ? $0 : nil } : nil
        let validCatalog = validOwner != nil ? catalog.flatMap { $0.consistent && $0.catalog.count <= 128 ? $0 : nil } : nil
        let validRows = validOwner != nil ? rows.flatMap { DemonicMahjongRoles.consistent($0) && !$0.isEmpty ? $0 : nil } : nil

        let unlockBinding: BackendFields? = validOwner.flatMap { token in
            validCatalog.map { ["profileOwner": .string(token), "roleCatalog": .string($0.encodedCatalog)] }
        }
        let rolesBinding: BackendFields? = validOwner.flatMap { token in
            validRows.map { ["profileOwner": .string(token), "roleRoster": .string(DemonicMahjongRoles.roster($0))] }
        }
        state.controls["unlockAllCharacters"] = .init(issue: writable && unlockBinding != nil ? nil : unavailable,
                                                      binding: writable ? unlockBinding : nil)
        state.controls["maxCharacterLevels"] = .init(issue: writable && rolesBinding != nil ? nil : unavailable,
                                                     binding: writable ? rolesBinding : nil)

        guard validCatalog != nil || validRows != nil else {
            let browse: [WorkbenchState.Choice] = state.connected ? [] : knownRoleIDs.compactMap { id in
                DemonicMahjongInventory.browseChoice(id: "role:\(id)", names: roleNames(id))
            }
            state.controls["characterLevelSubject"] = .init(issue: browse.isEmpty ? unavailable : nil, choices: browse)
            for id in ["characterLevel", "activeSkillLevel", "passiveSkillLevel",
                       "unlockCharacter", "setCharacterLevel", "setActiveSkillLevel", "setPassiveSkillLevel"] {
                state.controls[id] = .init(issue: unavailable)
            }
            return
        }

        let ownedByID = Dictionary(uniqueKeysWithValues: (validRows ?? []).map { ($0.id, $0) })
        let catalogUnlocked = Set(validCatalog?.unlocked ?? [])
        var orderedIDs: [Int32] = []
        var seen = Set<Int32>()
        for id in (validCatalog?.catalog ?? []) + (validRows?.map(\.id) ?? []) {
            if seen.insert(id).inserted { orderedIDs.append(id) }
        }

        var choices: [WorkbenchState.Choice] = []
        var levelVariants: [String: WorkbenchState.InputVariant] = [:]
        var activeVariants: [String: WorkbenchState.InputVariant] = [:]
        var passiveVariants: [String: WorkbenchState.InputVariant] = [:]
        var unlockAllowed: [String] = []
        var unlockActions: [String: WorkbenchState.SubjectAction] = [:]
        var levelAllowed: [String] = []

        for id in orderedIDs {
            let idStr = String(id)
            if let row = ownedByID[id] {
                let detail: [WorkbenchState.Text] = [
                    .init("demonicMahjong.choice.roleSummary",
                          arguments: [String(row.level), String(row.active), String(row.passive)])
                ]
                choices.append(.init(id: idStr, names: roleNames(id), detail: detail))
                unlockActions[idStr] = .init(hidden: true)
                levelVariants[idStr] = .init(value: .integer(Int64(row.level)), minimum: .integer(Int64(row.level)),
                                             ceiling: .integer(7), inputEnabled: writable)
                activeVariants[idStr] = .init(value: .integer(Int64(row.active)), minimum: .integer(1),
                                              ceiling: .integer(3), inputEnabled: writable)
                passiveVariants[idStr] = .init(value: .integer(Int64(row.passive)), minimum: .integer(1),
                                               ceiling: .integer(3), inputEnabled: writable)
                if writable && rolesBinding != nil { levelAllowed.append(idStr) }
            } else if catalogUnlocked.contains(id) {
                choices.append(.init(id: idStr, names: roleNames(id), detail: [.init("demonicMahjong.choice.unlocked")]))
                unlockActions[idStr] = .init(hidden: true)
                levelVariants[idStr] = .init(omitted: true)
                activeVariants[idStr] = .init(omitted: true)
                passiveVariants[idStr] = .init(omitted: true)
            } else {
                choices.append(.init(id: idStr, names: roleNames(id), detail: [.init("demonicMahjong.choice.locked")]))
                levelVariants[idStr] = .init(omitted: true)
                activeVariants[idStr] = .init(omitted: true)
                passiveVariants[idStr] = .init(omitted: true)
                if writable, unlockBinding != nil, validCatalog?.catalog.contains(id) == true {
                    unlockAllowed.append(idStr)
                }
            }
        }

        let firstLocked = orderedIDs.first { ownedByID[$0] == nil && !catalogUnlocked.contains($0) }
        let firstUnmaxed = orderedIDs.first { ownedByID[$0].map { $0.level < 7 || $0.active < 3 || $0.passive < 3 } == true }
        let initialID = (firstLocked ?? firstUnmaxed ?? orderedIDs.first).map(String.init)
        var selectionOwner: BackendFields = [:]
        if let b = unlockBinding { selectionOwner.merge(b) { _, new in new } }
        if let b = rolesBinding { selectionOwner.merge(b) { _, new in new } }

        state.controls["characterLevelSubject"] = .init(
            issue: choices.isEmpty ? unavailable : nil,
            choices: choices,
            selected: initialID.map { .string($0) },
            selectionOwner: selectionOwner.isEmpty ? nil : selectionOwner
        )
        state.controls["characterLevel"] = .init(variants: levelVariants)
        state.controls["activeSkillLevel"] = .init(variants: activeVariants)
        state.controls["passiveSkillLevel"] = .init(variants: passiveVariants)
        state.controls["unlockCharacter"] = .init(
            issue: writable && unlockBinding != nil ? nil : unavailable,
            binding: writable ? unlockBinding : nil,
            allowedSubjects: unlockAllowed,
            subjectActions: unlockActions.isEmpty ? nil : unlockActions
        )
        for id in ["setCharacterLevel", "setActiveSkillLevel", "setPassiveSkillLevel"] {
            state.controls[id] = .init(
                issue: writable && rolesBinding != nil ? nil : unavailable,
                binding: writable ? rolesBinding : nil,
                allowedSubjects: levelAllowed
            )
        }
    }

    private static func browseCollection(_ category: CollectionCategory,
                                         names: DemonicMahjongInventory.NameTerms,
                                         relicTerms: DemonicMahjongMapRelics.IDTerms,
                                         offeringCatalog: DemonicMahjongSavedInventory.Catalog) -> [WorkbenchState.Choice] {
        switch category {
        case .spirit:
            var byID: [Int32: String] = [:]
            for key in names.keys where key.hasPrefix("LingYong/Individual/") {
                let tail = key.dropFirst("LingYong/Individual/".count)
                if let raw = tail.split(separator: "_").first, let id = Int32(raw), byID[id] == nil || key < byID[id]! {
                    byID[id] = key
                }
            }
            return byID.keys.sorted().compactMap { id in
                guard let term = byID[id], let labels = names[term] else { return nil }
                return DemonicMahjongInventory.browseChoice(id: "collection:spirit:\(id)", names: labels)
            }
        case .relic:
            return relicTerms.keys.sorted().compactMap { id in
                guard let term = relicTerms[id], let labels = names[term] else { return nil }
                return DemonicMahjongInventory.browseChoice(id: "collection:relic:\(id)", names: labels)
            }
        case .offering:
            return offeringCatalog.offeringLevels.keys.sorted().compactMap { id in
                guard let term = offeringCatalog.offeringLevels[id]?.first, let labels = names[term] else { return nil }
                return DemonicMahjongInventory.browseChoice(id: "collection:offering:\(id)", names: labels)
            }
        case .tile:
            return knownTileCollectionIDs.map { id in
                var detail = tileDisambiguation(id)
                detail.append(.init("demonicMahjong.issue.catalogBrowse"))
                return .init(id: "catalog:collection:tile:\(id)", names: tileCollectionNames(id),
                             detail: detail, enabled: false, browsable: true)
            }
        case .pattern:
            return knownPatternIDs.map { id in
                var detail = patternDisambiguation(id)
                detail.append(.init("demonicMahjong.issue.catalogBrowse"))
                return .init(id: "catalog:collection:pattern:\(id)", names: patternNames(id),
                             detail: detail, enabled: false, browsable: true)
            }
        }
    }

    /// Unified Collections & Patterns card merging Spirit/Relic/Offering/Tile
    /// encyclopedia discovery, Figurine/Relic acquisition eligibility, and
    /// winning-hand Pattern unlocks under one cross-category searchable card.
    static func projectCollections(_ state: inout WorkbenchState,
                                   owner: String?,
                                   collections: DemonicMahjongCollectionDiscovery.Status?,
                                   patterns: DemonicMahjongPatterns.Status?,
                                   writable: Bool,
                                   names: DemonicMahjongInventory.NameTerms,
                                   relicTerms: DemonicMahjongMapRelics.IDTerms,
                                   offeringCatalog: DemonicMahjongSavedInventory.Catalog) {
        let unavailable = WorkbenchState.Text(state.connected ? "demonicMahjong.issue.profileUnavailable" : "demonicMahjong.issue.notConnected")
        let currentOwner = state.connected ? owner.flatMap { DemonicMahjongProgression.validToken($0) ? $0 : nil } : nil

        let categoryChoices = CollectionCategory.allCases.map { WorkbenchState.Choice(id: $0.rawValue, names: $0.names) }
        var entryVariants: [String: WorkbenchState.InputVariant] = [:]
        var discoverBinding: BackendFields = [:]
        var discoverAllowed: [String] = []
        var discoverActions: [String: WorkbenchState.SubjectAction] = [:]
        var availBinding: BackendFields = [:]
        var availAllowed: [String] = []
        var availActions: [String: WorkbenchState.SubjectAction] = [:]
        var allDiscoveryGroups: [String] = []
        var allAvailGroups: [String] = []

        if let currentOwner {
            discoverBinding["profileOwner"] = .string(currentOwner)
            availBinding["profileOwner"] = .string(currentOwner)
        }

        for domain in DemonicMahjongCollectionDiscovery.Domain.allCases {
            let category = CollectionCategory(rawValue: domain.name)!
            guard let owner = currentOwner, let catalog = collections?[domain], catalog.consistent else {
                let browse = state.connected ? [] : browseCollection(category, names: names, relicTerms: relicTerms, offeringCatalog: offeringCatalog)
                entryVariants[category.rawValue] = .init(choices: browse, issue: browse.isEmpty ? unavailable : nil)
                continue
            }
            allDiscoveryGroups.append(catalog.encoding)
            discoverBinding[category.catalogBindingKey] = .string(catalog.encoding)
            let discoveredSet = Set(catalog.discovered)
            let eligibility = (domain == .spirit || domain == .relic) ? catalog.eligibilityCatalog : nil
            let eligibleSet = Set(eligibility?.catalog ?? [])
            let eligibleUnlocked = Set(eligibility?.unlocked ?? [])
            if let eligibility, domain == .spirit || domain == .relic {
                allAvailGroups.append(eligibility.encodedCatalog)
                availBinding[category.eligibilityBindingKey] = .string(eligibility.encodedCatalog)
            }
            var firstIncomplete: String?
            let choices = catalog.catalog.map { id -> WorkbenchState.Choice in
                let entryID = "\(category.rawValue):\(id)"
                var translations = [String: String]()
                let term = catalog.terms[String(id)]
                for language in ["zh-CN", "en"] {
                    let resolved: String?
                    if domain == .tile, term == "BaoLing/Individual/\(id)/Name" {
                        resolved = BackendFiles.localizedTextIfPresent("demonicMahjong.tileCollection." + String(id), language)
                    } else if let term {
                        resolved = names[term]?[language]
                    } else {
                        resolved = nil
                    }
                    translations[language] = resolved ?? BackendFiles.localizedText("demonicMahjong.input.collectionID", language, [String(id)])
                }
                let isDiscovered = discoveredSet.contains(id)
                var detail: [WorkbenchState.Text] = domain == .tile ? tileDisambiguation(id) : []
                detail.append(.init(isDiscovered ? "demonicMahjong.choice.discovered" : "demonicMahjong.choice.undiscovered"))
                if eligibleSet.contains(id) {
                    let isPoolOpen = eligibleUnlocked.contains(id)
                    detail.append(.init(isPoolOpen ? "demonicMahjong.choice.poolUnlocked" : "demonicMahjong.choice.poolLocked"))
                    if writable { availAllowed.append(entryID) }
                    if firstIncomplete == nil && (!isDiscovered || !isPoolOpen) { firstIncomplete = entryID }
                } else {
                    availActions[entryID] = .init(hidden: true)
                    if firstIncomplete == nil && !isDiscovered { firstIncomplete = entryID }
                }
                if writable { discoverAllowed.append(entryID) }
                return DemonicMahjongInventory.catalogChoice(id: entryID, names: translations, detail: detail)
            }
            let selected = firstIncomplete ?? choices.first?.id
            entryVariants[category.rawValue] = .init(selected: selected.map { .string($0) }, choices: choices)
            _ = owner
        }

        // Pattern category
        if let _ = currentOwner, let patterns, patterns.consistent {
            discoverBinding[CollectionCategory.pattern.catalogBindingKey] = .string(patterns.encodedCatalog)
            let unlockedSet = Set(patterns.unlocked)
            var firstLocked: String?
            let choices = patterns.catalog.map { id -> WorkbenchState.Choice in
                let entryID = "pattern:\(id)"
                let isUnlocked = unlockedSet.contains(id)
                var detail = patternDisambiguation(id)
                detail.append(.init(isUnlocked ? "demonicMahjong.choice.unlocked" : "demonicMahjong.choice.locked"))
                if firstLocked == nil && !isUnlocked { firstLocked = entryID }
                if writable { discoverAllowed.append(entryID) }
                discoverActions[entryID] = .init(button: .init("demonicMahjong.button.unlockCollectionEntry.pattern"))
                availActions[entryID] = .init(hidden: true)
                return .init(id: entryID, names: patternNames(id), detail: detail)
            }
            let selected = firstLocked ?? choices.first?.id
            entryVariants[CollectionCategory.pattern.rawValue] = .init(selected: selected.map { .string($0) }, choices: choices)
            let patternBulkBinding: BackendFields? = writable ? currentOwner.map {
                ["profileOwner": .string($0), "patternCatalog": .string(patterns.encodedCatalog)]
            } : nil
            state.controls["unlockAllPatterns"] = .init(issue: patternBulkBinding == nil ? unavailable : nil, binding: patternBulkBinding)
        } else {
            let browse = state.connected ? [] : browseCollection(.pattern, names: names, relicTerms: relicTerms, offeringCatalog: offeringCatalog)
            entryVariants[CollectionCategory.pattern.rawValue] = .init(choices: browse, issue: browse.isEmpty ? unavailable : nil)
            state.controls["unlockAllPatterns"] = .init(issue: unavailable)
        }

        let bulkDiscovery: BackendFields? = writable && allDiscoveryGroups.count == DemonicMahjongCollectionDiscovery.Domain.allCases.count
            ? currentOwner.map { ["profileOwner": .string($0), "collectionCatalog": .string(allDiscoveryGroups.joined(separator: ";"))] }
            : nil
        state.controls["unlockAllCollections"] = .init(issue: bulkDiscovery == nil ? unavailable : nil, binding: bulkDiscovery)

        let bulkAvail: BackendFields? = writable && allAvailGroups.count == DemonicMahjongEligibility.Domain.allCases.count
            ? currentOwner.map { ["profileOwner": .string($0), "eligibilityCatalog": .string(allAvailGroups.joined(separator: ";"))] }
            : nil
        state.controls["unlockAllAvailability"] = .init(issue: bulkAvail == nil ? unavailable : nil, binding: bulkAvail)

        let hasLiveDiscovery = discoverBinding.count > 1
        let hasLiveAvail = availBinding.count > 1
        state.controls["collectionCategory"] = .init(
            choices: categoryChoices,
            selected: .string(CollectionCategory.spirit.rawValue),
            selectionOwner: hasLiveDiscovery ? discoverBinding : nil
        )
        state.controls["collectionEntry"] = .init(variants: entryVariants)
        state.controls["unlockCollectionEntry"] = .init(
            issue: writable && hasLiveDiscovery ? nil : unavailable,
            binding: writable && hasLiveDiscovery ? discoverBinding : nil,
            allowedSubjects: discoverAllowed,
            subjectActions: discoverActions.isEmpty ? nil : discoverActions
        )
        state.controls["unlockCollectionAvailability"] = .init(
            issue: writable && hasLiveAvail ? nil : unavailable,
            binding: writable && hasLiveAvail ? availBinding : nil,
            allowedSubjects: availAllowed,
            subjectActions: availActions.isEmpty ? nil : availActions
        )
    }
}
