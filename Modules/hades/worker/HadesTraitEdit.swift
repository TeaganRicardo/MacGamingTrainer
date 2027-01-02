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

    /// Extract the presentation successor from an already confirmed update
    /// receipt. The retired members and all previous groups cannot be
    /// mistaken for the replacement, even when several choices share a name.
    static func confirmedReplacement(of selected: String, previous: HadesColdConnect.Observation,
                                     current: HadesColdConnect.Observation) -> HadesPackTraitCatalog.Replacement? {
        let key = Data(selected.utf8)
        guard previous.ready, current.ready, previous.pid == current.pid,
              previous.heroID.utf8.elementsEqual(current.heroID.utf8),
              let before = index(previous.fields["traits"]), let after = index(current.fields["traits"]),
              let name = before[key]?["name"] as? String, after[key] == nil,
              let oldMembers = membership(before), let retired = oldMembers[key],
              let newMembers = membership(after),
              newMembers.values.allSatisfy({ $0.isDisjoint(with: retired) }) else { return nil }
        let replacements = after.filter { id, row in
            before[id] == nil && (row["name"] as? String)?.utf8.elementsEqual(name.utf8) == true
        }
        guard replacements.count == 1, let (id, row) = replacements.first,
              let members = newMembers[id], oldMembers.values.allSatisfy({ $0.isDisjoint(with: members) }),
              let successor = row["instanceId"] as? String else { return nil }
        return .init(previous: selected, successor: successor)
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
            var fresh: Data?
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
                guard fresh == nil else { return false }
                fresh = other
            }
            guard replacement || (expiring && blessing != nil) else { return fresh == nil }
            // Unlike an additive stack, an edit rebuilds every member. An
            // expiring curse also grants a new blessing, not a renamed owner.
            guard let fresh, let prior = Self.membership(before), let retired = prior[key],
                  let current = Self.membership(after), let granted = current[fresh],
                  replacement || granted.count == 1 else { return false }
            return prior.values.allSatisfy { $0.isDisjoint(with: granted) } &&
                current.values.allSatisfy { $0.isDisjoint(with: retired) }
        }
        func removed(_ after: Index, expiring: Bool) -> Bool {
            guard after[key] == nil else { return false }
            if selected["curse"] as? String == name && blessing?.isEmpty != false { return false }
            return scoped(after, expiring: expiring)
        }
        var input: Row = ["instanceId": id]
        switch action {
        case .updateTrait:
            guard let rarity = params["rarity"] as? String,
                  ["Common", "Rare", "Epic", "Heroic", "Legendary"].contains(rarity),
                  let level = try? HadesPreferences.number(params["level"], 1...100, integral: true) else { throw invalid }
            guard allowed("canEdit") else { throw unsupported }
            input["rarity"] = rarity
            input["level"] = Int(level)
            if equipment, let kind = selectedKind {
                guard level == 1 else { throw WorkerFailure("runtime_not_ready", "hades.error.invalidValue") }
                values = input
                (noOpOwner, matches) = try Self.equipment(before, kind: kind, name: name, rarity: rarity, catalog: catalog)
                return
            }
            matches = { after in
                guard after[key] == nil, scoped(after, replacement: true) else { return false }
                let replacements = after.filter { before[$0.key] == nil && $0.value["name"] as? String == name }
                guard replacements.count == 1, let row = replacements.first?.value else { return false }
                // addTraits preserves the active blessing's original pair.
                for field in ["curse", "blessing"] where selected[field] != nil || row[field] != nil {
                    guard let expected = selected[field] as? String, row[field] as? String == expected else { return false }
                }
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
        noOpOwner = nil
    }
}

extension HadesTraitEdit {
    /// The resident's traitGroups IDs encode the physical members, not just
    /// a display row. No member can belong to two groups in one observation.
    private static func membership(_ rows: Index) -> [Data: Set<UInt64>]? {
        var groups = [Data: Set<UInt64>]()
        var seen = Set<UInt64>()
        for (key, row) in rows {
            guard let name = row["name"] as? String, let id = row["instanceId"] as? String else { return nil }
            let prefix = "trait:" + name + ":"
            guard id.hasPrefix(prefix) else { return nil }
            var members = Set<UInt64>()
            for token in id.dropFirst(prefix.count).split(separator: ",", omittingEmptySubsequences: false) {
                guard let number = UInt64(token), number > 0, String(number) == token,
                      seen.insert(number).inserted else { return nil }
                members.insert(number)
            }
            let level = Double(members.count)
            guard !members.isEmpty, (try? HadesPreferences.number(row["level"], level...level)) != nil else { return nil }
            groups[key] = members
        }
        return groups
    }

