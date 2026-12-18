import CoreFoundation
import Foundation

/// Decode each slot once, then edit only proven typed spans. Never rebuild a
/// scene graph: unknown fields, object IDs, and unparsed suffixes stay intact.
struct DeadCellsSlot {
    typealias HXS = DeadCellsHXS
    typealias Node = HXS.Node
    struct Entry {
        let id: String
        let value: NSNumber
        let bounds: ClosedRange<Int>?
        let nativeName: String?
        var fieldName: String {
            if id.hasPrefix("progression.forge.") { return "forgeCells" }
            return String(id.split(separator: ".").last!)
        }
        fileprivate let copies: [(chunk: Int, node: Node)]
    }

    private static let runes = ["LadderKey", "TeleportKey", "BreakableGroundKey", "WallJumpKey",
                                "HomKey", "CustomKey", "ScoringKey", "ExploKey", "BackPackKey"]
    private static let bossKeys = (1...5).map { "BossRune\($0)" }
    private static let unlocked = "progression.unlockedBossCells"
    private static let active = "progression.bossRuneActivated"
    private static let runePrefix = "progression.rune."
    private let layouts: HXS.EnumLayouts
    private let container: DeadCellsSaveContainer
    private var permanent: (range: Range<Int>, items: [String])?
    private(set) var entries = [Entry]()
    var bytes: Data { container.original }

    init(_ raw: Data, layouts: HXS.EnumLayouts) throws {
        self.layouts = layouts
        container = try DeadCellsSaveContainer(raw)
        let graph = try HXS(container.chunks[1]!, classes: ["User"], layouts: layouts)
        let user = graph.roots[0]
        fields("progression", [("deathMoney", 0...99_999_999), ("deathCells", 0...99_999)], [(1, user)])
        if let meta = graph.object(user.fields["itemMeta"]) {
            blueprints(graph, meta: meta)
            forge(meta)
            runes(meta, user: user)
        }
        do {
            try checkpoints()
        } catch is DeadCellsSaveError {
            // Unrecognized checkpoint layouts have no editable checkpoint rows.
            // The independent User graph and the original opaque chunks remain usable.
        }
        guard !entries.isEmpty else { throw DeadCellsSaveError("No recognized fields in this Dead Cells slot.") }
    }

    private mutating func fields(_ domain: String, _ specs: [(String, ClosedRange<Int>)], _ roots: [(Int, HXS.Instance)]) {
        for (name, bounds) in specs {
            let copies = roots.compactMap { bit, root -> (Int, Node)? in
                guard let node = root.fields[name], Self.number(node) != nil else { return nil }
                return (bit, node)
            }
            guard copies.count == roots.count, let first = copies.first, let value = Self.number(first.1) else { continue }
            entries.append(Entry(id: "\(domain).\(name)", value: NSNumber(value: value), bounds: bounds,
                                 nativeName: nil, copies: copies))
        }
    }

    private static func number(_ node: Node) -> Int? {
        switch node.value {
        case .integer(let value), .long(let value): return value
        default: return nil
        }
    }

    private mutating func checkpoints() throws {
        var roots = [(Int, HXS.Instance)]()
        if let active = container.chunks[2] {
            let graph = try HXS(active, classes: ["pr.Game"], layouts: layouts, scenePrefix: true)
            guard let root = graph.object(graph.roots[0].fields["data"]) else { return }
            roots.append((2, root))
        }
        if let run = container.chunks[4] {
            let graph = try HXS(run, classes: ["User", "tool.GameData"], layouts: layouts)
            roots.append((4, graph.roots[1]))
        }
        fields("checkpoint", [("life", 1...99_999_999), ("maxLife", 1...99_999_999),
                              ("money", 0...99_999_999), ("cells", 0...99_999)], roots)
    }

