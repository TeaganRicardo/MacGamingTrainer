import Foundation

/// Print which of the given receipts settle a lost worker's room command,
/// which commands are journaled so that a later worker could settle them, and
/// how a row that is already in the journal refuses the next command.
@main
enum ReconnectRecovery {
    typealias Row = [String: Any]
    static let owner = ProcessLifetime(pid: 42, identity: "fixture-owner")

    static func main() throws {
        let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        try checkJournalFormat(HadesRecoveryJournal.format, version: 4, previous: .ownedMailboxRequest(version: 3, migratesRequest: 2), in: directory)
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
            let failure = try send(method, value, catalog: catalog, journal: journal) {
                keyed[method] = try journal.read()!.requests[0].ownedMailbox != nil
            }
            precondition(failure.outcomeUnknown && !failure.earlierAction)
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
            }, sent: { fatalError("sent past an unsettled row") })
            refused[outcome.rawValue] = [failure.code, failure.presentation, failure.earlierAction] as [Any]
        }
        print(String(decoding: try JSONSerialization.data(withJSONObject: ["proven": proven, "keyed": keyed, "refused": refused]),
                     as: UTF8.self))
    }

    /// Send one room command that loses its reply, and return its failure.
    static func send(_ method: String, _ request: Row, catalog: HadesCatalog, journal: RuntimeRecoveryJournal,
                     connected: () throws -> Void = {}, sent: () throws -> Void) throws -> WorkerFailure {
        let connection = HadesColdConnect(journal: journal)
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
                deadline: deadline, current: { owner }, dispatch: { _, _ in
                    try sent()
                    throw POSIXError(.ETIMEDOUT)
                })
        } catch let failure as WorkerFailure { return failure }
        fatalError("a lost reply succeeded")
    }
}
