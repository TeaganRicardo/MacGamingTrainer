import Foundation
import XCTest
@testable import TrainerCore

private let transportRequestTimeout: TimeInterval = 6.0
private let transportWaitBudget: TimeInterval = 4.0

@MainActor
private func transportWait(_ seconds: TimeInterval, _ predicate: () -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
        if predicate() { return true }
        try? await Task.sleep(nanoseconds: 10_000_000)
    }
    return predicate()
}

@MainActor
private final class Probe {
    let client: BackendClient
    var replies: [String] = []
    var failures: [BackendFailure] = []
    var mismatches: [BackendFailure] = []
    var terminations: [Int32] = []
    var completions: [String: [Bool]] = [:]

    init(worker: URL, game: String, maxBuffer: Int = 1_048_576, queueDepth: Int = 64) throws {
        let process = BackendProcess(
            executableURL: URL(fileURLWithPath: "/usr/bin/env"),
            argumentsPrefix: ["python3", "-u"],
            maxStdoutBufferBytes: maxBuffer,
            forceKillDelay: 0.10
        )
        client = BackendClient(process: process, maxQueueDepth: queueDepth)
        try client.start(
            scriptURL: worker,
            expectation: BackendProtocolExpectation(gameID: game, hostProtocolVersion: 6, moduleProtocolVersion: 1),
            onRequestStarted: { _, _ in },
            onReply: { [weak self] reply in self?.replies.append(reply.command) },
            onProtocolMismatch: { [weak self] failure in self?.mismatches.append(failure) },
            onStderr: { _ in },
            onLog: { _ in },
            onTermination: { [weak self] status, _ in self?.terminations.append(status) },
            onClientError: { [weak self] failure, _ in self?.failures.append(failure) }
        )
    }

    func send(_ command: String, timeout: TimeInterval = transportRequestTimeout, completion: ((Bool) -> Void)? = nil) {
        client.send(command, operation: command, timeout: timeout, completion: completion)
    }

    func stopAndWait() async {
        client.stop()
        _ = await transportWait(transportWaitBudget) { !self.client.isStarted }
    }
}

final class BackendTransportTests: XCTestCase {
    @MainActor
    func testTimeoutStopsAnUnresponsivePeer() async throws {
        // A hung worker must time out, fail the request, stop, and eventually be killed
        // even though the child explicitly ignores SIGTERM.
        let worker = try XCTUnwrap(Bundle.module.url(forResource: "backend_client_peer", withExtension: "py", subdirectory: "Fixtures"))
        let p = try Probe(worker: worker, game: "timeout")
        defer { p.client.stop() }
        var result: Bool? = nil
        p.send("hang", timeout: 0.15) { result = $0 }
        if !(await transportWait(transportWaitBudget, { result != nil && !p.terminations.isEmpty })) { XCTFail("timeout did not resolve/terminate"); return }
        if result != false { XCTFail("timeout completion must be false"); return }
        if !p.failures.contains(where: { $0.code == "backend_timeout" }) { XCTFail("timeout failure identity missing"); return }
        if p.client.isStarted { XCTFail("timed-out backend still marked started"); return }
    }

    @MainActor
    func testStopSettlesActiveAndQueuedRequestsExactlyOnce() async throws {
        // Stop before the deadline task has a turn. The active write has an
        // unknown outcome, the queued write was never sent, and neither callback
        // can fire a second time when the former deadline passes.
        let worker = try XCTUnwrap(Bundle.module.url(forResource: "backend_client_peer", withExtension: "py", subdirectory: "Fixtures"))
        let p = try Probe(worker: worker, game: "timeout")
        defer { p.client.stop() }
        // Establish compatibility first: this case verifies cancellation of a
        // business command already dispatched, not the unsent handshake queue.
        var greeted: Bool?
        p.client.sendHello { greeted = $0 }
        let ready = await transportWait(transportWaitBudget) { greeted != nil }
        XCTAssertTrue(ready)
        XCTAssertEqual(greeted, true)
        var events: [String] = []
        for command in ["active", "queued"] {
            p.client.send(command, operation: command, timeout: 0.10,
                failed: { events.append($0.outcomeUnknown ? "unknown" : $0.code) },
                completion: { events.append($0 ? "unexpected-success" : command) })
        }
        await p.stopAndWait()
        _ = await transportWait(0.15) { p.failures.count > 1 }
        if events != ["unknown", "active", "backend_cancelled", "queued"]
            || p.failures.map({ $0.code }) != ["backend_interrupted"] || p.terminations.count != 1 {
            XCTFail("stop lost request ownership or a deadline fired after cancellation"); return
        }
    }

