import Foundation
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
            expectation: BackendProtocolExpectation(gameID: "fixture", hostProtocolVersion: 6, moduleProtocolVersion: 1),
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
    client.send("echo", params: ["payload": large, "numbers": numbers, "integerMetadata": integerMetadata], operation: "large", timeout: 15,
                reply: { reply in
                    check(reply.result?["payload"] as? String == large, "large request/reply lost bytes")
                    check(reply.result?["calls"] as? Int == 1, "large request executed more than once")
                    checkNumbers(reply.result, "file payload")
                }, completion: { largeDone = $0 })
    wait("large message did not finish", seconds: 18) { largeDone != nil }
    check(largeDone == true && client.isRunning && terminalErrors == 0, "legal large edit terminated its worker")
    let firstSession = sessionDirectories().first!
    wait("consumed private payload files remained") {
        ((try? FileManager.default.contentsOfDirectory(atPath: firstSession)) ?? []).allSatisfy { !$0.hasPrefix("payload-") }
    }

    var invalidDone: Bool?
    var followingDone: Bool?
    client.send("invalid", params: ["value": Double.nan], operation: "invalid", completion: { invalidDone = $0 })
    client.send("after-invalid", params: ["numbers": numbers, "integerMetadata": integerMetadata], operation: "after-invalid", reply: { reply in
        check(reply.result?["calls"] as? Int == 2, "invalid encoding crossed the request boundary or worker restarted")
        checkNumbers(reply.result, "inline payload")
    }, completion: { followingDone = $0 })
    wait("known admission failure did not release the queue") { invalidDone != nil && followingDone != nil }
    check(invalidDone == false && followingDone == true && admissionErrors == 1 && terminalErrors == 0,
          "known encoding failure destroyed the worker or lost a queued request")
    client.stop()
    wait("first worker did not stop") { !client.isStarted }
    wait("first worker session directory was not reclaimed") { !FileManager.default.fileExists(atPath: firstSession) }

    try start("blocked.py")
    wait("blocked worker was not ready") { FileManager.default.fileExists(atPath: folder.appendingPathComponent("ready").path) }
    let blockedSession = sessionDirectories().last!
    let child = Int32(try String(contentsOf: folder.appendingPathComponent("child"), encoding: .utf8))!
    var timeoutDone: Bool?
    var cancelledDone: Bool?
    var mainStayedResponsive = false
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) { mainStayedResponsive = true }
    // Below the inline threshold, but larger than the unconsumed pipe.
    client.send("blocked", params: ["payload": String(repeating: "x", count: 60_000)],
                operation: "blocked", timeout: 0.2, completion: { timeoutDone = $0 })
    client.send("cancelled", operation: "cancelled", completion: { cancelledDone = $0 })
    wait("request deadline did not cover the blocked pipe write", seconds: 4) { !client.isStarted }
    check(mainStayedResponsive && timeoutDone == false && cancelledDone == false && terminalErrors == 1,
          "blocked write stalled main or did not cancel its original request queue")

    try start("worker.py")
    var finalDone: Bool?
    client.send("new-worker", params: ["payload": large], operation: "new-worker", timeout: 15,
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
    for invalid in ["overflow", "nan", "infinity", "key", "utf8", "string", "duplicate-inline", "duplicate-file"] {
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
    }
    print("backend_large_message_lifecycle_ok")
}

@MainActor
func checkStderrBackpressure(args: [String]) throws {
    guard args.count == 3 else { fail("expected python + worker") }
    let process = BackendProcess(
        executableURL: URL(fileURLWithPath: args[1]),
        argumentsPrefix: ["-u"],
        maxStdoutBufferBytes: 1_048_576,
        maxStderrBufferBytes: 65_536,
        forceKillDelay: 0.10
    )

    var deliveredBytes = 0
    var callbackCount = 0
    var sawOverflowMarker = false
    var terminated = false

    try process.start(
        scriptURL: URL(fileURLWithPath: args[2]),
        gameID: "stderr-fixture",
        onMessage: { _ in },
        onProtocolError: { _ in },
        onStderr: { message in
            callbackCount += 1
            deliveredBytes += message.utf8.count
            if message.contains("stderr overflow droppedBytes=") {
                sawOverflowMarker = true
            }
        },
        onTermination: { _ in terminated = true }
    )

    // Intentionally block the main queue while the child emits a multi-megabyte
    // burst. BackendProcess must coalesce and bound pending stderr rather than
    // enqueueing one unbounded main-thread closure per pipe read.
    Thread.sleep(forTimeInterval: 1.0)

    // Diagnostics export runs on the main thread. An explicit flush must be able
    // to drain the stderr queue before the normal scheduled main-thread delivery.
    process.flushStderr { message in
        callbackCount += 1
        deliveredBytes += message.utf8.count
        if message.contains("stderr overflow droppedBytes=") {
            sawOverflowMarker = true
        }
    }
    if callbackCount != 1 { fail("explicit stderr flush did not deliver exactly once") }

    let deadline = Date().addingTimeInterval(3.0)
    while Date() < deadline && !terminated {
        RunLoop.current.run(until: Date().addingTimeInterval(0.01))
    }
    if !terminated { fail("stderr fixture did not terminate") }
    if deliveredBytes > 70_000 {
        fail("pending stderr exceeded configured bound: \(deliveredBytes)")
    }
    if callbackCount > 2 {
        fail("stderr burst was not coalesced: callbacks=\(callbackCount)")
    }
    if !sawOverflowMarker {
        fail("stderr truncation was not made explicit")
    }

    print("backend_stderr_backpressure_ok")
}
