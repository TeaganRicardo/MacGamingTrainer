
let args = CommandLine.arguments
precondition(args.count == 11, "host python relay worker manifest hostProtocol moduleProtocol gameDir gamePID statusTimeout scanTimeout")
let gameDirectory = URL(fileURLWithPath: args[7], isDirectory: true)
let gamePID: Int? = Int(args[8])
let statusTimeout = TimeInterval(args[9])!
let scanTimeout = TimeInterval(args[10])!
func now() -> Double { Date().timeIntervalSince1970 }
func note(_ text: String) {
    print("host \(String(format: "%.3f", now())) \(text)")
    fflush(stdout)
}
func spin(_ seconds: TimeInterval, until done: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(seconds)
    while !done() && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
    return done()
}
final class Outcome {
    let command: String
    var dispatched: Double?
    var completed: Double?
    var source = "none"
    var code: String?
    var unknown = false
    var ok = false
    init(_ command: String) { self.command = command }
    func row(since origin: Double) -> [String: Any] {
        func relative(_ time: Double?) -> Any {
            guard let time = time else { return NSNull() }
            return time - origin
        }
        return ["command": command, "dispatched": relative(dispatched), "completed": relative(completed),
                "source": source, "code": code ?? "none", "unknown": unknown, "ok": ok]
    }
}

let process = BackendProcess(executableURL: URL(fileURLWithPath: args[1]), argumentsPrefix: ["-I", "-u", args[2], args[3]])
let session = TrainerBackendSession(client: BackendClient(process: process))
var backendExits: [Double] = []
try session.start(
    descriptor: GameModuleDescriptor(id: "hades2", displayName: "", targetProcessName: "", targetBundleIdentifier: "",
                                     expectedHostProtocolVersion: Int(args[5])!,
                                     expectedModuleProtocolVersion: Int(args[6])!, supportsSaveManagement: false),
    backendScriptURL: URL(fileURLWithPath: args[4]),
    applyPayload: { _ in },
    resetGameState: {},
    log: { note("log \($0)") },
    backendLog: { text in
        if text.contains("Backend exited status=") { backendExits.append(now()) }
        note("backend \(text)")
    },
    targetPresence: { (running: true, pid: gamePID) }
)
func issue(_ command: String, _ params: [String: Any] = [:], timeout: TimeInterval, trusted: Bool) -> Outcome {
    let outcome = Outcome(command)
    session.send(command, params: params, operation: command, timeout: timeout, requiresTrustedTarget: trusted,
        started: {
            outcome.dispatched = now()
            note("dispatched \(command)")
        },
        reply: { reply in
            outcome.source = "worker"
            outcome.ok = reply.success
            outcome.code = reply.failure?.code
            outcome.unknown = reply.failure?.outcomeUnknown ?? false
        },
        failed: { failure in
            guard outcome.source == "none" else { return }
            outcome.source = "host"
            outcome.code = failure.code
            outcome.unknown = failure.outcomeUnknown
        },
        completion: { ok in
            outcome.completed = now()
            note("completed \(command) ok=\(ok) source=\(outcome.source) code=\(outcome.code ?? "none") unknown=\(outcome.unknown)")
        })
    return outcome
}

let connect = issue("connect", ["probeRuntime": true], timeout: 90, trusted: true)
if !spin(100, until: { connect.completed != nil }) || !connect.ok {
    note("connect did not succeed: \(connect.row(since: 0))")
    exit(3)
}
let warm = issue("status", timeout: statusTimeout, trusted: true)
if !spin(statusTimeout + 5, until: { warm.completed != nil }) || !warm.ok {
    note("warm status did not succeed: \(warm.row(since: 0))")
    exit(3)
}

// The game claims the next status and keeps running it past the Host deadline.
try Data("hang-once".utf8).write(to: gameDirectory.appendingPathComponent("scene.txt"))
let origin = now()
note("scenario start")
let first = issue("status", timeout: statusTimeout, trusted: true)
let second = issue("scan", timeout: scanTimeout, trusted: false)
precondition(second.dispatched == nil, "independent scan was never queued")
_ = spin(statusTimeout + 15, until: { first.completed != nil && second.completed != nil })

// Let the game finish the claimed command, then ask again: nothing may run it a second time.
let eval = gameDirectory.appendingPathComponent("eval.log")
// Both responses must have arrived and the deadline must actually have
// elapsed before releasing the still-running command.
guard first.completed != nil, second.completed != nil,
      spin(statusTimeout, until: { now() - origin > statusTimeout }),
      let beforeRelease = try? String(contentsOf: eval, encoding: .utf8),
      beforeRelease.contains("mode=claim-hang-once "), !beforeRelease.contains("mode=hang-once ") else {
    note("the claim was not outstanding past the Host deadline")
    exit(4)
}
try Data().write(to: gameDirectory.appendingPathComponent("release-status"))
guard spin(45, until: { ((try? String(contentsOf: eval, encoding: .utf8)) ?? "").contains("mode=hang-once ") }) else {
    note("the game never finished the claimed status")
    exit(4)
}
let gameFinished = now() - origin
// Require a fresh independent reply after the game finishes. Count exits
// through that reply instead of waiting an arbitrary extra second.
let followStatus = issue("status", timeout: statusTimeout, trusted: true)
_ = spin(statusTimeout + 5, until: { followStatus.completed != nil })
let followScan = issue("scan", timeout: scanTimeout, trusted: false)
_ = spin(scanTimeout + 5, until: { followScan.completed != nil })

let summary: [String: Any] = [
    "delaySeconds": Double(ProcessInfo.processInfo.environment["MGT_DELIVERY_DELAY_SECONDS"] ?? "") ?? -1,
    "statusTimeout": statusTimeout,
    "origin": origin,
    "first": first.row(since: origin),
    "second": second.row(since: origin),
    "followStatus": followStatus.row(since: origin),
    "followScan": followScan.row(since: origin),
    "gameFinished": gameFinished,
    "backendExitsDuringScenario": backendExits.count,
    "backendExits": backendExits.map { $0 - origin },
]
let encoded = try JSONSerialization.data(withJSONObject: summary, options: [.sortedKeys])
print("DELIVERY_DELAY_SUMMARY " + String(decoding: encoded, as: UTF8.self))
note("stopping")
session.beginTermination()
session.stop()
_ = spin(5, until: { !session.isStarted })
print("hades2_host_delivery_delay_fixture_done")