    @MainActor
    func testMalformedStdoutFailsWithoutWaitingForTheRequestDeadline() async throws {
        // Malformed stdout must fail immediately instead of leaving current busy until timeout.
        let worker = try XCTUnwrap(Bundle.module.url(forResource: "backend_client_peer", withExtension: "py", subdirectory: "Fixtures"))
        let p = try Probe(worker: worker, game: "malformed")
        defer { p.client.stop() }
        var result: Bool? = nil
        p.send("bad", timeout: transportRequestTimeout) { result = $0 }
        if !(await transportWait(transportWaitBudget, { result != nil && !p.terminations.isEmpty })) { XCTFail("malformed stdout did not fail"); return }
        if result != false || !p.failures.contains(where: { $0.code == "backend_protocol_error" }) { XCTFail("malformed stdout semantics wrong"); return }
    }

    @MainActor
    func testProtocolMismatchKeepsVersionDetailDiagnosticOnly() async throws {
        // Protocol mismatch has a stable identity and keeps version detail diagnostic-only.
        let worker = try XCTUnwrap(Bundle.module.url(forResource: "backend_client_peer", withExtension: "py", subdirectory: "Fixtures"))
        let p = try Probe(worker: worker, game: "mismatch")
        defer { p.client.stop() }
        var result: Bool? = nil
        p.send("probe", timeout: transportRequestTimeout) { result = $0 }
        if !(await transportWait(transportWaitBudget, { result != nil && !p.mismatches.isEmpty })) { XCTFail("protocol mismatch did not resolve"); return }
        if result != false { XCTFail("protocol mismatch completion must fail"); return }
        guard let mismatch = p.mismatches.first else { XCTFail("protocol mismatch failure missing"); return }
        if mismatch.code != "protocol_mismatch" { XCTFail("protocol mismatch identity changed"); return }
        XCTAssertTrue(mismatch.outcomeUnknown, "a mismatch after business dispatch still has an unknown outcome")
        XCTAssertNotNil(p.client.lastDispatchedRequestID, "business mismatch fixture must reach the business command")
        if mismatch.presentation.contains("99") || mismatch.presentation.contains("v6") {
            XCTFail("protocol version detail leaked into user presentation"); return
        }
        if !(mismatch.diagnostic?.contains("99") ?? false) || !(mismatch.diagnostic?.contains("v6") ?? false) {
            XCTFail("protocol mismatch diagnostic detail missing"); return
        }
    }

