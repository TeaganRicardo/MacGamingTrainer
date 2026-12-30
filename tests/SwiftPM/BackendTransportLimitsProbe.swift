import Foundation
@testable import TrainerCore
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

private func check(_ condition: @autoclosure () -> Bool, _ message: String) {
    if !condition() { fputs(message + "\n", stderr); exit(1) }
}
private func wait(_ message: String, seconds: TimeInterval = 8, until condition: () -> Bool) {
    let deadline = Date().addingTimeInterval(seconds)
    while !condition() && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
    check(condition(), message)
}
@MainActor
func checkLargeMessageLifecycle(args: [String]) throws {
    let folder = URL(fileURLWithPath: args[2])
    let process = BackendProcess(executableURL: URL(fileURLWithPath: args[1]), argumentsPrefix: ["-u"], forceKillDelay: 0.1)
    let client = BackendClient(process: process)
    var terminated = 0
    var terminalErrors = 0
    var admissionErrors = 0
    func start(_ name: String) throws {
        try client.start(scriptURL: folder.appendingPathComponent(name),
            requirement: BackendProtocolRequirement(gameID: "fixture", hostProtocolRange: BackendHostProtocolRange(exact: 6), moduleProtocolVersion: 1),
            onRequestStarted: { _, _ in }, onReply: { _ in },
            onProtocolMismatch: { _ in check(false, "unexpected protocol mismatch") },
            onStderr: { _ in }, onLog: { _ in }, onTermination: { _, _ in terminated += 1 },
            onClientError: { _, terminal in if terminal { terminalErrors += 1 } else { admissionErrors += 1 } })
    }
    func sessionDirectories() -> [String] {
        let lines = (try? String(contentsOf: folder.appendingPathComponent("sessions.jsonl"), encoding: .utf8)) ?? ""
        return lines.split(separator: "\n").compactMap {
            (try? JSONSerialization.jsonObject(with: Data($0.utf8), options: [.fragmentsAllowed])) as? String
        }
    }
    try start("worker.py")
    let numbers = [Double("1.2345678901234567e100")!,
                   Double(sign: .plus, exponent: 100, significand: 1),
                   Double(sign: .plus, exponent: 1023, significand: 1)]
    let numberBits = numbers.map { String($0.bitPattern, radix: 16) }
    let integerMetadata: [String: Any] = ["minimum": Int64.min, "signed": Int64.max, "unsigned": UInt64.max]
    func checkNumbers(_ result: [String: Any]?, _ path: String) {
        check(result?["numberBits"] as? [String] == numberBits,
              "\(path) outbound numeric JSON changed IEEE bits in Python")
        guard let echoed = result?["numbers"] as? [NSNumber], echoed.count == numbers.count else {
            check(false, "\(path) reply lost numeric values")
            return
        }
        for (index, value) in echoed.enumerated() {
            check(value.doubleValue.bitPattern == numbers[index].bitPattern,
                  "\(path) inbound numeric JSON changed IEEE bits at index \(index)")
        }
        check((result?["negativeZero"] as? NSNumber)?.doubleValue.bitPattern == (-0.0 as Double).bitPattern,
              "\(path) inbound numeric JSON lost negative zero")
        guard let integers = result?["integerMetadata"] as? [String: NSNumber] else {
            check(false, "\(path) integer metadata missing")
            return
        }
        check(integers["minimum"]?.stringValue == String(Int64.min)
              && integers["signed"]?.stringValue == String(Int64.max)
              && integers["unsigned"]?.stringValue == String(UInt64.max)
              && result?["integerTypes"] as? [Bool] == [true, true, true],
              "\(path) integer metadata rounded through Double")
        var detail = result?["detail"]
        for level in 0..<250 {
            let entries = (detail as? [String: Any])?["entries"] as? [Any]
            check(entries?.count == 2 && entries?[0] as? Int == level, "\(path) corrupted table \(level)")
            detail = entries?[1]
        }
        check((detail as? NSNumber)?.doubleValue.bitPattern == (-0.0 as Double).bitPattern,
              "\(path) nested numeric leaf lost its sign")
        let witness = result?["witnessContent"] as? [String: Any]
        let values = witness?["values"] as? [Any]
        check(witness?["n"] as? String == "0"
              && (witness?["s:n"] as? [String: String])?["n"] == "1"
              && witness?["\u{0301}key"] as? String == "\u{0301}value"
              && values?[0] as? Bool == true && values?[1] as? Bool == false
              && values?[2] is NSNull && values?[3] as? String == #"{"n":"0"}"#,
              "\(path) JSON witness collided with original strings/keys or changed Boolean/null")
    }
    let large = String(repeating: "完整 value\u{0}\n", count: 160_000)
    var largeDone: Bool?
    client.send("echo", body: .legacy(["payload": large, "numbers": numbers, "integerMetadata": integerMetadata]), operation: "large", timeout: 15,
                reply: { reply in
                    check(reply.result?["payload"] as? String == large, "large request/reply lost bytes")
                    check(reply.result?["calls"] as? Int == 1, "large request executed more than once")
                    checkNumbers(reply.result, "file result")
                    checkNumbers(reply.state, "file state")
                }, completion: { largeDone = $0 })
    wait("large message did not finish", seconds: 18) { largeDone != nil }
    check(largeDone == true && client.isRunning && terminalErrors == 0, "legal large edit terminated its worker")
    let firstSession = sessionDirectories().first!
    wait("consumed private payload files remained") {
        ((try? FileManager.default.contentsOfDirectory(atPath: firstSession)) ?? []).allSatisfy { !$0.hasPrefix("payload-") }
    }

    var invalidDone: Bool?
    var followingDone: Bool?
    client.send("invalid", body: .legacy(["value": Double.nan]), operation: "invalid", completion: { invalidDone = $0 })
    client.send("after-invalid", body: .legacy(["numbers": numbers, "integerMetadata": integerMetadata]), operation: "after-invalid", reply: { reply in
        check(reply.result?["calls"] as? Int == 2, "invalid encoding crossed the request boundary or worker restarted")
        checkNumbers(reply.result, "inline result")
        checkNumbers(reply.state, "inline state")
    }, completion: { followingDone = $0 })
    wait("known admission failure did not release the queue") { invalidDone != nil && followingDone != nil }
    check(invalidDone == false && followingDone == true && admissionErrors == 1 && terminalErrors == 0,
          "known encoding failure destroyed the worker or lost a queued request")
    // Real Core Save DTOs use the same FIFO in both framing modes without a
    // compatibility dictionary. A typed encode failure must remain unsent.
    let limits = TrainerSaveRequest.retention(maxCount: 3, maxBytes: 9_007_199_254_740_991).wire
    let backup = TrainerSaveRequest.backup(name: large).wire
    struct InvalidTypedParameters: Codable, Sendable { let number: Double }
    var typedEvents: [String] = []
    client.send(limits.command.rawValue, body: .typed(BackendTypedParameters(limits.params)), operation: "typed-inline",
        reply: { reply in
            check(reply.projectedResult == nil && reply.deferredBody != nil,
                  "typed Core Save reply eagerly constructed a legacy object")
            let received = reply.result?["received"] as? [String: Any]
            check(reply.result?["fileBacked"] as? Bool == false && reply.result?["calls"] as? Int == 3
                && Set(received?.keys.map { $0 } ?? []) == ["maxCount", "maxBytes"]
                && received?["maxCount"] as? Int == 3
                && (received?["maxBytes"] as? NSNumber)?.stringValue == "9007199254740991",
                "inline typed Save request changed its flat body, exact count, omitted fields or order")
        }, completion: { typedEvents.append($0 ? "inline" : "inline-failed") })
    client.send("typed-invalid", body: .typed(BackendTypedParameters(InvalidTypedParameters(number: .nan))),
        operation: "typed-invalid", reply: { _ in check(false, "invalid typed request reached the peer") },
        failed: { failure in
            check(failure.code == "backend_send_failed" && !failure.outcomeUnknown,
                  "a known typed encode failure was reported as outcome unknown")
        }, completion: { typedEvents.append($0 ? "invalid-sent" : "invalid") })
    client.send(backup.command.rawValue, body: .typed(BackendTypedParameters(backup.params)), operation: "typed-file", timeout: 15,
        reply: { reply in
            check(reply.projectedResult == nil && reply.deferredBody != nil,
                  "typed file-backed Core Save reply eagerly constructed a legacy object")
            let received = reply.result?["received"] as? [String: Any]
            check(reply.result?["fileBacked"] as? Bool == true && reply.result?["calls"] as? Int == 4
                && received?.keys.count == 1 && received?["name"] as? String == large,
                "typed file-frame request lost its exact UTF-8 body, omission or queue order")
        }, completion: { typedEvents.append($0 ? "file" : "file-failed") })
    check(client.queuedRequestCount == 2, "typed writes did not wait behind the same FIFO")
    wait("typed requests did not settle", seconds: 18) { typedEvents.count == 3 }
    check(typedEvents == ["inline", "invalid", "file"] && admissionErrors == 2 && terminalErrors == 0,
          "typed encode rejection changed the queue or restarted its worker")
    wait("typed payload file was not consumed") {
        ((try? FileManager.default.contentsOfDirectory(atPath: firstSession)) ?? []).allSatisfy { !$0.hasPrefix("payload-") }
    }
    client.stop()
    wait("first worker did not stop") { !client.isStarted }
    wait("first worker session directory was not reclaimed") { !FileManager.default.fileExists(atPath: firstSession) }

    try start("blocked.py")
    var blockedGreeting: Bool?
    client.sendHello { blockedGreeting = $0 }
    wait("blocked worker did not greet") { blockedGreeting != nil }
    check(blockedGreeting == true, "blocked worker's greeting failed")
    wait("blocked worker was not ready") { FileManager.default.fileExists(atPath: folder.appendingPathComponent("ready").path) }
    let blockedSession = sessionDirectories().last!
    let child = Int32(try String(contentsOf: folder.appendingPathComponent("child"), encoding: .utf8))!
    var timeoutDone: Bool?
    var cancelledDone: Bool?
    var mainStayedResponsive = false
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) { mainStayedResponsive = true }
    // Below the inline threshold, but larger than the unconsumed pipe.
    client.send("blocked", body: .legacy(["payload": String(repeating: "x", count: 60_000)]),
                operation: "blocked", timeout: 0.2, completion: { timeoutDone = $0 })
    client.send("cancelled", operation: "cancelled", completion: { cancelledDone = $0 })
    wait("request deadline did not cover the blocked pipe write", seconds: 4) { !client.isStarted }
    check(mainStayedResponsive && timeoutDone == false && cancelledDone == false && terminalErrors == 1,
          "blocked write stalled main or did not cancel its original request queue")

    try start("worker.py")
    var finalDone: Bool?
    client.send("new-worker", body: .legacy(["payload": large]), operation: "new-worker", timeout: 15,
                reply: { reply in
                    check(reply.result?["payload"] as? String == large && reply.result?["calls"] as? Int == 1,
                          "old writer or callback crossed into the replacement worker")
                }, completion: { finalDone = $0 })
    wait("replacement worker did not finish its independent request", seconds: 18) { finalDone != nil }
    let finalSession = sessionDirectories().last!
    check(finalDone == true && finalSession != blockedSession && finalSession != firstSession,
          "replacement worker reused a prior session directory")
    wait("blocked worker session outlived its completed write") { !FileManager.default.fileExists(atPath: blockedSession) }
    check(kill(child, 0) == 0, "fixture did not retain original stdin through worker cancellation")
    client.stop()
    wait("replacement worker did not stop") { !client.isStarted }
    wait("replacement directory was not reclaimed") { !FileManager.default.fileExists(atPath: finalSession) }
    check(terminated == 3, "worker termination callback identity changed")
    for invalid in ["overflow", "nan", "infinity", "key", "utf8", "string", "duplicate-inline", "duplicate-file", "file-length"] {
        try start("invalid-\(invalid).py")
        let priorErrors = terminalErrors
        var invalidReplyDone: Bool?
        var activeFailure: BackendFailure?
        var queuedFailure: BackendFailure?
        client.send("invalid-reply", operation: "invalid-reply", reply: { _ in
            check(false, "invalid \(invalid) JSON reached the reply callback")
        }, failed: { activeFailure = $0 }, completion: { invalidReplyDone = $0 })
        client.send("not-sent", operation: "not-sent",
                    started: { check(false, "queued write crossed the malformed receipt") },
                    failed: { queuedFailure = $0 })
        wait("invalid \(invalid) JSON did not terminate its original worker") { !client.isStarted }
        check(invalidReplyDone == false && terminalErrors == priorErrors + 1,
              "invalid \(invalid) JSON lost its visible terminal error")
        check(activeFailure?.code == "backend_protocol_error" && activeFailure?.outcomeUnknown == true
              && queuedFailure?.code == "backend_cancelled" && queuedFailure?.outcomeUnknown == false,
              "invalid \(invalid) JSON did not distinguish the active write from unsent work")
        if invalid == "file-length" {
            check(activeFailure?.diagnostic?.contains("Invalid private message descriptor.") == true,
                  "an integral floating token was not rejected at the descriptor boundary")
        }
    }
    print("backend_large_message_lifecycle_ok")
}
