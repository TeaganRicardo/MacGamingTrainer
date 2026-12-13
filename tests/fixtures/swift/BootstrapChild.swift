import Foundation

// Fixed, one-shot peer of the disposable Reference backend. Only its own
// working directory and stdin/stdout; no target, debugger or live endpoint.
guard let line = readLine() else { exit(0) }
let request = try JSONSerialization.jsonObject(with: Data(line.utf8)) as! [String: String]
let id = request["id"]!, mode = request["mode"]!
if mode == "late" {
    signal(SIGPIPE, SIG_IGN)
    signal(SIGTERM, SIG_IGN)
}
try Data(id.utf8).write(to: URL(fileURLWithPath: "received"), options: .atomic)
if mode == "early" { exit(17) }
if mode == "held" {
    while !FileManager.default.fileExists(atPath: "release") { Thread.sleep(forTimeInterval: 0.01) }
}
var reply: [String: Any] = ["id": id, "state": ["pid": NSNull(), "pendingResumePid": NSNull(),
                                                "cleanupPending": false, "tainted": false]]
if mode == "refused" { reply["error"] = ["code": "unsupported"] }
else { reply["result"] = true }
var bytes = try JSONSerialization.data(withJSONObject: reply)
if mode == "malformed" { bytes = Data("{".utf8) }
if mode == "trailing" {
    signal(SIGPIPE, SIG_IGN)
    bytes.append(Data(repeating: 32, count: 8191 - bytes.count))
}
bytes.append(10)
if mode == "late" {
    // Only the parent's timeout can release this otherwise valid response.
    precondition(readLine() == nil)
    Thread.sleep(forTimeInterval: 0.05)
    do { try FileHandle.standardOutput.write(contentsOf: bytes); fatalError("reader survived timeout") }
    catch { try bytes.write(to: URL(fileURLWithPath: "late")) }
    exit(0)
}
try FileHandle.standardOutput.write(contentsOf: bytes)
precondition(readLine() == nil)
if mode == "trailing" {
    // Even a reader that dropped the suffix would see a successful exit.
    try? FileHandle.standardOutput.write(contentsOf: Data([88]))
}
if mode == "failed-exit" { exit(18) }
if mode == "stalled-exit" { try FileHandle.standardOutput.close() }
if mode == "stalled-exit" || mode == "held-output" { Thread.sleep(forTimeInterval: 15) }