    /// Selection and rank changes both re-equip through a fresh physical
    /// instance. The other slots must still belong to their previous owners.
    private static func equipment(_ before: Index, kind: String, name: String, rarity: String,
                                  catalog: HadesCatalog) throws -> (String?, (Index) -> Bool) {
        func slots(_ rows: Index, _ kinds: [String]) -> Index {
            rows.filter { _, row in
                guard let id = row["name"] as? String, let slot = catalog.traitEntry(id)?["kind"] as? String else { return false }
                return kinds.contains(slot)
            }
        }
        let others = ["keepsake", "companion"].filter { $0 != kind }
        let previous = slots(before, [kind])
        let sibling = slots(before, others)
        // Aspect changes rebuild weapon effects, not the acquired upgrades.
        // Temporary benefits and active Chaos curses may expire naturally.
        let upgrades = kind == "aspect" ? slots(before, ["boon", "hammer", "chaos"]) : [:]
        guard previous.count <= 1, sibling.count <= others.count, let groups = membership(before),
              previous.keys.allSatisfy({ groups[$0]?.count == 1 }), sibling.keys.allSatisfy({ groups[$0]?.count == 1 }) else {
            throw WorkerFailure("runtime_not_ready", "hades.error.unsupportedTrait")
        }
        let live = Set(groups.values.joined())
        let noOp = previous.values.first {
            $0["name"] as? String == name && $0["rarity"] as? String == rarity
        }?["instanceId"] as? String
        return (noOp, { after in
            let selected = slots(after, [kind])
            let preserved = slots(after, others)
            guard selected.count == 1, let (id, item) = selected.first,
                  item["name"] as? String == name, item["rarity"] as? String == rarity,
                  let current = membership(after), let members = current[id], members.count == 1,
                  preserved.keys == sibling.keys else { return false }
            // The ID already binds the name and member list. Cooldowns and
            // counters in the other slots may advance while a grant yields.
            for (key, row) in sibling {
                guard let rank = row["rarity"] as? String, preserved[key]?["rarity"] as? String == rank else { return false }
            }
            // Keep the original physical upgrade groups and their member ranks,
            // but allow their live counters/cooldowns to advance in combat.
            for (key, row) in upgrades {
                let commonOnly = catalog.traitEntry(row["name"] as! String)?["rarities"] as? [String] == ["Common"]
                guard let retained = after[key], let originalMembers = groups[key], current[key] == originalMembers,
                      let originalRanks = ranks(row, originalMembers, commonOnly: commonOnly),
                      ranks(retained, originalMembers, commonOnly: commonOnly) == originalRanks else { return false }
            }
            // The deferred reader requires an unstarted, unchanged observation
            // for a no-op and forbids retaining this ID after mutation starts.
            if let noOp, id == Data(noOp.utf8) { return true }
            guard members.isDisjoint(with: live) else { return false }
            if let old = previous.keys.first, let retired = groups[old] {
                return current.values.allSatisfy { $0.isDisjoint(with: retired) }
            }
            return true
        })
    }

    /// The first explicit rarity is for display. Bind every stacked member to
    /// its observed rank, including level-only copies with no explicit rank.
    private static func ranks(_ row: Row, _ members: Set<UInt64>, commonOnly: Bool) -> [String: String]? {
        guard let display = row["rarity"] as? String, !display.isEmpty else { return nil }
        if members.count == 1, let id = members.first {
            guard row["memberRarities"] == nil, row["rarityOwner"] == nil else { return nil }
            return [String(id): display]
        }
        guard let ranks = row["memberRarities"] as? [String: String],
              Set(ranks.keys) == Set(members.map(String.init)) else { return nil }
        let explicit = Set(ranks.values).subtracting([""])
        // Traits with no native rarity levels always display as Common.
        if explicit.isEmpty, commonOnly, display == "Common", row["rarityOwner"] == nil {
            return ranks.mapValues { _ in display }
        }
        guard let owner = row["rarityOwner"] as? String, ranks[owner] == display else { return nil }
        if explicit.count > 1 {
            guard row["limitation"] as? String == "duplicateName" else { return nil }
            for key in ["canEdit", "canRemove", "canExpire", "canRefresh", "canSetUses"] {
                guard let flag = row[key] as? NSNumber, CFGetTypeID(flag) == CFBooleanGetTypeID(),
                      !flag.boolValue else { return nil }
            }
        }
        return ranks
    }

