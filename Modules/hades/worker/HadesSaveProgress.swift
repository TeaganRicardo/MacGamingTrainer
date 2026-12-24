import Foundation

/// Permanent collection, prophecy and companion progress without editing
/// the active hero or replaying native events.
struct HadesSaveProgress {
    enum Kind: String, CaseIterable {
        case trait = "traitTaken"
        case status = "prophecyStatus"
        case viewed = "prophecyViewed"
        case companion = "companionLevel"

        var field: HadesCatalogKey {
            switch self {
            case .trait: "TraitsTaken"
            case .status: "QuestStatus"
            case .viewed: "QuestsViewed"
            case .companion: "AssistUnlocks"
            }
        }
        var domain: String {
            switch self {
            case .trait: "progression"
            case .status, .viewed: "narrative"
            case .companion: "equipment"
            }
        }
        var missing: HadesLuaValue {
            switch self {
            case .trait, .viewed: .boolean(false)
            case .status: .none
            case .companion: .number(bits: Double(1).bitPattern)
            }
        }
    }

    static let invalid = SaveFailure("save_editor_invalid", "hades.saveEditor.error.invalidTypedValue",
                                      "Expected a known prophecy status, boolean flag or native companion level.")
    static func owns(_ id: String) -> Bool { Kind.allCases.contains { id.hasPrefix($0.rawValue + ":") } }
    private static let statuses: [(HadesLuaValue, String, String)] = [
        (.none, BackendFiles.localizedText("hades.worker.saveProgress.not.recorded", "en"), BackendFiles.localizedText("hades.worker.saveProgress.not.recorded", "zh-CN")), (.string(Data("Unlocked".utf8)), BackendFiles.localizedText("hades.worker.saveProgress.unlocked", "en"), BackendFiles.localizedText("hades.worker.saveProgress.unlocked", "zh-CN")),
        (.string(Data("Complete".utf8)), BackendFiles.localizedText("hades.worker.saveProgress.complete", "en"), BackendFiles.localizedText("hades.worker.saveProgress.complete", "zh-CN")), (.string(Data("CashedOut".utf8)), BackendFiles.localizedText("hades.worker.saveProgress.claimed", "en"), BackendFiles.localizedText("hades.worker.saveProgress.claimed", "zh-CN")),
    ]

    let kind: Kind
    let key: String
    let value: HadesLuaValue
    var id: String { kind.rawValue + ":" + key }
    var path: [HadesCatalogKey] { ["GameState", kind.field, .text(Data(key.utf8))] }

    private static func index(_ name: String, in field: Set<String>) -> Bool {
        guard let i = field.firstIndex(of: name) else { return false }
        return field[i].utf8.elementsEqual(name.utf8)
    }

