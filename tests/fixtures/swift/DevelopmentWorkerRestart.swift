import Foundation

@main @MainActor
enum DevelopmentWorkerRestart {
    typealias Fields = [String: Any]
    typealias Failure = DevelopmentWorker.Failure

    static func main() async throws {
        let samples = try await exercise()
        let data = try JSONSerialization.data(withJSONObject: ["worker_restart": samples])
        print(String(decoding: data, as: UTF8.self))
    }

    static func exercise() async throws -> [[String: Double]] {
        let args = CommandLine.arguments
        let worker = URL(fileURLWithPath: args[1])
        let manifest = URL(fileURLWithPath: args[2])
        let home = worker.deletingLastPathComponent()
        let descriptor = GameModuleDescriptor(id: args[3], displayName: "", targetProcessName: "", targetBundleIdentifier: "",
                                              expectedHostProtocolVersion: Int(args[4])!,
                                              expectedModuleProtocolVersion: Int(args[5])!, supportsSaveManagement: false)
        func start(_ process: BackendProcess) throws -> TrainerBackendSession {
            let session = TrainerBackendSession(client: BackendClient(process: process))
            try session.start(descriptor: descriptor, backendScriptURL: manifest, applyPayload: { _ in },
                              resetGameState: {}, log: {
                                  // Keep a UTF-8 record together when rebuilds also write to stdout.
                                  try? FileHandle.standardOutput.write(contentsOf: Data("\($0)\n".utf8))
                              })
            return session
        }
        let a = try start(BackendProcess(executableURL: worker, argumentsPrefix: []))
        let b = try start(BackendProcess(executableURL: URL(fileURLWithPath: "/usr/bin/env"),
            argumentsPrefix: ["HOME=\(home.path)/b", "CFFIXED_USER_HOME=\(home.path)/b", worker.path]))
        let other = b.lifecycleID

        func read(_ session: TrainerBackendSession, _ command: String, _ params: Fields = [:]) async -> BackendReply {
            await withCheckedContinuation { continuation in
                session.send(command, params: params.merging(["tickMs": 1]) { old, _ in old },
                             operation: command, requiresTrustedTarget: command == "set_gold",
                             reply: { continuation.resume(returning: $0) },
                             failed: { fatalError("unexpected refusal: \($0)") })
            }
        }
        func expect(_ reason: Failure, open: () -> Bool = { false }) async throws {
            let id = a.lifecycleID
            do {
                _ = try await a.replaceDevelopmentWorker(rollback: false, workspaceOpen: open, willRestart: {})
                fatalError("expected \(reason)")
            } catch let error as Failure {
                precondition(error == reason, "\(error) instead of \(reason)")
                if reason != .startup { precondition(a.lifecycleID == id && a.isRunning) }
            }
        }
        func requireBlocked() {
            precondition(a.currentStatus.requiresTargetRestart)
            var refused = false
            a.send("set_gold", operation: "must not replay", started: { fatalError("unexpected write") },
                   failed: { refused = $0.code == "backend_cancelled" })
            precondition(refused)
        }
        let first = await read(a, "connect")
        let second = await read(b, "connect")
        precondition(first.result?["revision"] as? Int == 1 && second.success)
        try await expect(.workspace, open: { true })
        let barrier = home.appendingPathComponent("release")
        var completed = false
        b.send("status", params: ["tickMs": 2, "barrier": barrier.path], operation: "other", timeout: 60,
               completion: { completed = $0 })
        var aCompleted = false
        a.send("status", params: ["tickMs": 2], operation: "busy", completion: { aCompleted = $0 })
        try await expect(.busy)
        while !aCompleted { try await Task.sleep(for: .milliseconds(5)) }
        var samples = [[String: Double]]()
        for _ in 0..<4 {
            var timing = try await a.replaceDevelopmentWorker(rollback: false, workspaceOpen: { false }, willRestart: {})
            let start = BackendOperationProfile.now()
            let observed = await read(a, "connect")
            timing["ready_seconds"] = BackendOperationProfile.now() - start
            precondition(observed.result?["revision"] as? Int == 2 && observed.result?["ready"] as? Bool == true)
            precondition(!a.acceptsCurrentReply(first) && b.acceptsCurrentReply(second))
            samples.append(timing)
        }
        precondition(b.lifecycleID == other && b.currentStatus.busy && !completed)
        try Data().write(to: barrier)
        while !completed { try await Task.sleep(for: .milliseconds(5)) }
        let independent = await read(b, "set_gold", ["value": 31])
        precondition(independent.result?["gold"] as? Int == 31 && independent.result?["revision"] as? Int == 1)

        // A workspace can open while the selected worker is building.
        var admissions = 0
        try await expect(.workspace, open: { admissions += 1; return admissions == 2 })
        let lost = await read(a, "set_gold", ["value": 77, "deliverAtMs": 80])
        precondition(lost.failure?.outcomeUnknown == true)
        requireBlocked()
        let before = await read(a, "status")
        let history = before.result!["sends"] as! [String]
        precondition(history.last == lost.requestID)
        _ = try await a.replaceDevelopmentWorker(rollback: false, workspaceOpen: { false }, willRestart: {})
        requireBlocked()
        let restored = await read(a, "connect")
        precondition(restored.result?["sends"] as? [String] == history && restored.result?["gold"] as? Int == 77)
        precondition(restored.result?["ready"] as? Bool == false)
        requireBlocked()

        let source = manifest.deletingLastPathComponent().appendingPathComponent("worker/ReferenceWorker.swift")
        let working = try String(contentsOf: source, encoding: .utf8)
        let broken = working.replacingOccurrences(of: "let brokenBuild = false", with: "let brokenBuild = true")
        try broken.write(to: source, atomically: true, encoding: .utf8)
        let fail = home.appendingPathComponent("a/fail-start")
        try Data().write(to: fail)
        try await expect(.startup)
        precondition(!a.isStarted && !a.canRestart && a.currentStatus.requiresTargetRestart)
        let saved = try Data(contentsOf: manifest)
        var changed = try JSONSerialization.jsonObject(with: saved) as! Fields
        changed["protocolVersion"] = descriptor.expectedModuleProtocolVersion + 1
        try JSONSerialization.data(withJSONObject: changed).write(to: manifest)
        let catalog = manifest.deletingLastPathComponent().appendingPathComponent("backend/synthetic/catalog.json")
        try Data("false".utf8).write(to: catalog)
        // The checkout now has an incompatible manifest and altered data. Neither
        // rollback nor verification may consult or repair the developer's edits.
        _ = try await a.replaceDevelopmentWorker(rollback: true, workspaceOpen: { false }, willRestart: {})
        requireBlocked()
        let unchanged = try Data(contentsOf: catalog)
        precondition(unchanged == Data("false".utf8))
        let after = await read(a, "connect")
        precondition(after.result?["sends"] as? [String] == history)
        a.targetLifetimeChanged()
        let fresh = await read(a, "connect", ["replacement": true])
        precondition(fresh.result?["generation"] as? Int == 2 && fresh.result?["sends"] as? [String] == history + ["restore"])
        let write = await read(a, "set_gold", ["value": 42])
        precondition(write.result?["gold"] as? Int == 42)

        try FileManager.default.removeItem(at: fail)
        try Data("true".utf8).write(to: catalog)
        try await expect(.incompatible)
        try saved.write(to: manifest)

        // Rollback itself can fail after preflight. Retain the outgoing
        // working build so a second explicit rollback can still recover it.
        _ = try await a.replaceDevelopmentWorker(rollback: false, workspaceOpen: { false }, willRestart: {})
        try working.write(to: source, atomically: true, encoding: .utf8)
        _ = try await a.replaceDevelopmentWorker(rollback: false, workspaceOpen: { false }, willRestart: {})
        try Data().write(to: fail)
        do {
            _ = try await a.replaceDevelopmentWorker(rollback: true, workspaceOpen: { false }, willRestart: {})
            fatalError("the older build must fail in this context")
        } catch Failure.startup {}
        precondition(!a.isStarted)
        _ = try await a.replaceDevelopmentWorker(rollback: true, workspaceOpen: { false }, willRestart: {})
        let returned = await read(a, "connect")
        precondition(returned.result?["gold"] as? Int == 42)
        try Data("invalid swift".utf8).write(to: source)
        try await expect(.build)
        let survivor = await read(a, "status")
        precondition(survivor.result?["gold"] as? Int == 42 && b.lifecycleID == other)
        // Same Host and two real backends. An owned child of A holds its
        // reply while B completes a write. A's clean exit is not readiness.
        try working.write(to: source, atomically: true, encoding: .utf8)
        let received = home.appendingPathComponent("a/received")
        let original = a.lifecycleID
        var held: BackendReply?
        a.send("connect", params: ["bootstrap": "held", "tickMs": 1], operation: "held",
               requiresTrustedTarget: false, reply: { held = $0 })
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while !FileManager.default.fileExists(atPath: received.path) && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        let sibling = await read(b, "set_gold", ["value": 52])
        precondition(sibling.result?["gold"] as? Int == 52 && held == nil && b.lifecycleID == other)
        let heldID = try String(contentsOf: received, encoding: .utf8)
        try Data().write(to: home.appendingPathComponent("a/release"))
        while held == nil { try await Task.sleep(for: .milliseconds(5)) }
        precondition(held?.result?["id"] as? String == heldID && held?.result?["bootstrap"] as? String == "released")
        precondition(held?.result?["ready"] as? Bool == false && held?.result?["recovery"] is NSNull)
        let observation = await read(a, "status")
        precondition(observation.result?["ready"] as? Bool == true)

        for mode in ["missing", "cancel", "refused", "early", "malformed", "failed-exit", "stalled-exit",
                     "held-output", "trailing", "replaced", "late"] {
            if FileManager.default.fileExists(atPath: received.path) { try FileManager.default.removeItem(at: received) }
            let response = await read(a, "connect", ["bootstrap": mode, "replacement": true])
            guard let fields = response.result, let id = fields["id"] as? String, !id.isEmpty else {
                fatalError("missing child result for \(mode)")
            }
            precondition(fields["ready"] as? Bool == false && a.lifecycleID == original)
            if mode == "missing" || mode == "cancel" {
                precondition(fields["bootstrap"] as? String == "notSent" && fields["recovery"] is NSNull)
                precondition(!FileManager.default.fileExists(atPath: received.path))
                continue
            }
            let dispatched = try String(contentsOf: received, encoding: .utf8)
            precondition(dispatched == id)
            if mode == "refused" {
                precondition(fields["bootstrap"] as? String == "refused" && fields["recovery"] is NSNull)
                continue
            }
            if mode == "late" {
                let data = try Data(contentsOf: home.appendingPathComponent("a/late"))
                let late = try JSONSerialization.jsonObject(with: data) as! Fields
                precondition(late["id"] as? String == id && late["result"] as? Bool == true)
            }
            precondition(fields["bootstrap"] as? String == "unknown", "accepted uncertain child: \(mode)")
            precondition((fields["recovery"] as? Fields)?["outcome"] as? String == "unknown")
        }
        let recovery = await read(a, "status")
        let beforeRestart = try JSONSerialization.data(withJSONObject: recovery.result!["recovery"]!, options: .sortedKeys)
        let lastID = try String(contentsOf: received, encoding: .utf8)
        _ = try await a.replaceDevelopmentWorker(rollback: false, workspaceOpen: { false }, willRestart: {})
        let blocked = await read(a, "connect", ["bootstrap": "blocked"])
        precondition(blocked.result?["bootstrap"] as? String == "blocked" && blocked.result?["id"] as? String == "")
        let afterRestart = try JSONSerialization.data(withJSONObject: blocked.result!["recovery"]!, options: .sortedKeys)
        let stillLast = try String(contentsOf: received, encoding: .utf8)
        let refused = await read(a, "set_gold", ["value": 55])
        precondition(refused.failure?.code == "restart_required")
        let unavailable = await read(a, "status")
        let untouched = await read(b, "status")
        precondition(afterRestart == beforeRestart && stillLast == lastID && a.lifecycleID != original)
        precondition(unavailable.result?["ready"] as? Bool == false)
        precondition(unavailable.result?["gold"] as? Int == recovery.result?["gold"] as? Int)
        precondition(unavailable.result?["sends"] as? [String] == recovery.result?["sends"] as? [String])
        precondition(untouched.result?["gold"] as? Int == 52 && b.lifecycleID == other)

        a.beginTermination()
        b.beginTermination()
        a.stop()
        b.stop()
        while a.isStarted || b.isStarted { try await Task.sleep(for: .milliseconds(5)) }
        // Stopping the peers releases their process slots before the transport's
        // write queue removes its files. Keep this Host alive for that cleanup.
        let scratch = ProcessInfo.processInfo.environment["TMPDIR"]!
        func pendingTransportFiles() throws -> [String] {
            try FileManager.default.contentsOfDirectory(atPath: scratch).filter { $0.hasPrefix("mgt-ipc-") }
        }
        let cleanupDeadline = ContinuousClock.now.advanced(by: .seconds(5))
        while try !pendingTransportFiles().isEmpty && ContinuousClock.now < cleanupDeadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        let leftovers = try pendingTransportFiles()
        precondition(leftovers.isEmpty, "Worker transport cleanup did not finish: \(leftovers)")
        return samples
    }
}