    /// A grant has no selected group. Compare the affected groups to the
    /// previous observation instead of accepting any row with the right name.
    init(grant action: SelectedWorkerCommand, params: Row, previous: HadesColdConnect.Observation,
         catalog: HadesCatalog) throws {
        let invalid = WorkerFailure("invalid_value", "hades.error.invalidValue")
        let pair = action == .addChaosPair
        let aspect = action == .applyAspect
        guard action == .addTrait || pair || aspect,
              let name = params[pair ? "blessing" : "trait"] as? String, let entry = catalog.traitEntry(name),
              let kind = entry["kind"] as? String, (kind == "aspect") == aspect, entry["acquirable"] as? Bool != false,
              let rarity = params["rarity"] as? String, (entry["rarities"] as? [String])?.contains(rarity) == true,
              let count = aspect ? 1 : try? HadesPreferences.number(params[pair ? "encounters" : "level"], 1...100, integral: true)
        else { throw invalid }
        guard let before = Self.index(previous.fields["traits"]) else {
            throw WorkerFailure("runtime_not_ready", "hades.error.runtimeNotReady")
        }
        func same(_ row: Row, _ other: Row?) -> Bool {
            guard let other else { return false }
            return NSDictionary(dictionary: row).isEqual(NSDictionary(dictionary: other))
        }
        if !pair && (kind == "keepsake" || kind == "companion" || aspect) {
            guard count == 1 else { throw invalid }
            values = aspect ? ["trait": name, "rarity": rarity] : ["trait": name, "rarity": rarity, "level": 1]
            (noOpOwner, matches) = try Self.equipment(before, kind: kind, name: name, rarity: rarity, catalog: catalog)
            return
        }
        guard let priorGroups = Self.membership(before) else {
            throw WorkerFailure("runtime_not_ready", "hades.error.runtimeNotReady")
        }
        let live = Set(priorGroups.values.joined())
        if pair {
            guard kind == "chaos", let curse = params["curse"] as? String,
                  catalog.traitEntry(curse)?["kind"] as? String == "curse" else { throw invalid }
            values = ["blessing": name, "curse": curse, "rarity": rarity, "encounters": Int(count)]
            noOpOwner = nil
            func related(_ row: Row) -> Bool {
                row["name"] as? String == curse || row["name"] as? String == name ||
                    row["curse"] as? String == curse || row["blessing"] as? String == name
            }
            matches = { after in
                guard before.allSatisfy({ !related($0.value) || same($0.value, after[$0.key]) }) else { return false }
                let added = after.filter { related($0.value) && !same($0.value, before[$0.key]) }
                guard added.count == 1, let (id, row) = added.first, before[id] == nil,
                      let members = Self.membership(after)?[id], members.isDisjoint(with: live),
                      let expiry = row["canExpire"] as? NSNumber, CFGetTypeID(expiry) == CFBooleanGetTypeID(),
                      expiry.boolValue else { return false }
                // The resident exposes the curse now. Rarity belongs to the
                // deferred blessing and cannot be inferred from the curse.
                return row["name"] as? String == curse && row["curse"] as? String == curse &&
                    row["blessing"] as? String == name &&
                    (try? HadesPreferences.number(row["level"], 1...1)) != nil &&
                    (try? HadesPreferences.number(row["remainingUses"], count...count)) != nil
            }
            return
        }
        guard count == 1 || entry["supportsLevel"] as? Bool == true else { throw invalid }
        values = ["trait": name, "rarity": rarity, "level": Int(count)]
        let commonOnly = entry["rarities"] as? [String] == ["Common"]
        let prior = before.filter { $0.value["name"] as? String == name }
        noOpOwner = nil
        matches = { after in
            let current = after.filter { $0.value["name"] as? String == name }
            let fresh = current.filter { before[$0.key] == nil }
            guard fresh.count == 1, let (id, item) = fresh.first,
                  item["curse"] == nil, item["blessing"] == nil,
                  let members = Self.membership(after)?[id],
                  let ranks = Self.ranks(item, members, commonOnly: commonOnly),
                  current.allSatisfy({ before[$0.key] == nil || same($0.value, prior[$0.key]) }) else { return false }
            let retired = prior.filter { current[$0.key] == nil }
            let retained = members.intersection(live)
            // A new group cannot reuse any live member. A grown stack can
            // inherit exactly one retired group, never a surviving sibling.
            let added = members.subtracting(retained)
            guard added.count == Int(count) else { return false }
            // addTraits processes a single ranked member, then level-only copies.
            let observed = added.compactMap { ranks[String($0)] }.filter { !$0.isEmpty }
            guard observed == [rarity] else { return false }
            guard let (oldID, old) = retired.first else { return retained.isEmpty }
            guard retired.count == 1, after[oldID] == nil, priorGroups[oldID] == retained,
                  old["curse"] == nil, old["blessing"] == nil,
                  let priorRanks = Self.ranks(old, retained, commonOnly: commonOnly) else { return false }
            return priorRanks.allSatisfy { ranks[$0.key] == $0.value }
        }
    }
}