    private mutating func blueprints(_ graph: HXS, meta: HXS.Instance) {
        guard case .array(let items) = meta.fields["itemProgress"]?.value else { return }
        // HXS item IDs are byte identities, not canonically equivalent display names.
        var ids = [Data: Int]()
        var duplicates = Set<Data>()
        var resolved = [(Int, String, HXS.Instance)]()
        for (index, node) in items.enumerated() {
            guard case .reference(let uid) = node.value, let item = graph.object(node), item.type == "tool.ItemProgress",
                  case .string(let name) = item.fields["itemId"]?.value, !name.isEmpty else { continue }
            let key = Data(name.utf8)
            if let other = ids[key] {
                if other != uid { duplicates.insert(key) }
            } else {
                ids[key] = uid
                resolved.append((index, name, item))
            }
        }
        for (index, name, item) in resolved where !duplicates.contains(Data(name.utf8)) {
            let prefix = "progression.blueprint.\(index)."
            if let node = item.fields["unlocked"], case .boolean(let flag) = node.value {
                entries.append(Entry(id: prefix + "unlocked", value: NSNumber(value: flag), bounds: nil,
                                     nativeName: name, copies: [(1, node)]))
            }
            if let node = item.fields["investedCells"], case .integer(let cells) = node.value {
                entries.append(Entry(id: prefix + "investedCells", value: NSNumber(value: cells), bounds: -2...99_999,
                                     nativeName: name, copies: [(1, node)]))
            }
        }
    }

    private mutating func forge(_ meta: HXS.Instance) {
        guard case .map(let pairs) = meta.fields["forgeInvestedCells"]?.value else { return }
        for (tier, name) in [(1, "+"), (2, "++"), (3, "S")] {
            let matches = pairs.compactMap { key, cells -> Node? in
                guard case .integer(tier) = key.value, case .integer = cells.value else { return nil }
                return cells
            }
            guard matches.count == 1, let node = matches.first, case .integer(let cells) = node.value else { continue }
            entries.append(Entry(id: "progression.forge.\(tier)", value: NSNumber(value: cells), bounds: 0...99_999,
                                 nativeName: name, copies: [(1, node)]))
        }
    }

    private mutating func runes(_ meta: HXS.Instance, user: HXS.Instance) {
        guard let node = meta.fields["permanentItems"], case .array(let rows) = node.value else { return }
        var items = [String]()
        for row in rows {
            guard case .string(let value) = row.value else { return }
            items.append(value)
        }
        permanent = (node.range, items)
        let owned = Set(items)
        for name in Self.runes {
            entries.append(Entry(id: Self.runePrefix + name, value: NSNumber(value: owned.contains(name)),
                                 bounds: nil, nativeName: nil, copies: []))
        }
        let absorbed = Self.bossKeys.filter(owned.contains)
        guard absorbed.elementsEqual(Self.bossKeys.prefix(absorbed.count)) else { return }
        entries.append(Entry(id: Self.unlocked, value: NSNumber(value: absorbed.count),
                             bounds: 0...5, nativeName: nil, copies: []))
        fields("progression", [("bossRuneActivated", 0...5)], [(1, user)])
    }
}

extension DeadCellsSlot {
    private typealias Edit = (range: Range<Int>, bytes: Data)

    private static func integer(_ value: Int) throws -> Data {
        if (0..<128).contains(value) { return Data([UInt8(value)]) }
        guard let number = Int32(exactly: value) else { throw DeadCellsSaveError("HXS integer out of range.") }
        return Data([128]) + withUnsafeBytes(of: number.littleEndian) { Data($0) }
    }

    private static func encoded(_ value: NSNumber, for node: Node) throws -> Data {
        switch node.value {
        case .integer: return try integer(value.intValue)
        case .long: return withUnsafeBytes(of: value.int64Value.littleEndian) { Data($0) }
        case .boolean: return Data([value.boolValue ? 1 : 0])
        default: throw DeadCellsSaveError("Edited value does not match the save field type.")
        }
    }

