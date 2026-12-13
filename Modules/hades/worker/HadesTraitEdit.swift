import CoreFoundation
import Foundation

/// Resolve the selected group by the resident's physical identity. Names are
/// not unique, and an edit can replace every member of the selected group.
struct HadesTraitEdit {
    typealias Row = [String: Any]
    private typealias Index = [Data: Row]
    let values: Row
    let noOpOwner: String?
    private let matches: (Index) -> Bool

    private static func index(_ raw: Any?) -> Index? {
        guard let rows = raw as? [Row] else { return nil }
        var result = Index()
        for row in rows {
            guard let id = row["instanceId"] as? String, !id.isEmpty,
                  let name = row["name"] as? String, !name.isEmpty,
                  result.updateValue(row, forKey: Data(id.utf8)) == nil else { return nil }
        }
        return result
    }

    func confirmed(_ observation: HadesColdConnect.Observation) -> Bool {
        guard let rows = Self.index(observation.fields["traits"]) else { return false }
        return matches(rows)
    }

    init(_ action: SelectedWorkerCommand, params: Row, previous: HadesColdConnect.Observation, catalog: HadesCatalog) throws {
        let invalid = WorkerFailure("invalid_value", "hades.error.invalidValue")
        let unsupported = WorkerFailure("runtime_not_ready", "hades.error.unsupportedTrait")
        guard let id = params["instanceId"] as? String, !id.isEmpty else { throw invalid }
        let key = Data(id.utf8)
        guard let before = Self.index(previous.fields["traits"]), let selected = before[key],
              let name = selected["name"] as? String else {
            throw WorkerFailure("runtime_not_ready", "hades.error.staleTrait")
        }
        func allowed(_ field: String) -> Bool {
            guard let flag = selected[field] as? NSNumber, CFGetTypeID(flag) == CFBooleanGetTypeID() else { return false }
            return flag.boolValue
        }
        let selectedKind = catalog.traitEntry(name)?["kind"] as? String
        let equipment = selectedKind == "keepsake" || selectedKind == "companion"
        let blessing = selected["curse"] as? String == name ? selected["blessing"] as? String : nil
        func sameSlot(_ row: Row) -> Bool {
            guard let otherName = row["name"] as? String else { return false }
            return otherName == name || (equipment && catalog.traitEntry(otherName)?["kind"] as? String == selectedKind)
        }
        func samePair(_ row: Row) -> Bool {
            guard let blessing else { return false }
            return row["name"] as? String == blessing || row["curse"] as? String == name ||
                row["blessing"] as? String == blessing
        }
        // Reject new siblings and keep existing copies of the same pair.
        // Update may replace one physical owner; expiration may grant one blessing.
        func scoped(_ after: Index, replacement: Bool = false, expiring: Bool = false) -> Bool {
            var fresh = 0
            for (other, old) in before where other != key && (sameSlot(old) || samePair(old)) {
                guard let row = after[other], NSDictionary(dictionary: old).isEqual(NSDictionary(dictionary: row))
                else { return false }
            }
            for (other, row) in after where other != key && (sameSlot(row) || samePair(row)) {
                if let old = before[other] {
                    guard sameSlot(old) || samePair(old) else { return false }
                    continue
                }
                if replacement {
                    guard row["name"] as? String == name else { return false }
                } else {
                    guard expiring, let blessing, row["name"] as? String == blessing,
                          row["blessing"] as? String == blessing, row["curse"] as? String == name else { return false }
                }
                fresh += 1
            }
            return fresh == (replacement || (expiring && blessing != nil) ? 1 : 0)
        }
        func removed(_ after: Index, expiring: Bool) -> Bool {
            guard after[key] == nil else { return false }
            if selected["curse"] as? String == name && blessing?.isEmpty != false { return false }
            return scoped(after, expiring: expiring)
        }
        var input: Row = ["instanceId": id]
        var canKeepOwner = false
        switch action {
        case .updateTrait:
            guard let rarity = params["rarity"] as? String,
                  ["Common", "Rare", "Epic", "Heroic", "Legendary"].contains(rarity),
                  let level = try? HadesPreferences.number(params["level"], 1...100, integral: true) else { throw invalid }
            guard allowed("canEdit") else { throw unsupported }
            input["rarity"] = rarity
            input["level"] = Int(level)
            let noOp = equipment && level == 1 &&
                selected["rarity"] as? String == rarity && (try? HadesPreferences.number(selected["level"], 1...1)) != nil
            canKeepOwner = noOp
            matches = { after in
                guard scoped(after, replacement: after[key] == nil) else { return false }
                if let same = after[key] {
                    return noOp && NSDictionary(dictionary: selected).isEqual(NSDictionary(dictionary: same))
                }
                let replacements = after.filter { before[$0.key] == nil && $0.value["name"] as? String == name }
                guard replacements.count == 1, let row = replacements.first?.value else { return false }
                return row["rarity"] as? String == rarity &&
                    (try? HadesPreferences.number(row["level"], level...level)) != nil
            }
        case .removeTrait, .expireTrait:
            let expire = action == .expireTrait
            guard allowed("canRemove"), !expire || allowed("canExpire") else { throw unsupported }
            matches = { removed($0, expiring: expire) }
        case .setTraitUses:
            guard let uses = try? HadesPreferences.number(params["uses"], 0...1000, integral: true) else { throw invalid }
            guard allowed("canSetUses") else { throw WorkerFailure("runtime_not_ready", "hades.error.invalidValue") }
            input["uses"] = Int(uses)
            matches = { after in
                // Only the resident knows whether the counter is Uses or
                // RemainingUses. Zero can either leave the row or expire it.
                if uses == 0 && allowed("canExpire") && allowed("canRemove") && (after[key] == nil || blessing != nil) {
                    return removed(after, expiring: true)
                }
                return scoped(after) && after[key]?["name"] as? String == name &&
                    (try? HadesPreferences.number(after[key]?["remainingUses"], uses...uses)) != nil
            }
        case .refreshTrait:
            guard allowed("canRefresh"),
                  let limit = try? HadesPreferences.number(selected["cooldownLimit"], 0...Double.greatestFiniteMagnitude)
            else { throw unsupported }
            matches = { after in
                guard scoped(after), let row = after[key], row["name"] as? String == name else { return false }
                return (try? HadesPreferences.number(row["cooldownLimit"], limit...limit)) != nil &&
                    (try? HadesPreferences.number(row["cooldown"], limit...limit)) != nil
            }
        default: throw invalid
        }
        values = input
        noOpOwner = canKeepOwner ? id : nil
    }
}
