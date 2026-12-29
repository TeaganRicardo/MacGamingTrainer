import Foundation

enum ProgressionWireFixture {
    struct Failure: Error, CustomStringConvertible {
        let description: String
    }

    static func check(_ value: Bool, _ message: String) throws {
        guard value else { throw Failure(description: message) }
    }

    static func run() throws {
        let owner = "0123456789abcdef0123456789abcdef"
        let source: BackendFields = ["currency": .string("merit"), "profileOwner": .string(owner), "value": .integer(500)]
        let request = try DemonicMahjongProgression.CurrencyRequest(source)
        try check(request.packet == "currency:0123456789abcdef0123456789abcdef:merit:500", "request has exact bound native owner")
        for replacement in [
            ["currency": BackendValue.string("cashTokenCount")],
            ["profileOwner": .string("")],
            ["profileOwner": .string("0123456789ABCDEF0123456789ABCDEF")],
            ["value": .bool(true)],
            ["value": .real(0.5)],
            ["value": .integer(-1)],
            ["value": .integer(Int64(Int32.max) + 1)],
            ["extra": .bool(true)],
        ] {
            let invalid = source.merging(replacement) { _, new in new }
            var rejected = false
            do { _ = try DemonicMahjongProgression.CurrencyRequest(invalid) }
            catch is WorkerFailure { rejected = true }
            try check(rejected, "invalid native currency request")
        }
        let balances: [String: Int32] = ["lowTokenCount": 500, "premiumTokenCount": 9]
        try check(request.confirms(command: "currency", echoedCurrency: "merit", owner: owner, requested: 500, actual: 500, statusOwner: owner, balances: balances), "native confirmed exact effect")
        try check(!request.confirms(command: "status", echoedCurrency: "merit", owner: owner, requested: 500, actual: 500, statusOwner: owner, balances: balances), "ordinary status is not mutation proof")
        try check(!request.confirms(command: "currency", echoedCurrency: "essence", owner: owner, requested: 500, actual: 500, statusOwner: owner, balances: balances), "wrong currency echo")
        try check(!request.confirms(command: "currency", echoedCurrency: "merit", owner: "replaced", requested: 500, actual: 500, statusOwner: owner, balances: balances), "wrong profile owner")
        try check(!request.confirms(command: "currency", echoedCurrency: "merit", owner: owner, requested: 500, actual: 500, statusOwner: owner, balances: ["lowTokenCount": 499]), "actual result differs")
        try check(!request.confirms(command: "currency", echoedCurrency: "merit", owner: owner, requested: 500, actual: 500, statusOwner: "other", balances: balances), "nested status belongs to another profile")
        try check(!request.confirms(command: "currency", echoedCurrency: "merit", owner: owner, requested: 499, actual: 500, statusOwner: owner, balances: balances), "requested echo differs")
        try check(!request.confirms(command: "currency", echoedCurrency: "merit", owner: owner, requested: 500, actual: 499, statusOwner: owner, balances: balances), "actual echo differs")
        var page = WorkbenchState(connected: true, controls: [:])
        DemonicMahjongProgression.project(&page, owner: owner, balances: balances, writable: true)
        try check(page.controls["merit"]?.value == .integer(500) && page.controls["essence"]?.value == .integer(9), "two native Int32 readings")
        try check(page.controls["merit"]?.binding == ["profileOwner": .string(owner)] && page.controls["essence"]?.issue == nil, "current owner enables both edits")
        DemonicMahjongProgression.project(&page, owner: owner, balances: balances, writable: false)
        try check(page.controls["merit"]?.value == .integer(500) && page.controls["merit"]?.binding == nil && page.controls["merit"]?.issue != nil, "read-only profile is not mutation authority")
        page.connected = false
        DemonicMahjongProgression.project(&page, owner: owner, balances: balances, writable: true)
        try check(page.controls["merit"]?.value == nil && page.controls["merit"]?.binding == nil, "detached read cannot retain stale owner")
    }
}
