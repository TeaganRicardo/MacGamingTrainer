import Foundation

extension Hades2SaveArcana {
    enum Rule { case neighbor, allNeighbors, otherRowOrColumn, costs1to5, duplicates2, oneToThree }

    /// Bits are fixed declaration positions, not coordinates. The save may
    /// rearrange the grid, but must not change costs or the solver tie-break.
    struct Loadout {
        private typealias Mask = UInt32
        private static let manual = cards.indices.filter { cards[$0].rule == nil }
        private static let automatic = cards.indices.filter { cards[$0].rule != nil }
        private static let costs = (1...5).map { cost in
            manual.filter { cards[$0].cost == cost }.reduce(Mask(0)) { $0 | (1 << $1) }
        }
        private var unlocked: Mask = 0, selected: Mask = 0, prior: Mask = 0
        private var fixed: Mask = 0, requested: Mask = 0, wanted: Mask = 0
        private var zoom = 3
        private var coordinates = [Int: Int]()
        private var grid = [Mask]()
        private static let unknown: Mask = 1 << 25

        init(_ table: LuaValue, layout: LuaValue, edits: [Edit]) throws {
            for (i, card) in cards.enumerated() {
                guard let record = try table.child(card.name), case .table = record else { continue }
                if try truth(record.child("Unlocked")) { unlocked |= 1 << i }
                if try truth(record.child("Equipped")) {
                    if card.rule == nil { selected |= 1 << i } else { prior |= 1 << i }
                }
            }
            for edit in edits {
                guard let i = index[edit.name] else { continue }
                let bit: Mask = 1 << i
                if cards[i].rule == nil {
                    if edit.field == "Equipped" || edit.field == "Unlocked" && !truth(edit.value) {
                        fixed |= bit
                    }
                } else if edit.field == "Equipped" {
                    requested |= bit
                    if truth(edit.value) { wanted |= bit }
                }
            }
            var seen = Set<Data>()
            for r in 1...5 {
                guard let row = try layout.child(r), case .table = row else { throw invalid }
                for c in 1...5 {
                    guard let key = try row.child(c)?.text, seen.insert(Data(key.utf8)).inserted else { throw invalid }
                    let known = index[key]
                    let bit: Mask
                    if let known {
                        coordinates[known] = grid.count
                        bit = 1 << known
                    } else {
                        // Future cards participate in layout adjacency and zoom
                        // only; they have no supported cost, rule or writable policy.
                        if let stored = try table.child(key), case .table = stored {
                            let equipped = try truth(stored.child("Equipped"))
                            bit = equipped ? Self.unknown : 0
                            if try equipped || truth(stored.child("Unlocked")) { zoom = max(zoom, min(5, max(r, c) + 1)) }
                        } else { bit = 0 }
                    }
                    grid.append(bit)
                }
            }
        }

        private func eligible(_ i: Int, _ equipped: Mask, _ size: Int, _ manual: Mask) -> Bool {
            switch cards[i].rule! {
            case .costs1to5: return Self.costs.allSatisfy { manual & $0 != 0 }
            case .duplicates2: return manual != 0 && Self.costs.allSatisfy { (manual & $0).nonzeroBitCount <= 2 }
            case .oneToThree: return (1...3).contains(manual.nonzeroBitCount)
            case .neighbor, .allNeighbors, .otherRowOrColumn: break
            }
            guard let position = coordinates[i] else { return false }
            let r = position / 5, c = position % 5
            func on(_ y: Int, _ x: Int) -> Bool { grid[5 * y + x] & (equipped | Self.unknown) != 0 }
            if cards[i].rule == .otherRowOrColumn {
                for n in 0..<size {
                    if n != r && (0..<size).allSatisfy({ on(n, $0) }) { return true }
                    if n != c && (0..<size).allSatisfy({ on($0, n) }) { return true }
                }
                return false
            }
            let all = cards[i].rule == .allNeighbors
            for y in max(0, r - 1)...min(4, r + 1) {
                for x in max(0, c - 1)...min(4, c + 1) where y != r || x != c {
                    if on(y, x) != all { return !all }
                }
            }
            return all
        }

        private func resolve(_ manual: Mask) -> Mask {
            let active = unlocked | manual
            var size = zoom
            for (i, pos) in coordinates where active & (1 << i) != 0 {
                size = max(size, min(5, max(pos / 5, pos % 5) + 2))
            }
            var equipped = prior | manual
            // The native update runs two synchronous passes. An automatic
            // card can influence another on pass two, never in the same pass.
            for _ in 0..<2 {
                let snapshot = equipped
                for i in Self.automatic where active & (1 << i) != 0 {
                    if eligible(i, snapshot, size, manual) { equipped |= 1 << i }
                    else { equipped &= ~(1 << i) }
                }
            }
            return equipped
        }

        func choose() -> Set<String>? {
            let free = Self.manual.filter { fixed & (1 << $0) == 0 }
            let required = Self.automatic.filter { wanted & (1 << $0) != 0 }
            let countRules = required.filter { [.costs1to5, .oneToThree, .duplicates2].contains(cards[$0].rule!) }
            guard required.allSatisfy({ coordinates[$0] != nil || countRules.contains($0) }) else { return nil }
            if countRules.contains(where: { cards[$0].rule == .costs1to5 }) {
                if countRules.contains(where: { cards[$0].rule == .oneToThree })
                    || Self.costs.contains(where: { $0 & (~fixed | selected) == 0 }) { return nil }
            }
            // Increasing flip distance, then newly unlocked cards, cost, and
            // finally lexicographic manifest positions (first equal rank wins).
            var best: (unlocks: Int, cost: Int, result: Mask)?
            func visit(_ start: Int, _ left: Int, _ manual: Mask) {
                if left > 0 {
                    for j in start..<(free.count - left + 1) {
                        visit(j + 1, left - 1, manual ^ (1 << free[j]))
                    }
                    return
                }
                let extra = (manual & ~unlocked).nonzeroBitCount
                if let best, extra > best.unlocks { return }
                var cost = 0
                for (i, bits) in Self.costs.enumerated() { cost += (i + 1) * (manual & bits).nonzeroBitCount }
                if cost > 30 { return }
                if let best, extra == best.unlocks && cost >= best.cost { return }
                if !countRules.allSatisfy({ eligible($0, manual, 5, manual) }) { return }
                let result = resolve(manual)
                if result & requested == wanted { best = (extra, cost, result) }
            }
            for distance in 0...free.count {
                visit(0, distance, selected)
                if let best { return Set(cards.indices.filter { best.result & (1 << $0) != 0 }.map { cards[$0].name }) }
            }
            return nil
        }
    }
}
