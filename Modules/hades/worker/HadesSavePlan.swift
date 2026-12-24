import Foundation

private typealias Lua = HadesLuaValue
private typealias Key = HadesCatalogKey
private let invalid = SaveFailure(
    "save_editor_invalid", "hades.saveEditor.error.invalidTypedValue", "Invalid typed Lua entry.")
private let overlap = SaveFailure(
    "save_editor_invalid", "hades.saveEditor.error.overlappingActions", "Overlapping edits.")

private extension HadesCatalogKey {
    func index(in entries: [Lua.Entry], last: Bool = false) throws -> Int? {
        var found: Int?
        for i in entries.indices where matches(entries[i].key) {
            if !last, found != nil { throw invalid }
            found = i
        }
        return found
    }
}

extension HadesLuaValue {
    static func tree(_ input: Any?, depth: Int = 0) throws -> Self {
        guard let node = input as? SaveObject, node["luaType"] as? String == "table" else {
            return try .typedScalar(input)
        }
        guard depth < 250, let rows = node["entries"] as? [SaveObject] else { throw invalid }
        let flat = node["encoding"] as? String == "pairs"
        guard flat ? rows.count.isMultiple(of: 2) : node["encoding"] == nil || node["encoding"] is NSNull else {
            throw invalid
        }
        let count = flat ? rows.count / 2 : rows.count
        guard let array = BackendFiles.integer(node["arraySize"] ?? 0), (0...count).contains(array),
            BackendFiles.integer(node["hashSize"] ?? (count - array)) == count - array
        else { throw invalid }
        var entries = [Entry]()
        for i in 0..<count {
            let key: Any
            let value: Any
            if flat {
                key = rows[i * 2]
                value = rows[i * 2 + 1]
            } else {
                guard rows[i].count == 2, let k = rows[i]["key"], let v = rows[i]["value"] else { throw invalid }
                key = k
                value = v
            }
            entries.append((try tree(key, depth: depth + 1), try tree(value, depth: depth + 1)))
        }
        return .table(arrayCount: array, entries: entries)
    }

    func same(_ other: Self) -> Bool {
        switch (self, other) {
        case (.none, .none): return true
        case (.boolean(let a), .boolean(let b)): return a == b
        case (.number(let a), .number(let b)): return a == b
        case (.string(let a), .string(let b)): return a == b
        case (.table(let a, let p), .table(let b, let q)):
            return a == b && p.count == q.count && zip(p, q).allSatisfy { $0.key.same($1.key) && $0.value.same($1.value) }
        default: return false
        }
    }

    /// Re-resolve after physical writes. A rename can expose a nil parent;
    /// fill it in place, preserving sibling order and rejecting ambiguity.
    fileprivate mutating func setCatalogValue(_ value: Self, at path: ArraySlice<Key>) throws {
        guard let key = path.first else { self = value; return }
        if case .none = self { self = .table(arrayCount: 0, entries: []) }
        guard case .table(let count, var entries) = self else { throw invalid }
        let index = try key.index(in: entries) ?? entries.count
        if index == entries.count { entries.append((key.lua, .none)) }
        try entries[index].value.setCatalogValue(value, at: path.dropFirst())
        self = .table(arrayCount: count, entries: entries)
    }

    fileprivate mutating func mutate(_ path: ArraySlice<Int>, _ op: Mutation) throws {
        if let token = path.first {
            guard case .table(let count, var entries) = self, entries.indices.contains(token / 2) else { throw invalid }
            let i = token / 2
            if path.count == 1, case .unset = op {
                entries.remove(at: i)
                self = .table(arrayCount: count - (i < count ? 1 : 0), entries: entries)
                return
            }
            if token.isMultiple(of: 2) {
                try entries[i].key.mutate(path.dropFirst(), op)
            } else {
                try entries[i].value.mutate(path.dropFirst(), op)
            }
            self = .table(arrayCount: count, entries: entries)
            return
        }
        switch op {
        case .unset: throw invalid
        case .set(let replacement): self = replacement
        case .append(let key, let value):
            guard case .table(let count, var entries) = self else { throw invalid }
            entries.append((key, value))
            self = .table(arrayCount: count, entries: entries)
        }
    }
}

private enum Mutation {
    case set(Lua)
    case unset
    case append(Lua, Lua)
    var display: String {
        switch self {
        case .set(let v): return v.display
        case .unset: return "∅"
        case .append(let key, let value): return "+ " + key.display + ": " + value.display
        }
    }
}