    @MainActor
    func testOfflineDiagnosticSummaryLeavesOpaqueReportUntouched() async throws {
        let worker = try XCTUnwrap(Bundle.module.url(forResource: "backend_client_peer", withExtension: "py", subdirectory: "Fixtures"))
        for mode in ["nested", "flat", "legacy"] {
            let probe = try Probe(worker: worker, game: "offline-diagnostics-\(mode)")
            var receipt: BackendReply?
            probe.client.send("diagnostics", operation: "diagnostics", reply: { receipt = $0 })
            let completed = await transportWait(transportWaitBudget) { receipt != nil }
            await probe.stopAndWait()
            XCTAssertTrue(completed)
            let result = try XCTUnwrap(receipt)
            XCTAssertTrue(result.success)
            let summary = mode == "flat" ? result.decodeManagementResult(BackendDiagnosticSummary.self)
                : result.decodeManagementResult(BackendDiagnosticSummary.Nested.self)?.diagnostics
            // Legacy rows remain typed with an empty ID; Core synthesizes
            // presentation identity without adding an ID to the raw evidence.
            let check = try XCTUnwrap(summary?.checks.first)
            XCTAssertEqual(summary?.checks.count, 1)
            XCTAssertEqual(check.id, mode == "legacy" ? "" : "profile_store")
            XCTAssertEqual(check.name, "profile.label")
            XCTAssertEqual(check.status, "unknown")
            XCTAssertEqual(check.detailArguments, ["2"])
            let raw = try XCTUnwrap(mode == "flat" ? result.result : result.result?["diagnostics"] as? [String: Any])
            let rows = try XCTUnwrap(raw["checks"] as? [[String: Any]])
            XCTAssertEqual(rows.count, 1)
            XCTAssertEqual(rows.first?["id"] as? String, mode == "legacy" ? nil : "profile_store")
            XCTAssertEqual(rows.first?["detail"] as? String, "profile.detail")
            let opaque = try XCTUnwrap(raw["opaque"] as? [String: Any])
            XCTAssertEqual(raw["total"] as? Int, 1)
            XCTAssertEqual((opaque["exact"] as? NSNumber)?.stringValue, "9007199254740993")
            XCTAssertTrue(opaque["kept"] is NSNull)
        }
    }

    @MainActor
    func testMixedProfileMetadataKeepsOpaqueObservationAndLegacyFallback() async throws {
        let worker = try XCTUnwrap(Bundle.module.url(forResource: "backend_client_peer", withExtension: "py", subdirectory: "Fixtures"))
        for form in ["typed", "legacy"] {
            let probe = try Probe(worker: worker, game: "mixed-profile-\(form)")
            var receipt: BackendReply?
            probe.client.send("load_profile", operation: "load_profile", reply: { receipt = $0 })
            let completed = await transportWait(transportWaitBudget) { receipt != nil }
            await probe.stopAndWait()
            XCTAssertTrue(completed)
            let reply = try XCTUnwrap(receipt)
            XCTAssertTrue(reply.success)
            guard case .process(42) = reply.targetScope else { return XCTFail("Profile load lost its target scope") }
            let payload = try XCTUnwrap(reply.result)
            XCTAssertEqual(payload["connected"] as? Bool, true)
            XCTAssertEqual(((payload["opaque"] as? [String: Any])?["value"] as? NSNumber)?.stringValue, "9007199254740993")
            let metadata = reply.decodeManagementResult(BackendProfileLoadMetadata.self)
            if form == "legacy" {
                XCTAssertNil(metadata, "An older shortcut shape must continue through the legacy display path")
                XCTAssertEqual(payload["shortcuts"] as? String, "older uninterpreted shortcut value")
            } else {
                XCTAssertEqual(metadata?.profiles?.map(\.id), ["", "fixture"])
                let future = try XCTUnwrap(metadata?.shortcutPayload(from: payload)?["future"] as? [Any])
                XCTAssertEqual((future.first as? NSNumber)?.stringValue, "18446744073709551615")
                XCTAssertEqual(future.count, 3)
                XCTAssertTrue(future.dropFirst().first is NSNull)
                XCTAssertEqual((future.last as? NSNumber)?.doubleValue.bitPattern, (-0.0 as Double).bitPattern)
            }
        }
    }

    @MainActor
    func testDevelopmentGreetingChecksLegacyVersionOneBody() async throws {
        // A valid envelope alone cannot establish compatibility.
        let worker = try XCTUnwrap(Bundle.module.url(forResource: "backend_client_peer", withExtension: "py", subdirectory: "Fixtures"))
        for (game, succeeds) in [("hello-v1", true), ("hello-empty", false), ("hello-invalid-version", false),
                                 ("hello-body-mismatch", false), ("hello-wrong-module", false),
                                 ("hello-null-game", false), ("hello-blank-version", false)] {
            let probe = try Probe(worker: worker, game: game)
            var accepted: Bool?
            probe.client.sendHello { accepted = $0 }
            let completed = await transportWait(transportWaitBudget) { accepted != nil }
            await probe.stopAndWait()
            XCTAssertTrue(completed, "\(game) did not complete")
            XCTAssertEqual(accepted, succeeds, "\(game) greeting compatibility changed")
        }
    }

