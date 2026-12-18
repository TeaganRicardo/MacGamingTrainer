import Foundation

/// The fixture compiler counts physical entries at the named-table iteration.
enum Hades2HistoryVisitProbe {
    nonisolated(unsafe) static var named = 0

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
            named = 0
            let descriptor = try Hades2SaveHistory(text: nil, zh: false, requested: [result]).rows(input)
            let resultVisits = named
            precondition(descriptor.count == 1 && descriptor[0]["id"] as? String == result)
            precondition(descriptor[0]["value"] as? Double == 777 &&
                         (descriptor[0]["choices"] as! [String]).contains("777"))
            named = 0
            let mixed = try Hades2SaveHistory(text: nil, zh: false, requested: [result, trait]).rows(input)
            let mixedVisits = named
            precondition(Set(mixed.map { $0["id"] as! String }) == Set([result, trait]))
            precondition(mixed.first { $0["id"] as? String == trait }?["value"] as? Double == 0)
            print("history_physical_visits runs=\(runs) traits=\(traits) result=\(resultVisits) mixed=\(mixedVisits)")
            precondition(resultVisits == 0, "A Result lookup traversed unrelated history traits")
            precondition(mixedVisits == traits, "Only the explicitly requested trait owner should be traversed")
        }
    }
}
