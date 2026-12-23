import Foundation

/// Print which of the given receipts settle a lost worker's room command.
@main
enum ReconnectRecovery {
    static func main() throws {
        let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        try checkJournalFormat(HadesRecoveryJournal.format, version: 3, in: directory)
        let cases = try BackendFiles.json(Data(contentsOf: directory.appendingPathComponent("cases.json")))
        var proven = [String: Any]()
        for (name, value) in cases {
            let row = value as! [String: Any]
            let record = HadesColdConnect.provenRetainedReceipt(
                try JSONSerialization.data(withJSONObject: row["receipt"]!), method: row["method"] as! String,
                requestID: "lost", pid: 42)
            proven[name] = record ?? NSNull()
        }
        print(String(decoding: try JSONSerialization.data(withJSONObject: proven), as: UTF8.self))
    }
}
