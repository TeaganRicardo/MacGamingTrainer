
import Foundation

func wait(_ condition: () -> Bool) {
    let deadline = Date().addingTimeInterval(6)
    while !condition() && Date() < deadline {
        RunLoop.current.run(until: Date().addingTimeInterval(0.005))
    }
    precondition(condition(), "missing Host callback")
}

@MainActor
final class Context {
    let worker: BackendProcess
    let entry: URL
    var messages: [[String: Any]] = []
    var status: Int32?

    init(_ path: String, _ entry: String) {
        worker = BackendProcess(executableURL: URL(fileURLWithPath: path),
                                argumentsPrefix: [])
        self.entry = URL(fileURLWithPath: entry)
    }

    func start() throws {
        status = nil
        try worker.start(scriptURL: entry, gameID: "reference_fixture",
            onReceipt: { self.messages.append(try! TrainerJSON.request(with: $0.payload) as! [String: Any]) }, onProtocolError: { fatalError($0) },
            onStderr: { _ in }, onTermination: { self.status = $0 })
    }

    func send(_ id: String, _ command: String, _ params: [String: Any] = [:]) {
        worker.send(["id": id, "command": command, "params": params]) { error in
            precondition(error == nil, "Host write failed")
        }
    }

    func stop() {
        worker.stop()
        wait { self.status != nil }
    }
}

