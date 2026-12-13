import Foundation
#if canImport(Darwin)
import Darwin
#endif

// An ordinary, cooperating stdin/stdout peer. One lifetime across cold and
// warm Connect, including interruptions. No debugger or game endpoint.
var translated: Int32 = 0
#if canImport(Darwin)
var size = MemoryLayout.size(ofValue: translated)
if sysctlbyname("sysctl.proc_translated", &translated, &size, nil, 0) != 0 {
    precondition(errno == ENOENT)
}
#endif
let owner = UUID().uuidString
var ids = [String]()
var acknowledgements = 0
while let line = readLine() {
    let args = line.split(separator: " ").map(String.init)
    let reply: [String: Any]
    switch args[0] {
    case "ping":
        reply = ["pid": getpid(), "owner": owner, "translated": translated == 1,
                 "received": ids.count, "acknowledged": acknowledgements]
    case "configure", "stale":
        let id = args[1]
        precondition(ids.count == acknowledgements && !ids.contains(id))
        ids.append(id)
        reply = ["__mgtReceipt": ["id": args[0] == "stale" ? ids[0] : id, "method": "configure"],
                 "result": ["scene": ids.count == 1 ? "house" : "courtyard",
                            "heroId": "hero-\(ids.count)", "heroReady": true, "status": "ready"]]
    case "ack":
        precondition(ids.last == args[1] && ids.count == acknowledgements + 1)
        acknowledgements += 1
        reply = ["acknowledged": acknowledgements]
    default: fatalError("unexpected operation")
    }
    var data = try JSONSerialization.data(withJSONObject: reply)
    data.append(10)
    try FileHandle.standardOutput.write(contentsOf: data)
}