private struct Address: Equatable {
    let path: [Int]
    let missing: ArraySlice<Key>
    init(_ path: [Int], _ missing: ArraySlice<Key> = []) {
        self.path = path
        self.missing = missing
    }
    func overlaps(_ other: Self) -> Bool {
        // A virtual child under a missing key does not alias an existing sibling.
        if path == other.path { return missing.starts(with: other.missing) || other.missing.starts(with: missing) }
        // At equal physical depth, a concrete key owns its paired value's
        // absent children too. Choose the concrete path first, regardless of stage order.
        let first = path.count < other.path.count || path.count == other.path.count && missing.isEmpty
        let (l, r) = first ? (self, other) : (other, self)
        guard l.missing.isEmpty else { return false }
        if r.path.starts(with: l.path) { return true }
        let n = l.path.count - 1
        return n > 0 && r.path.starts(with: l.path.dropLast()) && l.path[n] / 2 == r.path[n] / 2
    }
}

private struct Write {
    let owner: Int
    let address: Address
    let op: Mutation
    let keys: [Key]?
    let changed: Bool
    var exclusive = false
}

private struct HadesSavePlan {
    let browser: HadesLuaBrowser
    var baseline: HadesSaveDocument { browser.document }
    var language: String { browser.language }

    static func locate(_ document: HadesSaveDocument, _ keys: [Key], last: Bool = false) throws -> (Lua, Address) {
        var current = document.values[0]
        var path = [0]
        for (offset, key) in keys.enumerated() {
            guard case .table(_, let entries) = current else {
                if last { return (.none, Address(path, keys[offset...])) }
                throw invalid
            }
            guard let i = try key.index(in: entries, last: last) else { return (.none, Address(path, keys[offset...])) }
            current = entries[i].value
            path.append(i * 2 + 1)
        }
        return (current, Address(path))
    }

    static func projectionOwner(before: [Int]?, after: [Int], writes: [Write]) -> Int? {
        // Undo physical removals in reverse to recover the original winner.
        // If untouched, attribute a newly exposed value to the prior owner.
        var original = after
        for write in writes.reversed() {
            guard case .unset = write.op else { continue }
            let path = write.address.path
            let depth = path.count - 1
            if depth > 0 && original.count > depth && original.starts(with: path.dropLast())
                && original[depth] / 2 >= path[depth] / 2
            {
                original[depth] += 2
            }
        }
        for source in [original, before].compactMap({ $0 }) {
            for write in writes {
                let path = write.address.path
                let depth = path.count - 1
                if source.count > depth && source.starts(with: path.dropLast())
                    && (source[depth] == path[depth] || depth > 0 && source[depth] - 1 == path[depth])
                {
                    return write.owner
                }
            }
        }
        return nil
    }