    @MainActor
    func testBusinessRequestsWaitForVerifiedGreeting() async throws {
        let worker = try XCTUnwrap(Bundle.module.url(forResource: "backend_client_peer", withExtension: "py", subdirectory: "Fixtures"))
        let probe = try Probe(worker: worker, game: "hello-v1")
        defer { probe.client.stop() }
        var done: [String] = []
        probe.send("first") { if $0 { done.append("first") } }
        probe.send("second") { if $0 { done.append("second") } }
        XCTAssertNil(probe.client.lastDispatchedRequestID, "private greeting must not look like a business request")
        let completed = await transportWait(transportWaitBudget) { done.count == 2 }
        XCTAssertTrue(completed)
        XCTAssertEqual(done, ["first", "second"])
        XCTAssertEqual(probe.replies, ["first", "second"], "private hello must not publish business payload")
    }

    @MainActor
    func testMandatoryGreetingWithRealReferenceWorker() async throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let manifest = root.appendingPathComponent("ContractFixtures/reference_module/module.json")
        #if os(macOS)
        let binaries = Bundle(for: Self.self).bundleURL.deletingLastPathComponent()
        #else
        let binaries = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
        #endif
        let worker = binaries.appendingPathComponent("reference_fixture-worker")
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let client = BackendClient(process: BackendProcess(executableURL: URL(fileURLWithPath: "/usr/bin/env"),
            argumentsPrefix: ["HOME=\(home.path)", "CFFIXED_USER_HOME=\(home.path)", worker.path]))
        defer { client.stop() }
        var replies: [String] = []
        var errors: [String] = []
        var finished: Bool?
        var observed: [String: Any]?
        try client.start(scriptURL: manifest,
            expectation: BackendProtocolExpectation(gameID: "reference_fixture", hostProtocolVersion: 6, moduleProtocolVersion: 1),
            onRequestStarted: { _, _ in }, onReply: { replies.append($0.command) },
            onProtocolMismatch: { errors.append($0.code) }, onStderr: { _ in }, onLog: { _ in },
            onTermination: { _, _ in }, onClientError: { failure, _ in errors.append(failure.code) })
        client.send("connect", operation: "connect")
        client.send("set_gold", body: .legacy(["value": 42]), operation: "set_gold")
        client.send("status", operation: "status", reply: { observed = $0.result }, completion: { finished = $0 })
        let settled = await transportWait(transportWaitBudget) { finished != nil }
        XCTAssertTrue(settled)
        XCTAssertEqual(finished, true)
        XCTAssertEqual(replies, ["connect", "set_gold", "status"])
        XCTAssertTrue(errors.isEmpty)
        XCTAssertEqual(observed?["gold"] as? Int, 42)
        client.stop()
        let stopped = await transportWait(transportWaitBudget) { !client.isStarted }
        XCTAssertTrue(stopped)
    }

    @MainActor
    func testInvalidGreetingNeverDispatchesQueuedBusinessCommands() async throws {
        let worker = try XCTUnwrap(Bundle.module.url(forResource: "backend_client_peer", withExtension: "py", subdirectory: "Fixtures"))
        for game in ["hello-empty", "hello-invalid-version", "hello-body-mismatch",
                     "hello-wrong-module", "hello-null-game", "hello-blank-version", "hello-refused", "hello-envelope-mismatch",
                     "hello-fraction-host-envelope", "hello-fraction-module-envelope", "hello-fraction-host-body",
                     "hello-decimal-host-envelope", "hello-exponent-module-envelope", "hello-exponent-host-body"] {
            let probe = try Probe(worker: worker, game: game)
            var completions: [Bool] = []
            var starts: [String] = []
            for command in ["mutation-one", "mutation-two"] {
                probe.client.send(command, operation: command, started: { starts.append(command) },
                                  completion: { completions.append($0) })
            }
            let completed = await transportWait(transportWaitBudget) { completions.count == 2 && !probe.terminations.isEmpty }
            await probe.stopAndWait()
            XCTAssertTrue(completed, game)
            XCTAssertEqual(completions, [false, false], game)
            XCTAssertTrue(starts.isEmpty, game)
            XCTAssertTrue(probe.replies.isEmpty, game)
            XCTAssertEqual(probe.mismatches.count, 1, game)
            XCTAssertEqual(probe.mismatches.first?.outcomeUnknown, false, game)
        }
    }

    @MainActor
    func testInterruptedGreetingKeepsUnsentBusinessOutcomesKnown() async throws {
        let worker = try XCTUnwrap(Bundle.module.url(forResource: "backend_client_peer", withExtension: "py", subdirectory: "Fixtures"))
        for game in ["hello-exit", "hello-malformed", "hello-duplicate-body-version",
                     "hello-duplicate-envelope-version", "hello-timeout"] {
            let probe = try Probe(worker: worker, game: game)
            var failures: [BackendFailure] = []
            var started = false
            probe.client.send("mutation", operation: "mutation", started: { started = true },
                              failed: { failures.append($0) })
            let completed = await transportWait(game == "hello-timeout" ? 9 : transportWaitBudget) {
                failures.count == 1 && !probe.terminations.isEmpty
            }
            await probe.stopAndWait()
            XCTAssertTrue(completed, game)
            XCTAssertFalse(started, game)
            XCTAssertEqual(failures.first?.code, "backend_cancelled", game)
            XCTAssertFalse(failures.first?.outcomeUnknown ?? true, game)
            XCTAssertFalse(probe.failures.isEmpty, game)
            XCTAssertTrue(probe.failures.allSatisfy { !$0.outcomeUnknown }, game)
        }
    }

    @MainActor
    func testWrongReplyIDDoesNotReplaceOutstandingRequest() async throws {
        // A wrong request ID is ignored; the correct reply can still complete the request.
        let worker = try XCTUnwrap(Bundle.module.url(forResource: "backend_client_peer", withExtension: "py", subdirectory: "Fixtures"))
        let p = try Probe(worker: worker, game: "wrong_then_right")
        defer { p.client.stop() }
        var result: Bool? = nil
        p.send("probe", timeout: transportRequestTimeout) { result = $0 }
        if !(await transportWait(transportWaitBudget, { result != nil })) { XCTFail("correct reply after wrong id not accepted"); return }
        if result != true || p.replies != ["probe"] { XCTFail("wrong-id handling corrupted active request"); return }
        await p.stopAndWait()
    }

    @MainActor
    func testCompletionCannotJumpTheQueue() async throws {
        // Completion callbacks may enqueue follow-up work, but cannot cut in front of
        // requests that were already queued before the first reply.
        let worker = try XCTUnwrap(Bundle.module.url(forResource: "backend_client_peer", withExtension: "py", subdirectory: "Fixtures"))
        let p = try Probe(worker: worker, game: "ordering")
        defer { p.client.stop() }
        var done = 0
        p.send("first") { ok in
            if !ok { XCTFail("first failed"); return }
            p.send("third") { if $0 { done += 1 } }
            done += 1
        }
        p.send("second") { if $0 { done += 1 } }
        if !(await transportWait(transportWaitBudget, { done == 3 })) { XCTFail("ordered requests did not finish"); return }
        if p.replies != ["first", "second", "third"] { XCTFail("completion jumped queue: \(p.replies)"); return }
        await p.stopAndWait()
    }

    @MainActor
    func testQueueOverflowKeepsAcceptedWork() async throws {
        // Queue overflow rejects only the new request and leaves accepted work ordered.
        let worker = try XCTUnwrap(Bundle.module.url(forResource: "backend_client_peer", withExtension: "py", subdirectory: "Fixtures"))
        let p = try Probe(worker: worker, game: "queue", queueDepth: 2)
        defer { p.client.stop() }
        var accepted = 0
        var rejected: Bool? = nil
        p.send("hold") { if $0 { accepted += 1 } }
        p.send("q1") { if $0 { accepted += 1 } }
        p.send("q2") { if $0 { accepted += 1 } }
        p.send("q3") { rejected = $0 }
        if !(await transportWait(0.5, { rejected != nil })) || rejected != false { XCTFail("queue overflow not rejected"); return }
        if !p.failures.contains(where: { $0.code == "backend_queue_full" }) { XCTFail("queue overflow failure identity missing"); return }
        if !(await transportWait(transportWaitBudget, { accepted == 3 })) { XCTFail("accepted queue work did not finish"); return }
        await p.stopAndWait()
    }

    @MainActor
    func testProcessExitFailsTheActiveRequest() async throws {
        // Child exit while a request is active fails the request and reports termination.
        let worker = try XCTUnwrap(Bundle.module.url(forResource: "backend_client_peer", withExtension: "py", subdirectory: "Fixtures"))
        let p = try Probe(worker: worker, game: "exit")
        defer { p.client.stop() }
        var result: Bool? = nil
        p.send("exit") { result = $0 }
        if !(await transportWait(transportWaitBudget, { result != nil && !p.terminations.isEmpty })) { XCTFail("process exit did not resolve request"); return }
        if result != false { XCTFail("process-exit completion must fail"); return }
    }

    @MainActor
    func testOversizedStdoutCannotExceedBuffer() async throws {
        // A runaway stdout line is bounded and treated as protocol corruption.
        let worker = try XCTUnwrap(Bundle.module.url(forResource: "backend_client_peer", withExtension: "py", subdirectory: "Fixtures"))
        let p = try Probe(worker: worker, game: "huge", maxBuffer: 4096)
        defer { p.client.stop() }
        var result: Bool? = nil
        p.send("huge", timeout: transportRequestTimeout) { result = $0 }
        if !(await transportWait(transportWaitBudget, { result != nil && !p.terminations.isEmpty })) { XCTFail("stdout overflow did not fail"); return }
        if result != false || !p.failures.contains(where: {
            $0.code == "backend_protocol_error" && ($0.diagnostic?.contains("stdout") ?? false)
        }) { XCTFail("stdout overflow semantics wrong"); return }
    }

    @MainActor
    func testStderrFlushBoundsBackpressure() async throws {
        let worker = try XCTUnwrap(Bundle.module.url(forResource: "backend_stderr_peer", withExtension: "py", subdirectory: "Fixtures"))
        let process = BackendProcess(
            executableURL: URL(fileURLWithPath: "/usr/bin/env"),
            argumentsPrefix: ["python3", "-u"],
            maxStdoutBufferBytes: 1_048_576,
            maxStderrBufferBytes: 65_536,
            forceKillDelay: 0.10
        )

        defer { process.stop() }

        var deliveredBytes = 0
        var callbackCount = 0
        var sawOverflowMarker = false
        var terminated = false

        try process.start(
            scriptURL: worker,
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
        func blockMainThread() { Thread.sleep(forTimeInterval: 1.0) }
        blockMainThread()

        // Diagnostics export runs on the main thread. An explicit flush must be able
        // to drain the stderr queue before the normal scheduled main-thread delivery.
        process.flushStderr { message in
            callbackCount += 1
            deliveredBytes += message.utf8.count
            if message.contains("stderr overflow droppedBytes=") {
                sawOverflowMarker = true
            }
        }
        if callbackCount != 1 { XCTFail("explicit stderr flush did not deliver exactly once"); return }

        if !(await transportWait(3.0, { terminated })) { XCTFail("stderr fixture did not terminate"); return }
        if deliveredBytes > 70_000 {
            XCTFail("pending stderr exceeded configured bound: \(deliveredBytes)"); return
        }
        if callbackCount > 2 {
            XCTFail("stderr burst was not coalesced: callbacks=\(callbackCount)"); return
        }
        if !sawOverflowMarker {
            XCTFail("stderr truncation was not made explicit"); return
        }
    }
}
