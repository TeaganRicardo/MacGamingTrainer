import Foundation

/// Print which of the given receipts settle a lost worker's room command,
/// which commands are journaled so that a later worker could settle them, what
/// a refusal leaves behind, and how a row that is already in the journal
/// refuses the next command.
@main
enum ReconnectRecovery {
    typealias Row = [String: Any]
    static let owner = ProcessLifetime(pid: 42, identity: "fixture-owner")

    static func main() throws {
        let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        try checkJournalFormat(HadesRecoveryJournal.format, version: 5, in: directory)
        let input = try BackendFiles.json(Data(contentsOf: directory.appendingPathComponent("cases.json")))
        var proven = Row()
        for (name, value) in input["receipts"] as! Row {
            let row = value as! Row
            let record = HadesColdConnect.provenRetainedReceipt(
                try JSONSerialization.data(withJSONObject: row["receipt"]!), method: row["method"] as! String,
                requestID: "lost", pid: owner.pid)
            proven[name] = record ?? NSNull()
        }
        let catalog = try HadesCatalog(directory: directory)
        var keyed = Row(), refused = Row()
        for (method, value) in input["requests"] as! [String: Row] {
            let journal = RuntimeRecoveryJournal(path: directory.appendingPathComponent(method), codec: HadesRecoveryJournal.format)
            let failure = try send(method, value, catalog: catalog, journal: journal) { _ in
                keyed[method] = try journal.read()!.requests[0].ownedMailbox != nil
            }
            precondition(failure.outcomeUnknown && !failure.earlierAction)
        }
        let reasons = (input["diagnostics"] as! [[String]]).map { row -> Any in
            HadesColdConnect.Refusal.reason(row[1], method: row[0])?.rawValue ?? NSNull()
        }
        // A refusal proven by the command's own assertion ends the request and keeps the connection.
        var clean = [String: Row]()
        for (method, value) in input["requests"] as! [String: Row] {
            clean[method] = [:]
            for row in input["diagnostics"] as! [[String]] where row[0] == method {
                guard let reason = HadesColdConnect.Refusal.reason(row[1], method: method) else { continue }
                let path = directory.appendingPathComponent(method + "-" + reason.rawValue)
                try? FileManager.default.removeItem(at: path)
                let journal = RuntimeRecoveryJournal(path: path, codec: HadesRecoveryJournal.format)
                let connection = HadesColdConnect(journal: journal)
                let failure = try send(method, value, catalog: catalog, journal: journal, on: connection) { id in
                    throw HadesColdConnect.Refusal(id: id, reason: reason)
                }
                precondition(!failure.outcomeUnknown && !failure.earlierAction)
                try journal.requireClear(owner)
                let outcome = try journal.read()?.requests[0].outcome.rawValue
                clean[method]![reason.rawValue] = [
                    failure.code, failure.presentation, outcome ?? NSNull(),
                    connection.isCurrent(deadline: .now.advanced(by: .seconds(5)), current: { owner }),
                ] as [Any]
            }
        }
        for outcome in [RecoveryOutcome.unknown, .confirmed] {
            let path = directory.appendingPathComponent("earlier-" + outcome.rawValue)
            let journal = RuntimeRecoveryJournal(path: path, codec: HadesRecoveryJournal.format)
            let failure = try send("spawn_reward", (input["requests"] as! Row)["spawn_reward"] as! Row, catalog: catalog,
                                   journal: journal, connected: {
                // Another worker's row, written after this one connected.
                let other = RuntimeRecoveryJournal(path: path, codec: HadesRecoveryJournal.format)
                let request = try other.begin(owner, method: "set_value")
                if outcome == .confirmed {
                    try other.finish(request, outcome: .confirmed, receipt: ["method": "set_value", "ackId": "other", "ackSequence": 1])
                }
            }, sent: { _ in fatalError("sent past an unsettled row") })
            refused[outcome.rawValue] = [failure.code, failure.presentation, failure.earlierAction] as [Any]
        }
        print(String(decoding: try JSONSerialization.data(withJSONObject: [
            "proven": proven, "keyed": keyed, "refused": refused, "reasons": reasons, "clean": clean,
        ] as [String: Any]), as: UTF8.self))
    }

    /// Send one room command that loses its reply unless `sent` refuses it, and return its failure.
    static func send(_ method: String, _ request: Row, catalog: HadesCatalog, journal: RuntimeRecoveryJournal,
                     on connection: HadesColdConnect? = nil, connected: () throws -> Void = {},
                     sent: (String) throws -> Void) throws -> WorkerFailure {
        let connection = connection ?? HadesColdConnect(journal: journal)
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        try connection.connect(
            BackendTarget(lifetime: owner, executable: TrainerTargetExecutable("/fixture")), socketPath: "/fixture",
            deadline: deadline, current: { owner }, bootstrap: { _ in fatalError() }, verifiedPing: { _, _ in true },
            configure: { _ in fatalError() }, resume: { id in
                let row: Row = ["__mgtReceipt": ["id": id, "method": "status"], "result": request["state"]!]
                return .init(bytes: try JSONSerialization.data(withJSONObject: row), sequence: 1) {}
            })
        try connected()
        do {
            _ = try connection.roomChoice(
                SelectedWorkerCommand(rawValue: method)!, params: request["params"] as! Row, requestID: "lost", catalog: catalog,
                nextReceiptKey: MailboxRetainedKey(generationHigh: 1, generationLow: 2, sequence: 3),
                deadline: deadline, current: { owner }, dispatch: { id, _ in
                    try sent(id)
                    throw POSIXError(.ETIMEDOUT)
                })
        } catch let failure as WorkerFailure { return failure }
        fatalError("a lost reply succeeded")
    }
}