    func prepare(_ inputs: [SaveBatchInput], stagedSet: String?) throws -> (HadesSaveDocument, [SaveEditResult]) {
        var result = inputs.map { SaveEditResult(edit: $0.edit, after: nil, effects: []) }
        var work = [Write]()
        var selections = [HadesSaveAspects.Selection]()
        let catalog = try HadesSaveCatalog.shared.get()
        let progressIDs = Set(inputs.map(\.edit.id).filter(HadesSaveProgress.owns))
        let progress = Dictionary(uniqueKeysWithValues: HadesSaveProgress.fields(
            baseline, catalog: catalog, includeMissing: true, ids: progressIDs).map { ($0.id, $0) })
        var output = baseline
        var header = [String: UInt32]()
        // Several prophecies may award the same resource. Accumulate on the
        // pinned baseline, then materialize each counter once for overlap checks.
        var rewards = [String: (owner: Int, reward: HadesSaveReward, balance: Int, lifetime: Int)]()
        func luaCount(_ count: Int) -> Lua { .number(bits: Double(count).bitPattern) }
        for (n, input) in inputs.enumerated() {
            let intent = input.edit
            let id = intent.id
            let wire = intent.value
            let physical = id.hasPrefix("p:")
            let op: Mutation
            let pair = wire as? SaveObject
            switch intent.operation {
            case "set": op = .set(try Lua.tree(wire))
            case "unset": op = .unset
            case "append":
                guard pair?.count == 2, let k = pair?["key"], let v = pair?["value"] else { throw invalid }
                op = .append(try .tree(k), try .tree(v))
            default: throw invalid
            }
            var afterDisplay = op.display
            var effects = [SaveEditEffect]()
            let start = work.count
            func link(_ keys: [Key], _ value: Lua, _ linkedID: String? = nil, _ title: String = "",
                      exclusive: Bool = false) throws {
                let (before, address) = try Self.locate(baseline, keys)
                let changed = !before.same(value)
                work.append(Write(owner: n, address: address, op: .set(value), keys: keys, changed: changed, exclusive: exclusive))
                if let linkedID, changed {
                    effects.append(.init(id: linkedID, name: title, before: before.display, after: value.display))
                }
            }
            if physical {
                let node = try browser.resolve(id)
                if case .set(let value) = op, node.item.same(value) { continue }
                work.append(Write(owner: n, address: Address(node.tokens), op: op, keys: nil, changed: true))
            } else if id.hasPrefix(HadesSaveRecords.prefix) {
                let value: Lua
                switch op {
                case .set(let count): value = count
                case .unset: value = .number(bits: 0)
                case .append: throw invalid
                }
                let change = try HadesSaveRecords.change(id, value)
                if change.remove {
                    // Stored zero still passes Lua's presence checks. A missing key is already clear.
                    let (_, address) = try Self.locate(baseline, change.path)
                    guard address.missing.isEmpty else { continue }
                    work.append(Write(owner: n, address: address, op: .unset, keys: nil, changed: true))
                    afterDisplay = Mutation.unset.display
                } else {
                    try link(change.path, value)
                    if !work.last!.changed { work.removeLast(); continue }
                }
            } else if case .set(let after) = op {
                if id.hasPrefix("h:") {
                    if try browser.headerValue(id).same(after) { continue }
                    try browser.codec.edit(&output, entryID: id, operation: "set", value: wire)
                    if case .number(let bits) = after { header[id] = UInt32(Double(bitPattern: bits)) }
                } else {
                    if id.hasPrefix(HadesSaveReward.prefix) {
                        guard case .boolean(let grant) = after else { throw HadesSaveReward.invalid }
                        if !grant { continue }
                        let quest = String(id.dropFirst(HadesSaveReward.prefix.count))
                        guard let reward = try HadesSaveReward(quest: quest, file: baseline), !reward.claimed,
                              reward.id.utf8.elementsEqual(id.utf8) else { throw HadesSaveReward.invalid }
                        let total = rewards[reward.policy.resource] ?? (n, reward, reward.balance, reward.lifetime)
                        let amount = reward.policy.amount
                        guard max(total.balance, total.lifetime) <= HadesSaveReward.maximum - amount else {
                            throw HadesSaveReward.invalid
                        }
                        let balance = total.balance + amount, lifetime = total.lifetime + amount
                        let resource = browser.codec.catalog.resourceNames[Data(reward.policy.resource.utf8)]?[language]
                            ?? reward.policy.resource
                        let zh = language == "zh-CN"
                        try link(reward.statusPath, .string(Data("CashedOut".utf8)), "linked:questStatus:" + quest,
                                 BackendFiles.localizedText("hades.worker.savePlan.prophecy.progress", zh ? "zh-CN" : "en"), exclusive: true)
                        effects += [
                            .init(id: "linked:balance:" + reward.policy.resource, name: resource,
                                  before: String(total.balance), after: String(balance)),
                            .init(id: "linked:lifetime:" + reward.policy.resource,
                                  name: (BackendFiles.localizedText("hades.worker.savePlan.lifetime.gains", zh ? "zh-CN" : "en")) + resource,
                                  before: String(total.lifetime), after: String(lifetime)),
                        ]
                        rewards[reward.policy.resource] = (total.owner, total.reward, balance, lifetime)
                    } else if let field = progress[id] {
                        if let value = try field.mutation(after) { try link(field.path, value) }
                        else {
                            let (_, address) = try Self.locate(baseline, field.path)
                            guard address.missing.isEmpty else { continue }
                            work.append(Write(owner: n, address: address, op: .unset, keys: nil, changed: true))
                        }
                    } else if id.hasPrefix("resource:") {
                        guard case .number(let bits) = after else { throw invalid }
                        let number = Double(bitPattern: bits)
                        guard number >= 0, number <= 9_007_199_254_740_991, number.rounded() == number else {
                            throw invalid
                        }
                        try link(["GameState", "Resources", .text(Data(id.utf8.dropFirst(9)))], after)
                    } else if id.hasPrefix("mirror:") {
                        guard case .boolean = after, let i = Int(id.dropFirst(7)) else { throw invalid }
                        for talent in catalog.mirrorRows[i - 1] {
                            try link(
                                ["GameState", "MetaUpgradesUnlocked", .text(Data(talent.utf8))], after,
                                "linked:('GameState', 'MetaUpgradesUnlocked', '\(talent)')",
                                catalog.names[talent]![language]!)
                        }
                    } else {
                        let change = try HadesSaveAspects.Change(id, after, baseline)
                        let choice = change.choice
                        if change.isRank { try link(choice.rankPath, after) } else { selections.append(choice) }
                        if change.selects {
                            for field in choice.links(language) { try link(field.path, field.after, field.id, field.name) }
                        }
                    }
                    guard work[start...].contains(where: \.changed) else {
                        work.removeSubrange(start...)
                        continue
                    }
                }
            }
            result[n] = SaveEditResult(edit: intent, after: afterDisplay, effects: effects)
        }

        for resource in rewards.keys.sorted() {
            let total = rewards[resource]!
            for (keys, value) in [(total.reward.balancePath, total.balance), (total.reward.lifetimePath, total.lifetime)] {
                let (_, address) = try Self.locate(baseline, keys)
                work.append(Write(owner: total.owner, address: address, op: .set(luaCount(value)),
                                  keys: keys, changed: true, exclusive: true))
            }
        }

        // Check the entire linked footprint, including an unchanged half
        // of a pair. Equal aliases keep both receipts and write just once.
        var unique = [Write]()
        outer: for item in work {
            for prior in unique where prior.owner != item.owner && prior.address.overlaps(item.address) {
                if !item.exclusive, !prior.exclusive, item.address == prior.address, case .set(let a) = item.op, case .set(let b) = prior.op, a.same(b) {
                    continue outer
                }
                throw overlap
            }
            unique.append(item)
        }
        // Descending paths keep each original token valid until its write.
        // Resolve missing semantic fields only after all structural edits.
        let raw = unique.filter { $0.keys == nil }.sorted { $1.address.path.lexicographicallyPrecedes($0.address.path) }
        for write in raw {
            let tokens = write.address.path
            let root = tokens[0]
            if tokens.count == 1, case .unset = write.op {
                output.values.remove(at: root)
            } else {
                try output.values[root].mutate(tokens.dropFirst(), write.op)
            }
        }
        for write in unique where write.changed {
            guard let keys = write.keys, case .set(let value) = write.op else { continue }
            try output.values[0].setCatalogValue(value, at: keys[...])
        }
        for choice in selections { try choice.requireUnlock(in: output) }
        let caches: [([Key], String)] = [
            (["GameState", "CompletedRunsCache"], "h:completed_runs"),
            (["GameState", "AccumulatedMetaPointsCache"], "h:accumulated_meta_points"),
            (["GameState", "SpentShrinePointsCache"], "h:active_shrine_points"),
            (["GameState", "Flags", "HardMode"], "h:hard_mode"),
        ]
        for (keys, id) in caches {
            let (before, prior) = try Self.locate(baseline, keys, last: true)
            let (after, final) = try Self.locate(output, keys, last: true)
            guard !after.same(before) else { continue }
            let number: UInt32
            if id == "h:hard_mode" {
                guard case .boolean(let active) = after else { continue }
                number = active ? 1 : 0
            } else {
                guard case .number(let bits) = after, let amount = UInt32(exactly: Double(bitPattern: bits)),
                    amount <= Int32.max
                else { continue }
                number = amount
            }
            if let direct = header[id] {
                guard direct == number else {
                    throw SaveFailure("save_editor_invalid", "hades.saveEditor.error.headerConflict", "Header conflict.")
                }
                continue
            }
            let old = try browser.headerValue(id)
            let projected = Lua.number(bits: Double(number).bitPattern)
            guard !old.same(projected) else { continue }
            try output.setHeader(id, value: projected)
            // A duplicate parent with no cache can mask an untouched value.
            // Sync the header even when neither leaf has an action to credit.
            guard
                let owner = Self.projectionOwner(
                    before: prior.missing.isEmpty ? prior.path : nil, after: final.path, writes: raw)
            else { continue }
            let name = try browser.headerRow(id, catalog: catalog)["name"] as! String
            result[owner].effects.append(
                SaveEditEffect(id: id, name: name, before: old.display, after: projected.display))
        }
        // A displayed semantic default may not be stored. Validate its links
        // and conflicts first; only a plain reselection withdraws the intent.
        // Records and companion levels already compare physical presence.
        // A stored zero can show the same default as an absent entry and still be cleared.
        if let id = stagedSet, !id.hasPrefix("p:"), !id.hasPrefix("h:"), !id.hasPrefix(HadesSaveRecords.prefix),
           progress[id]?.kind != .companion,
            let index = inputs.firstIndex(where: { $0.edit.id.utf8.elementsEqual(id.utf8) }),
            let wire = inputs[index].edit.value as? NSDictionary, wire["encoding"] == nil,
            let displayed = inputs[index].row["value"] as? NSDictionary, wire.isEqual(displayed)
        {
            result[index] = SaveEditResult(edit: inputs[index].edit, after: nil, effects: [])
        }
        return (output, result)
    }
}

extension HadesSaveResources {
    var batchPlanner: SaveBatchPlanner<Document>? {
        // HadesSaveDocument is a value tree of numbers, Data, arrays and ordered
        // Lua pairs. Copy-on-write isolates the proposal without inflating the save again.
        SaveBatchPlanner(snapshot: { $0 }) { file, inputs, generation, language, stagedSet in
            let browser = HadesLuaBrowser(codec: self, document: file, generation: generation, language: language)
            return try HadesSavePlan(browser: browser).prepare(inputs, stagedSet: stagedSet)
        }
    }
}
