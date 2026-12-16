import Foundation

/// Permanent collection and prophecy progress. Neither edits the active
/// hero nor replays acquisition, dialogue, or an explicit reward claim.
struct HadesSaveProgress {
    enum Kind: String, CaseIterable {
        case trait = "traitTaken"
        case status = "prophecyStatus"
        case viewed = "prophecyViewed"

        var field: HadesCatalogKey {
            switch self {
            case .trait: "TraitsTaken"
            case .status: "QuestStatus"
            case .viewed: "QuestsViewed"
            }
        }
        var domain: String { self == .trait ? "progression" : "narrative" }
        var missing: HadesLuaValue {
            switch self {
            case .trait: .number(bits: 0)
            case .status: .none
            case .viewed: .boolean(false)
            }
        }
    }

    static let invalid = SaveFailure("save_editor_invalid", "hades.saveEditor.error.invalidTypedValue",
                                      "Expected a known prophecy status, viewed flag or exact nonnegative collection count.")
    static func owns(_ id: String) -> Bool { Kind.allCases.contains { id.hasPrefix($0.rawValue + ":") } }
    private static let maxCount = 9_007_199_254_740_991
    private static let statuses: [(HadesLuaValue, String, String)] = [
        (.none, "Not recorded", "未记录"), (.string(Data("Unlocked".utf8)), "Unlocked", "已解锁"),
        (.string(Data("Complete".utf8)), "Complete", "已完成"), (.string(Data("CashedOut".utf8)), "Claimed", "已领取"),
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
            guard case .table(_, let entries) = game.child(kind.field, missing: .table(arrayCount: 0, entries: [])) else {
                continue
            }
            let known = kind == .trait ? catalog.nativeIds.traits : catalog.nativeIds.quests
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
                let field = Self(kind: kind, key: name, value: raw.kind == "nil" ? kind.missing : raw)
                do { _ = try field.mutation(field.value) } catch { continue }
                result.append(field)
            }
        }
        return result
    }

    /// Nil means remove the actual table entry, not leave a serialized zero.
    func mutation(_ proposed: HadesLuaValue) throws -> HadesLuaValue? {
        switch (kind, proposed) {
        case (.status, .none), (.viewed, .boolean(false)): return nil
        case (.status, .string) where Self.statuses.contains(where: { $0.0.same(proposed) }): return proposed
        case (.viewed, .boolean(true)): return proposed
        case (.trait, .number(let bits)):
            guard let count = Int(exactly: Double(bitPattern: bits)), (0...Self.maxCount).contains(count) else { break }
            return count == 0 ? nil : proposed
        default: break
        }
        throw Self.invalid
    }

    func row(_ catalog: HadesSaveCatalog, _ language: String) -> SaveObject {
        let names = catalog.names[key]!, zh = language == "zh-CN", title = names[language]!
        let quest = kind != .trait
        let label = kind == .status ? (zh ? "进度" : "Status") : (zh ? "已查看" : "Viewed")
        let ownerID = quest ? "prophecy:" + key : id
        let english = kind == .status ? "Status" : "Viewed"
        let group = quest ? (zh ? "命运清单" : "Fated List") : (zh ? "祝福收集记录" : "Boon collection")
        let warning = quest
            ? (zh ? "只更新存档中的任务记录，不发放奖励或判定是否符合条件。" : "Updates the saved quest record only. Does not grant a reward or evaluate eligibility.")
            : (zh ? "修改累计选取记录，不装备祝福或修改当前挑战。" : "Updates the permanent acquisition count without equipping a boon or modifying the current run.")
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