    private static func patch(_ input: Data, edits: [Edit]) throws -> Data {
        var cursor = 0
        var data = Data()
        for edit in edits.sorted(by: { $0.range.lowerBound < $1.range.lowerBound }) {
            guard cursor <= edit.range.lowerBound, !edit.range.isEmpty, edit.range.upperBound <= input.count else {
                throw DeadCellsSaveError("Overlapping or missing HXS field.")
            }
            data.append(input[cursor..<edit.range.lowerBound])
            data.append(edit.bytes)
            cursor = edit.range.upperBound
        }
        data.append(input[cursor...])
        return data
    }

    /// Preserve staging order when several newly granted runes are appended.
    func applying(_ changes: [(String, NSNumber)]) throws -> Self {
        if changes.isEmpty { return self }
        let byID = Dictionary(uniqueKeysWithValues: entries.map { ($0.id, $0) })
        var selected = [String: NSNumber]()
        var edits = [Int: [Edit]]()
        var items = permanent?.items ?? []
        var changedRunes = false
        for (id, value) in changes {
            guard let entry = byID[id] else { throw DeadCellsSaveError("Unknown Dead Cells binary slot field: \(id).") }
            guard selected[id] == nil else { throw DeadCellsSaveError("Duplicate Dead Cells edit: \(id).") }
            let boolean = CFGetTypeID(value) == CFBooleanGetTypeID()
            if let bounds = entry.bounds {
                guard !boolean, !BackendFiles.isFloat(value), let number = Int(exactly: value) else {
                    throw DeadCellsSaveError("\(entry.fieldName) requires a integer.")
                }
                guard bounds.contains(number) else {
                    throw DeadCellsSaveError("\(entry.fieldName) must be between \(bounds.lowerBound) and \(bounds.upperBound).")
                }
            } else if !boolean {
                throw DeadCellsSaveError("\(entry.fieldName) requires a boolean.")
            }
            selected[id] = value
            for (bit, node) in entry.copies {
                edits[bit, default: []].append((node.range, try Self.encoded(value, for: node)))
            }
            if id.hasPrefix(Self.runePrefix) {
                let rune = String(id.dropFirst(Self.runePrefix.count))
                if !value.boolValue { items.removeAll { $0 == rune } }
                else if !items.contains(rune) { items.append(rune) }
                changedRunes = true
            }
        }
        for (low, high, message) in [
            (Self.active, Self.unlocked, "Active Boss Stem Cells cannot exceed absorbed."),
            ("checkpoint.life", "checkpoint.maxLife", "Current health cannot exceed maximum."),
        ] where selected[low] != nil || selected[high] != nil {
            if let lhs = selected[low] ?? byID[low]?.value, let rhs = selected[high] ?? byID[high]?.value,
               lhs.intValue > rhs.intValue { throw DeadCellsSaveError(message) }
        }
        if let count = selected[Self.unlocked]?.intValue {
            items.removeAll { Self.bossKeys.contains($0) }
            items.append(contentsOf: Self.bossKeys.prefix(count))
            changedRunes = true
        }
        if changedRunes, let permanent {
            var data = try Self.integer(items.count + 1)
            for item in items {
                data.append(try Self.integer(item.utf8.count + 1))
                data.append(contentsOf: item.utf8)
            }
            edits[1, default: []].append((permanent.range, data))
        }
        var replacements = [Int: Data]()
        for (bit, patches) in edits {
            replacements[bit] = try Self.patch(container.chunks[bit]!, edits: patches)
        }
        let result = try Self(container.encoded(replacing: replacements), layouts: layouts)
        let observed = Dictionary(uniqueKeysWithValues: result.entries.map { ($0.id, $0) })
        for (id, value) in selected {
            guard let entry = observed[id], entry.value == value,
                  try entry.copies.allSatisfy({ bit, node in
                      result.container.chunks[bit]![node.range] == (try Self.encoded(value, for: node))
                  }) else { throw DeadCellsSaveError("Dead Cells slot field did not round-trip: \(id).") }
        }
        return result
    }
}