    static func fields(_ file: HadesSaveDocument, catalog: HadesSaveCatalog, domain: String = "all",
                       includeMissing: Bool, ids: Set<String>? = nil) -> [Self] {
        guard let game = file.values[0].child("GameState", missing: .none),
              case .table = game else { return [] }
        var result = [Self]()
        for kind in Kind.allCases where domain == "all" || kind.domain == domain {
            // AssistUnlocks is initialized by the native game. A save with
            // that owner absent has no companion rank table to present.
            let missing: HadesLuaValue = kind == .companion ? .none : .table(arrayCount: 0, entries: [])
            guard case .table(_, let entries) = game.child(kind.field, missing: missing) else { continue }
            let known: Set<String>
            switch kind {
            case .trait: known = catalog.nativeIds.traits
            case .status, .viewed: known = catalog.nativeIds.quests
            case .companion: known = catalog.nativeIds.companions
            }
            let prefix = kind.rawValue + ":"
            var observed = [Data: HadesLuaValue](), seen = Set<Data>()
            for (key, value) in entries {
                guard case .string(let bytes) = key else { continue }
                observed[bytes] = seen.insert(bytes).inserted ? value : nil
            }
            let names: [String]
            if let ids {
                names = ids.filter { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) }
            } else if includeMissing {
                names = Array(known)
            } else {
                names = observed.keys.compactMap { String(validating: $0, as: UTF8.self) }
            }
            for name in names.sorted() {
                let bytes = Data(name.utf8)
                guard index(name, in: known), catalog.names[name] != nil, !catalog.nativeIds.diagnostics.contains(name),
                      !seen.contains(bytes) || observed[bytes] != nil else { continue }
                let raw = observed[bytes] ?? .none
                if !includeMissing, case .none = raw { continue }
                let value: HadesLuaValue
                if case .none = raw { value = kind.missing }
                else if kind == .companion {
                    guard let upgrades = rank(raw, in: 0...4) else { continue }
                    value = .number(bits: Double(upgrades + 1).bitPattern)
                } else { value = raw }
                let field = Self(kind: kind, key: name, value: value)
                do { _ = try field.mutation(field.value) } catch { continue }
                result.append(field)
            }
        }
        return result
    }

    private static func rank(_ value: HadesLuaValue, in levels: ClosedRange<Int>) -> Int? {
        guard case .number(let bits) = value,
              let number = Int(exactly: Double(bitPattern: bits)), levels.contains(number) else { return nil }
        return number
    }

    /// An unset flag or the native base companion level removes the entry.
    func mutation(_ proposed: HadesLuaValue) throws -> HadesLuaValue? {
        switch (kind, proposed) {
        case (.status, .none), (.trait, .boolean(false)), (.viewed, .boolean(false)): return nil
        case (.status, .string) where Self.statuses.contains(where: { $0.0.same(proposed) }): return proposed
        case (.trait, .boolean(true)), (.viewed, .boolean(true)): return proposed
        case (.companion, .number):
            guard let level = Self.rank(proposed, in: 1...5) else { break }
            return level == 1 ? nil : .number(bits: Double(level - 1).bitPattern)
        default: break
        }
        throw Self.invalid
    }

    func row(_ catalog: HadesSaveCatalog, _ language: String) -> SaveObject {
        let names = catalog.names[key]!, zh = language == "zh-CN", title = names[language]!
        if kind == .companion {
            return [
                "id": id, "domain": kind.domain, "name": BackendFiles.localizedText("hades.worker.saveProgress.level", zh ? "zh-CN" : "en"), "englishName": BackendFiles.localizedText("hades.worker.saveProgress.level", "en"),
                "owner": title, "ownerId": id, "group": BackendFiles.localizedText("hades.worker.saveProgress.companions", zh ? "zh-CN" : "en"), "groupId": id,
                "valueType": value.kind, "displayValue": value.display, "value": value.typed,
                "editable": true, "operations": ["set"], "hasChildren": false,
                "choices": (1...5).map { ["name": String($0), "value": HadesLuaValue.number(bits: Double($0).bitPattern).typed] as SaveObject },
                "warning": BackendFiles.localizedText("hades.worker.saveProgress.changes.the.saved.companion.level.without.unlocking.equipping.or", zh ? "zh-CN" : "en"),
            ]
        }
        let quest = kind != .trait
        let label = kind == .status ? (BackendFiles.localizedText("hades.worker.saveProgress.status", zh ? "zh-CN" : "en")) : (BackendFiles.localizedText("hades.worker.saveProgress.viewed", zh ? "zh-CN" : "en"))
        let ownerID = quest ? "prophecy:" + key : id
        let english = BackendFiles.localizedText(kind == .status ? "hades.worker.saveProgress.status" : "hades.worker.saveProgress.viewed", "en")
        let group = quest ? (BackendFiles.localizedText("hades.worker.saveProgress.fated.list", zh ? "zh-CN" : "en")) : (BackendFiles.localizedText("hades.worker.saveProgress.boon.collection", zh ? "zh-CN" : "en"))
        let warning = quest
            ? (BackendFiles.localizedText("hades.worker.saveProgress.updates.the.saved.quest.record.only.does.not.grant.a.reward.or.e", zh ? "zh-CN" : "en"))
            : (BackendFiles.localizedText("hades.worker.saveProgress.updates.whether.this.boon.has.been.collected.does.not.equip.it.o", zh ? "zh-CN" : "en"))
        var row: SaveObject = [
            "id": id, "domain": kind.domain, "name": quest ? label : title, "englishName": quest ? english : names["en"]!,
            "owner": title, "ownerId": ownerID, "group": group, "groupId": ownerID,
            "valueType": value.kind, "displayValue": value.display, "value": value.typed,
            "editable": true, "operations": ["set"], "hasChildren": false, "warning": warning,
        ]
        if kind == .status {
            row["choices"] = Self.statuses.map { ["name": zh ? $0.2 : $0.1, "value": $0.0.typed] as SaveObject }
            if let status = Self.statuses.first(where: { $0.0.same(value) }) { row["displayValue"] = zh ? status.2 : status.1 }
        }
        return row
    }
}
