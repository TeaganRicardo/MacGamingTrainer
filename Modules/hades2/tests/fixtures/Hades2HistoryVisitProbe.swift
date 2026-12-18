import Foundation

/// Counts actual physical entry visits in the instrumented offline Save fixture.
enum Hades2HistoryVisitProbe {
    nonisolated(unsafe) private static var measuring = false
    nonisolated(unsafe) private static var entries = 0
    nonisolated(unsafe) private static var named = 0

    static func visit(isNamed: Bool = false) {
        if measuring {
            entries += 1
            if isNamed { named += 1 }
        }
    }

    static func measure<Value>(_ operation: () throws -> Value) rethrows -> (Value, [String: Int]) {
        precondition(!measuring)
        measuring = true
        entries = 0
        named = 0
        defer { measuring = false }
        return (try operation(), ["entries": entries, "named": named])
    }

    static func profile(_ base: URL) throws {
        let document = try Hades2SaveDocument(Data(contentsOf: base.appendingPathComponent("saves/Profile1.sav")))
        let run = try String(contentsOf: base.appendingPathComponent("measured-run.txt"), encoding: .utf8)
        let state = try document.gameState()
        let text = Hades2InstalledText(game: base.appendingPathComponent("native-game"))
        let projection = Hades2SaveHistory(text: text, zh: false)
        let (rows, projected) = try measure { try projection.rows(state) }
        let id = "history:run:" + run + ":GameplayTime"
        let descriptor = Hades2SaveHistory(text: text, zh: false, requested: [id])
        let (resolved, lookedUp) = try measure {
            try (0..<3).map { _ in try descriptor.rows(state) }
        }
        precondition(resolved.allSatisfy { $0.count == 1 && $0[0]["value"] as? Double == 123.5 })
        let selected = resolved[0][0]
        let receipt: SaveObject = [
            "rows": rows.filter { $0["domain"] as? String == "history" }.count,
            "descriptor": ["id": selected["id"]!, "path": selected["path"]!, "value": selected["value"]!],
            "projection": ["historyPhysicalVisits": projected],
            "lookup": ["historyPhysicalVisits": lookedUp],
        ]
        let bytes = try JSONSerialization.data(withJSONObject: receipt, options: .sortedKeys)
        print(String(decoding: bytes, as: UTF8.self))
    }

    static func lookups(_ base: URL) throws {
        let document = try Hades2SaveDocument(Data(contentsOf: base.appendingPathComponent("saves/Profile1.sav")))
        let request = try BackendFiles.json(Data(contentsOf: base.appendingPathComponent("history-lookups.json")))
        let ids = request["ids"] as! [String]
        let zh = request["language"] as! String == "zh-CN"
        let state = try document.gameState()
        let labels = Hades2InstalledText(game: base.appendingPathComponent("native-game"))
        let projection = try Hades2SaveHistory(text: labels, zh: zh).rows(state)
        func encoded(_ value: Any) throws -> Data {
            try JSONSerialization.data(withJSONObject: value, options: .sortedKeys)
        }
        let replies: [SaveObject] = try ids.map { id in
            let exact = try Hades2SaveHistory(text: labels, zh: zh, requested: [id]).rows(state)
            let visible = projection.filter { ($0["id"] as! String).utf8.elementsEqual(id.utf8) }
            return ["id": id, "exact": exact, "matchesProjection": try encoded(exact) == encoded(visible)]
        }
        print(String(decoding: try encoded(replies), as: UTF8.self))
    }

    private static func text(_ value: String) -> LuaValue { .string(Data(value.utf8)) }
    private static func number(_ value: Double) -> LuaValue { .number(bits: value.bitPattern) }
    private static func table(_ entries: [LuaValue.Entry]) -> LuaValue { .table(array: 0, entries: entries) }

    static func exercise() throws {
        for (runs, traits) in [(32, 16), (64, 16), (128, 16), (2, 32), (2, 64), (2, 128)] {
            let input = table([(text("RunHistory"), table((1 ... runs).map { index in
                (number(Double(index)), table([
                    (text("RunResult"), number(index == runs ? 777 : 2)),
                    (text("GameplayTime"), number(123.5)),
                    (text("TraitCache"), table((0 ..< traits).map { (text("Trait\($0)"), number(Double($0))) })),
                ]))
            }))])
            let result = "history:run:\(runs):RunResult"
            let trait = "history:run:1:trait:Trait0"
            let (descriptor, resultWork) = try measure {
                try Hades2SaveHistory(text: nil, zh: false, requested: [result]).rows(input)
            }
            let resultVisits = resultWork["named"]!
            precondition(descriptor.count == 1 && descriptor[0]["id"] as? String == result)
            precondition(descriptor[0]["value"] as? Double == 777 &&
                         (descriptor[0]["choices"] as! [String]).contains("777"))
            let (mixed, mixedWork) = try measure {
                try Hades2SaveHistory(text: nil, zh: false, requested: [result, trait]).rows(input)
            }
            let mixedVisits = mixedWork["named"]!
            precondition(Set(mixed.map { $0["id"] as! String }) == Set([result, trait]))
            precondition(mixed.first { $0["id"] as? String == trait }?["value"] as? Double == 0)
            print("history_physical_visits runs=\(runs) traits=\(traits) result=\(resultVisits) mixed=\(mixedVisits)")
            precondition(resultVisits == 0, "A Result lookup traversed unrelated history traits")
            precondition(mixedVisits == traits, "Only the explicitly requested trait owner should be traversed")
        }
    }
}
