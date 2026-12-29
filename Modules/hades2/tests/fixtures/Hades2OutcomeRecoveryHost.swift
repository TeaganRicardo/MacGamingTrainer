
let args = CommandLine.arguments
precondition(args.count == 10, "host python wrapper worker manifest hostProtocol moduleProtocol gameDir gamePID scene")
let gameDirectory = URL(fileURLWithPath: args[7], isDirectory: true)
let gamePID: Int? = Int(args[8])
let scene = args[9]
func note(_ text: String) {
    print("host \(text)")
    fflush(stdout)
}
func spin(_ seconds: TimeInterval, until done: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(seconds)
    while !done() && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
    return done()
}
final class Outcome {
    let command: String
    var started = false
    var completed = false
    var ok = false
    var code: String?
    var unknown = false
    var result: [String: Any]?
    init(_ command: String) { self.command = command }
    var row: [String: Any] {
        ["command": command, "started": started, "completed": completed, "ok": ok, "code": code ?? "none",
         "unknown": unknown, "status": result?["status"] as? String ?? "none"]
    }
}

let process = BackendProcess(executableURL: URL(fileURLWithPath: args[1]), argumentsPrefix: ["-I", "-u", args[2], args[3]])
let session = TrainerBackendSession(client: BackendClient(process: process))
var recoveryLogs: [String] = []
try session.start(
    descriptor: GameModuleDescriptor(id: "hades2", displayName: "", targetProcessName: "", targetBundleIdentifier: "",
                                     expectedHostProtocolVersion: Int(args[5])!,
                                     expectedModuleProtocolVersion: Int(args[6])!, supportsSaveManagement: false),
    recoversLostOutcomes: true,
    backendScriptURL: URL(fileURLWithPath: args[4]),
    applyPayload: { _ in },
    resetGameState: {},
    log: { text in
        if text.hasPrefix("Outcome recovery") { recoveryLogs.append(text) }
        note("log \(text)")
    },
    backendLog: { note("backend \($0)") },
    targetPresence: { (running: true, pid: gamePID) }
)
func issue(_ command: String, _ params: [String: Any] = [:], timeout: TimeInterval, trusted: Bool,
           wait: TimeInterval) -> Outcome {
    let outcome = Outcome(command)
    session.send(command, params: params, operation: command, timeout: timeout, requiresTrustedTarget: trusted,
        started: { outcome.started = true },
        reply: { reply in
            outcome.ok = reply.success
            outcome.code = reply.failure?.code
            outcome.unknown = reply.failure?.outcomeUnknown ?? false
            outcome.result = reply.success ? reply.result : reply.state
        },
        failed: { failure in
            if outcome.code == nil { outcome.code = failure.code }
            outcome.unknown = outcome.unknown || failure.outcomeUnknown
        },
        completion: { _ in outcome.completed = true })
    _ = spin(wait, until: { outcome.completed })
    note("completed \(outcome.row)")
    return outcome
}

let connect = issue("connect", ["probeRuntime": true], timeout: 90, trusted: true, wait: 100)
let ready = issue("status", timeout: 30, trusted: true, wait: 35)
if !connect.ok || !ready.ok {
    note("the game did not connect")
    exit(3)
}

// The stand-in loses the Worker during execution or the wrapper drops its completed reply.
try Data(scene.utf8).write(to: gameDirectory.appendingPathComponent("scene.txt"))
let lost = issue(COMMAND, [:], timeout: 6, trusted: true, wait: 10)
let recovered = spin(60, until: {
    !recoveryLogs.isEmpty && session.currentStatus.backendAvailable && !session.currentStatus.busy
})
let afterRecovery = session.currentStatus
note("recovery \(recoveryLogs) status=\(afterRecovery)")

let followConnect = issue("connect", ["probeRuntime": true], timeout: 90, trusted: true, wait: 100)
let followStatus = issue("status", timeout: 30, trusted: true, wait: 35)
let scan = issue("scan", timeout: 40, trusted: false, wait: 45)

let summary: [String: Any] = [
    "lost": lost.row,
    "recovered": recovered,
    "recoveryLogs": recoveryLogs,
    "requiresTargetRestart": afterRecovery.requiresTargetRestart,
    "errorCode": afterRecovery.errorCode ?? "none",
    "unresolvedOutcome": afterRecovery.unresolvedOutcome?.key ?? "none",
    "unresolvedAction": afterRecovery.unresolvedOutcome?.action?.key ?? "none",
    "followConnect": followConnect.row,
    "followStatus": followStatus.row,
    "scan": scan.row,
]
let encoded = try JSONSerialization.data(withJSONObject: summary, options: [.sortedKeys])
print("OUTCOME_RECOVERY_SUMMARY " + String(decoding: encoded, as: UTF8.self))
session.beginTermination()
session.stop()
_ = spin(5, until: { !session.isStarted })
print("hades2_outcome_recovery_fixture_done")
