import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

private func pipeFailure(_ message: String) -> Never {
    fputs("FAIL: \(message)\n", stderr)
    exit(1)
}
private func waitUntil(_ predicate: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(4)
    while Date() < deadline {
        if predicate() { return true }
        RunLoop.current.run(until: Date().addingTimeInterval(0.01))
    }
    return predicate()
}

@MainActor
func checkPipeLifetime(python: String, worker: String) throws {
    let process = BackendProcess(executableURL: URL(fileURLWithPath: python), forceKillDelay: 0.1)
    var inheritedChildren = [Int32]()
    defer { for child in inheritedChildren { _ = kill(child, SIGKILL) } }

    // Reuse the same owner immediately after each termination. All callbacks must
    // belong to that start, with complete stdout/stderr preceding termination.
    var modes = ["exit", "inherited", "restart", "stop", "after-stop"]
    modes.insert("continuous", at: 3)
    for mode in modes {
        var messages = [[String: Any]]()
        var stderrText = ""
        var terminated = false
        var stopSent = false
        try process.start(
            scriptURL: URL(fileURLWithPath: worker), gameID: mode,
            onMessage: { message in
                if terminated { pipeFailure("stdout delivered after termination: \(mode)") }
                if message["mode"] as? String != mode { pipeFailure("stdout crossed process lifetime") }
                messages.append(message)
                if mode == "stop" && !stopSent {
                    stopSent = true
                    process.stop()
                }
            },
            onProtocolError: { pipeFailure($0) },
            onStderr: { message in
                if terminated { pipeFailure("stderr delivered after termination: \(mode)") }
                stderrText += message
            },
            onTermination: { status in
                if !stderrText.contains("tail-" + mode) { pipeFailure("stderr tail missing: \(mode)") }
                if mode == "inherited" || mode == "continuous" {
                    guard let child = messages.first?["child"] as? Int32 else { pipeFailure("child identity missing") }
                    inheritedChildren.append(child)
                    if kill(child, 0) != 0 { pipeFailure("inherited writer closed before termination") }
                } else if mode != "stop" {
                    if messages.compactMap({ $0["sequence"] as? Int }) != Array(0..<32) {
                        pipeFailure("rapid-exit stdout tail missing: \(mode)")
                    }
                }
                if status != (mode == "stop" ? SIGKILL : 7) { pipeFailure("unexpected termination status") }
                terminated = true
            }
        )
        if !waitUntil({ terminated }) { pipeFailure("termination blocked by pipe writer: \(mode)") }
        if process.isStarted { pipeFailure("old process still owned after termination") }
    }

    // Readers installed before a failed spawn must also unwind, without needing EOF
    // from the still-owned parent-side pipe writer.
    let missing = BackendProcess(executableURL: URL(fileURLWithPath: worker + ".missing"))
    do {
        try missing.start(scriptURL: URL(fileURLWithPath: worker), gameID: "missing",
            onMessage: { _ in pipeFailure("failed spawn produced a message") },
            onProtocolError: { pipeFailure($0) }, onStderr: { _ in },
            onTermination: { _ in pipeFailure("failed spawn reported termination") })
        pipeFailure("missing executable started")
    } catch {
        if missing.isStarted { pipeFailure("failed spawn retained process ownership") }
    }
    print("backend_pipe_lifetime_ok")
}

private func stdoutFailure(_ message: String) -> Never { fputs(message + "\n", stderr); exit(1) }

@MainActor
func checkStdoutOrdering(python: String, worker: String) throws {
    for seconds in [0, 0.000125, 1.25] {
        BackendOperationProfile.emit("host.units", id: "units", seconds: seconds, log: { print($0) })
    }
    let process = BackendProcess(executableURL: URL(fileURLWithPath: python))
    for mode in ["valid-invalid", "invalid-valid", "valid-valid", "file-invalid"] {
        var events: [String] = []
        try process.start(scriptURL: URL(fileURLWithPath: worker), gameID: mode,
            onMessage: { _ in events.append("valid") },
            onProtocolError: { _ in events.append("error") },
            onStderr: { _ in }, onTermination: { _ in events.append("exit") },
            onProfile: { print($0) })
        let deadline = Date().addingTimeInterval(5)
        while !events.contains("exit") && Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.005))
        }
        let expected = mode == "invalid-valid" ? ["error", "valid", "exit"] :
            mode == "file-invalid" ? ["valid", "error", "error", "exit"] :
            mode == "valid-valid" ? ["valid", "valid", "exit"] : ["valid", "error", "exit"]
        if events != expected { stdoutFailure("\(mode) reordered stdout: \(events)") }
    }
    print("backend_stdout_ordering_ok")
}

@main
struct BackendProcessLifecycle {
    @MainActor
    static func main() throws {
        let mode = CommandLine.arguments[1]
        let python = CommandLine.arguments[2]
        let worker = CommandLine.arguments[3]
        switch mode {
        case "pipe":
            try checkPipeLifetime(python: python, worker: worker)
        case "stdout":
            try checkStdoutOrdering(python: python, worker: worker)
        default:
            preconditionFailure("Unknown lifecycle case: \(mode)")
        }
    }
}
