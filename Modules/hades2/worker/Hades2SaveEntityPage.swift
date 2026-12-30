import Foundation

/// Group and page already-projected Save Editor rows without opening a save or installation.
enum Hades2SaveEntityPage {
    typealias SaveObject = [String: Any]

    static func group(_ rows: [SaveObject], search: String, offset: Int, limit: Int) -> (Int, [SaveObject]) {
        let words = search.split(whereSeparator: \.isWhitespace).map(String.init)
        // A saved gift owner is a byte-exact Lua key. Canonically equivalent
        // names still denote two different entities, even across page boundaries.
        let groups = Dictionary(grouping: rows) { row in
            Data(((row["entityId"] as? String) ?? "entry:" + (row["id"] as! String)).utf8)
        }
        var ranked = [(rank: Int, title: String, id: String)]()
        for (bytes, entries) in groups {
            let key = String(decoding: bytes, as: UTF8.self)
            let title = (entries[0]["entityName"] ?? entries[0]["name"]) as! String
            let primary = title.lowercased()
            var rank = 4
            if words.isEmpty {
                if ["weapons", "relationships"].contains(entries[0]["domain"] as! String) || key.hasPrefix("arcana:"),
                   !entries.contains(where: { $0["editable"] as? Bool == true }) { continue }
                // Keep a whole recorded run even when every measure is zero.
                // Other identities need a populated balance, statistic or objective.
                guard entries.contains(where: { row in
                    if row["domain"] as? String == "history" || row["domain"] as? String == "questObservation" { return true }
                    // Only stored quests enter an unfiltered page; the action's
                    // false value means the reward is still available.
                    if row["domain"] as? String == "questRewards" { return row["editable"] as? Bool == true }
                    if row["domain"] as? String == "advanced" {
                        return row["pathAmbiguous"] as? Bool == false && meaningful(row["value"])
                    }
                    if ["weapons", "relationships"].contains(row["domain"] as! String) { return meaningful(row["value"]) }
                    let visible = row["editable"] as? Bool == true || row["domain"] as? String == "progression"
                    return visible && ((row["value"] as? NSNumber)?.doubleValue ?? 0) != 0
                }) else { continue }
            } else {
                guard let result = searchRank(search, words: words, primary: primary, key: key, entries: entries) else { continue }
                rank = result
            }
            ranked.append((rank, primary, key))
        }
        ranked.sort {
            if $0.rank != $1.rank { return $0.rank < $1.rank }
            if !$0.title.utf8.elementsEqual($1.title.utf8) {
                return $0.title.utf8.lexicographicallyPrecedes($1.title.utf8)
            }
            return $0.id.utf8.lexicographicallyPrecedes($1.id.utf8)
        }
        let selected: [SaveObject] = ranked.dropFirst(offset).prefix(limit).map { _, _, key in
            let entries = groups[Data(key.utf8)]!
            let title = entries[0]["entityName"] ?? entries[0]["name"]!
            let fields = entries.map { item in
                var row = item
                row["chineseName"] = nil
                row["_search"] = nil
                return row
            }
            return ["id": key, "name": title, "items": fields]
        }
        return (ranked.count, selected)
    }

    /// A phrase in the title or at the start of any alias already supplies
    /// every word. Other matches may span fields, but never join two terms.
    private static func searchRank(_ search: String, words: [String], primary: String,
                                   key: String, entries: [SaveObject]) -> Int? {
        if primary.utf8.elementsEqual(search.utf8) { return 0 }
        if primary.utf8.starts(with: search.utf8) { return 1 }
        if primary.range(of: search, options: .literal) != nil { return 2 }

        // A word is whitespace-delimited. Its match cannot cross a newline.
        var corpus = primary
        func matchesPrefix(_ term: String) -> Bool {
            let text = term.lowercased()
            if text.utf8.starts(with: search.utf8) { return true }
            corpus.append("\n")
            corpus.append(text)
            return false
        }
        if matchesPrefix(key) { return 3 }
        for field in entries {
            for name in ["name", "id", "rawId", "englishName", "chineseName", "group", "hostName", "entityName"] {
                if let text = field[name] as? String, matchesPrefix(text) { return 3 }
            }
            for alias in field["_search"] as? [String] ?? [] where matchesPrefix(alias) { return 3 }
        }
        return words.allSatisfy { corpus.range(of: $0, options: .literal) != nil } ? 4 : nil
    }

    static func meaningful(_ value: Any?) -> Bool {
        if let text = value as? String { return !text.isEmpty }
        return ((value as? NSNumber)?.doubleValue ?? 0) != 0
    }
}