@MainActor
func exercise(_ executable: String, _ entry: String) throws {
    let a = Context(executable, entry)
    let b = Context(executable, entry)
    try a.start()
    try b.start()
    let payload = String(repeating: "合法\n", count: 27000)
    let exact = "-18446744073709551617"
    let rawDecimal = NSDecimalNumber(string: exact, locale: Locale(identifier: "en_US_POSIX"))
    let framed = try BackendRequest(id: "decimal", command: "save_editor_stage",
                                    params: ["value": BackendValue(rawDecimal)]).encoded()
    precondition(String(decoding: framed, as: UTF8.self).contains(#""value":"# + exact),
                 "Foundation decimal must reach the Save codec without losing integer digits")

    a.send("1", "hello")
    a.send("2", "status")
    a.send("3", "set_gold", ["value": 5])
    a.send("4", "connect")
    a.send("5", "set_gold", ["value": 123])
    a.send("6", "set_gold", ["value": 456])
    a.send("5", "set_gold", ["value": 123])
    a.send("5", "set_gold", ["value": 321])
    a.send("7", "status")
    a.send("8", "set_enabled", ["value": true])
    a.send("9", "diagnostics")
    a.send("10", "fail")
    a.send("11", "set_gold", ["value": true])
    a.send("12", "status", ["probe": "echo", "text": payload])
    a.send("13", "disable_all")
    a.send("14", "set_gold", ["value": 72, "probe": "unknown"])
    a.send("15", "status")
    a.send("16", "disconnect")
    wait { a.messages.count == 18 }
    let m = a.messages
    func code(_ index: Int) -> String? { (m[index]["error"] as? [String: Any])?["code"] as? String }
    func result(_ index: Int) -> [String: Any] { m[index]["result"] as! [String: Any] }
    precondition(m.map { $0["id"] as! String } == ["1", "2", "3", "4", "5", "6", "5", "5", "7", "8", "9", "10",
                                                      "11", "12", "13", "14", "15", "16"])
    precondition(m[0]["gameID"] as? String == "reference_fixture")
    precondition(result(1)["connected"] as? Bool == false && result(3)["connected"] as? Bool == true)
    precondition(m[4] as NSDictionary == m[6] as NSDictionary)
    precondition(result(9)["enabled"] as? Bool == true && result(14)["enabled"] as? Bool == false)
    precondition(result(17)["connected"] as? Bool == false)
    precondition(code(2) == "not_connected" && result(6)["gold"] as? Int == 123)
    precondition(code(7) == "duplicate_conflict" && result(8)["gold"] as? Int == 456)
    precondition(code(11) == "reference_failure" && code(12) == "invalid_value")
    precondition(result(13)["echo"] as? String == payload)
    precondition(code(15) == "outcome_unknown" && result(16)["gold"] as? Int == 72)
    precondition((m[15]["targetScope"] as? [String: Any])?["pid"] as? Int == 42)
    a.send("17", "status", ["probe": "exit"])
    wait { a.status != nil }
    precondition(a.status == 7)
    try a.start()
    a.send("18", "connect")
    wait { a.messages.count == 19 }
    precondition((a.messages.last?["result"] as? [String: Any])?["gold"] as? Int == 0)
    a.send("19", "status", ["probe": "hold"])
    a.send("20", "connect")
    b.send("21", "status")
    wait { b.messages.count == 1 }
    precondition((b.messages[0]["result"] as? [String: Any])?["connected"] as? Bool == false)
    a.stop()
    precondition(a.messages.count == 19)
    b.send("22", "connect")
    wait { b.messages.count == 2 }
    // Raw Swift doubles must remain doubles, even when JSONEncoder would
    // spell the value as 1. Also exercise the same rule in private files.
    b.send("23", "set_gold", ["value": 1.0])
    b.send("23", "set_gold", ["value": 1])
    b.send("24", "set_gold", ["value": 2.0, "extra": [payload, "2.0"]])
    b.send("25", "status")
    wait { b.messages.count == 6 }
    let codes = b.messages[2...4].map { ($0["error"] as? [String: Any])?["code"] as? String }
    precondition(codes == ["invalid_value", "duplicate_conflict", "invalid_value"])
    precondition((b.messages[5]["result"] as? [String: Any])?["gold"] as? Int == 0)
    b.stop()

    // Now enter through the production session. An uncertain mutation retires
    // the already queued write, but status must still observe the first effect.
    let session = TrainerBackendSession(client: BackendClient(process: a.worker))
    let descriptor = GameModuleDescriptor(id: "reference_fixture",
        displayName: "", targetProcessName: "", targetBundleIdentifier: "",
        expectedHostProtocolVersion: m[0]["protocolVersion"] as! Int,
        expectedModuleProtocolVersion: m[0]["moduleProtocolVersion"] as! Int, supportsSaveManagement: false)
    try session.start(descriptor: descriptor, backendScriptURL: a.entry, applyPayload: { _ in },
                      resetGameState: {}, log: { _ in }, targetPresence: { (true, 42) })
    var outcomes: [Bool] = []
    var observed: Int?
    session.send("connect", operation: "connect", completion: { outcomes.append($0) })
    session.send("set_gold", params: ["probe": "unknown", "value": 77], operation: "first",
                 completion: { outcomes.append($0) })
    session.send("set_gold", params: ["value": 99], operation: "queued",
                 started: { fatalError("dispatched after uncertain write") }, completion: { outcomes.append($0) })
    session.send("status", operation: "observe", requiresTrustedTarget: false,
                 reply: { observed = $0.result?["gold"] as? Int }, completion: { outcomes.append($0) })
    wait { outcomes.count == 4 }
    precondition(outcomes == [true, false, false, true] && observed == 77)
    precondition(session.currentStatus.requiresTargetRestart)

    // Offline Save requests use the same client queue but must not inherit
    // the unrelated game's trust requirement. Exercise the typed Host encoder
    // through the real Reference worker, including the largest allowed limit.
    var limits: [Int] = []
    for request in [TrainerSaveRequest.retention(maxCount: 9, maxBytes: 9_007_199_254_740_991), .list] {
        let wire = request.wire
        session.send(wire.command.rawValue, typedParameters: BackendTypedParameters(wire.params),
                     operation: wire.command.rawValue, requiresTrustedTarget: false, reply: { reply in
            let retention = reply.result?["retention"] as? [String: Any]
            limits.append(retention?["maxBytes"] as? Int ?? -1)
        })
    }
    wait { limits.count == 2 }
    precondition(limits == [9_007_199_254_740_991, 9_007_199_254_740_991])
    session.stop()
    wait { !session.isStarted }

    // Exercise the real Worker encoder failure through the queued Host
    // client as well as the independent frozen-receipt stream below.
    let terminalClient = BackendClient(process: a.worker)
    try terminalClient.start(scriptURL: a.entry,
        requirement: BackendProtocolRequirement(gameID: "reference_fixture",
            hostProtocolRange: BackendHostProtocolRange(exact: m[0]["protocolVersion"] as! Int),
            moduleProtocolVersion: m[0]["moduleProtocolVersion"] as! Int),
        onRequestStarted: { _, _ in }, onReply: { _ in },
        onProtocolMismatch: { _ in fatalError("unexpected protocol mismatch") },
        onStderr: { _ in }, onLog: { _ in }, onTermination: { _, _ in }, onClientError: { _, _ in })
    var connected: Bool?
    var terminal: BackendFailure?
    var rejected: BackendFailure?
    var completions: [Bool] = []
    terminalClient.send("connect", operation: "connect", completion: { connected = $0 })
    wait { connected != nil }
    precondition(connected == true)
    terminalClient.send("set_gold", body: .legacy(["probe": "unencodable", "value": 88]), operation: "typed",
        reply: { terminal = $0.failure; precondition($0.state == nil) },
        completion: { completions.append($0) })
    terminalClient.send("set_gold", body: .legacy(["value": 99]), operation: "queued",
        started: { fatalError("sent an unsafe write after terminal encoding failure") },
        failed: { rejected = $0 }, completion: { completions.append($0) })
    wait { completions.count == 2 && !terminalClient.isStarted }
    precondition(completions == [false, false] && terminal?.outcomeUnknown == true && terminal?.terminal == true)
    precondition(rejected?.code == "backend_cancelled" && rejected?.outcomeUnknown == false)
}


@main struct Main {
    @MainActor static func main() throws {
        let args = CommandLine.arguments
        if args.count == 5 {
            try exerciseSaves(Context(args[1], args[2]), Context(args[1], args[2]),
                              directory: URL(fileURLWithPath: args[4]))
            return
        }
        try exercise(args[1], args[2])
        // Independent worker lifetimes persist edits and preserve shortcut metadata
        // and Unicode names without an in-memory handoff.
        let original = Context(args[1], args[2])
        let successor = Context(args[1], args[2])
        let name = "测试档案"
        let chords: [String: Any] = ["_layoutVersion": 2, "toggleFeature": [
            "keyCode": 18, "modifiers": 6144, "keyLabel": "1"
        ]]
        try original.start()
        original.send("p1", "set_enabled", ["value": true])
        original.send("p2", "save_profile", ["name": name, "shortcuts": chords])
        wait { original.messages.count == 2 }
        precondition(original.messages.last?["ok"] as? Bool == true)
        original.stop()
        try successor.start()
        successor.send("s1", "load_profile", ["name": name])
        successor.send("s2", "disable_all")
        successor.send("s3", "save_profile", ["name": name])
        successor.send("s4", "diagnostics")
        wait { successor.messages.count == 4 }
        let loaded = successor.messages[0]["result"] as! [String: Any]
        precondition(loaded["enabled"] as? Bool == true && loaded["shortcuts"] as? NSDictionary == chords as NSDictionary)
        precondition(successor.messages[2]["ok"] as? Bool == true)
        let report = (successor.messages[3]["result"] as! [String: Any])["diagnostics"] as! [String: Any]
        let checks = report["checks"] as! [[String: Any]]
        let diagnosticReceipt = successor.messages[3]
        precondition(report["schemaVersion"] as? Int == 1 && report["gameID"] as? String == diagnosticReceipt["gameID"] as? String)
        precondition(report["protocolVersion"] as? Int == diagnosticReceipt["protocolVersion"] as? Int && report["moduleProtocolVersion"] as? Int == diagnosticReceipt["moduleProtocolVersion"] as? Int)
        precondition(report["backendVersion"] as? String != nil && report["generatedAt"] as? String != nil
                     && report["supportedBuild"] is NSNull && report["total"] as? Int == checks.count && report["passed"] as? Int == checks.count)
        precondition(checks.last?["detailArguments"] as? [String] == ["1"])
        successor.stop()
        try original.start()
        original.send("p3", "load_profile", ["name": name])
        original.send("p4", "delete_profile", ["name": name])
        wait { original.messages.count == 4 }
        let rollback = original.messages[2]["result"] as! [String: Any]
        precondition(rollback["enabled"] as? Bool == false && rollback["shortcuts"] as? NSDictionary == chords as NSDictionary)
        precondition(original.messages.last?["ok"] as? Bool == true)
        original.stop()
        // SIGTERM must reach adapter.close on an ordinary Host stop. An abrupt
        // death must release the OS lease while leaving the in-flight record intact.
        let scratch = URL(fileURLWithPath: args[3])
        let marker = scratch.appendingPathComponent("closed")
        let worker = Context(args[1], args[2])
        try worker.start()
        worker.send("normal", "status", ["probe": "lease", "root": scratch.path])
        wait { worker.messages.count == 1 }
        worker.stop()
        precondition(worker.status == 0 && FileManager.default.fileExists(atPath: marker.path))
        try FileManager.default.removeItem(at: marker)
        try worker.start()
        worker.send("lost", "set_gold", ["probe": "lose-mutation", "root": scratch.path])
        wait { worker.status != nil }
        precondition(worker.status == SIGKILL && !FileManager.default.fileExists(atPath: marker.path))
        try worker.start()
        worker.send("observe", "status", ["probe": "lease", "root": scratch.path])
        wait { worker.messages.count == 2 }
        let status = worker.messages[1]["result"] as! [String: Any]
        let receipt = status["pending"] as! [String: Any]
        precondition(receipt["outcome"] as? String == "unknown" && receipt["requestId"] as? String == "lost")
        worker.stop()
        precondition(worker.status == 0 && FileManager.default.fileExists(atPath: marker.path))
        print("reference_swift_worker_ok")
    }
}
