@testable import TrainerCore

import Foundation
import TrainerCore

private func fail(_ message: String) -> Never {
    fputs("FAIL: \(message)\n", stderr)
    exit(1)
}

private func waitUntil(_ seconds: TimeInterval, _ predicate: @escaping () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
        if predicate() { return true }
        RunLoop.current.run(until: Date().addingTimeInterval(0.01))
    }
    return predicate()
}

// These waits cover a Python worker round trip. They are not latency
// assertions, so do not let cold-start variance decide whether the model logic
// passes. The stopped-backend completion below stays intentionally short.
private let waitBudget: TimeInterval = 4.0

enum RenameCompletionJourney {
    @MainActor
    static func run(_ args: [String]) throws {
        guard let first = TrainerSaveSnapshot(wire: ["id": .string("caf\u{e9}"), "name": .string("same")]),
              let other = TrainerSaveSnapshot(wire: ["id": .string("cafe\u{301}"), "name": .string("same")]),
              first != other else { fail("distinct Worker keys shared a backup row") }

        let process = BackendProcess(
            executableURL: URL(fileURLWithPath: args[1]),
            argumentsPrefix: ["-u"],
            forceKillDelay: 0.10
        )
        let session = TrainerBackendSession(client: BackendClient(process: process))
        let descriptor = GameModuleDescriptor(
            id: "test", displayName: "Test", targetProcessName: "", targetBundleIdentifier: "",
            expectedHostProtocolVersion: 6, expectedModuleProtocolVersion: 5, supportsSaveManagement: true
        )
        try session.start(
            descriptor: descriptor,
            backendScriptURL: URL(fileURLWithPath: args[2]),
            applyPayload: { _ in },
            resetGameState: {},
            log: { _ in }
        )
        let model = TrainerSaveManagerModel(session: session)
        model.refresh()
        guard waitUntil(waitBudget, { model.snapshots.first?.name == "old" && !model.busy }) else {
            fail("initial snapshot did not load")
        }

        var callbackName: String?
        let original = model.snapshots[0]
        model.rename(original, name: "new") { _ in
            callbackName = model.snapshots.first?.name
        }
        guard waitUntil(waitBudget, { callbackName != nil && !model.busy }) else {
            fail("rename completion did not run")
        }
        if callbackName != "new" {
            fail("rename completion ran before updated snapshot was visible: \(callbackName ?? "nil")")
        }
        let renamed = model.snapshots[0]
        model.protect(original, protected: false)
        if model.busy { fail("superseded backup menu changed protection") }
        // Old rows can still be visible after losing the listing. In
        // particular, an old menu must not opt a backup into cleanup.
        model.refresh()
        guard waitUntil(waitBudget, { !model.busy && model.snapshots.first?.name == "new" }) else {
            fail("expected the stale backup to remain visible")
        }
        var refused: Bool?
        model.rename(renamed, name: "stale") { refused = $0 }
        guard waitUntil(waitBudget, { !model.busy && refused != nil }) else { fail("stale rename lost completion") }
        model.protect(renamed, protected: false)
        guard waitUntil(waitBudget, { !model.busy }) else { fail("protection did not settle") }
        let log = URL(fileURLWithPath: args[2]).deletingPathExtension().appendingPathExtension("writes")
        let writes = try String(contentsOf: log, encoding: .utf8).split(separator: "\n")
        if refused != false || writes != ["core.save.rename"] {
            fail("stale backup controls wrote after a failed observation: \(writes)")
        }
        model.refresh()
        guard waitUntil(waitBudget, { !model.busy && model.snapshots.first?.name == "old" }) else {
            fail("fresh backup inventory missing")
        }
        let observed = model.snapshots[0]
        model.protect(observed, protected: false)
        guard waitUntil(waitBudget, { !model.busy && model.notice == "host.save.notice.protectionSaved" }) else {
            fail("fresh backup could not change protection")
        }
        session.stop()
        _ = waitUntil(waitBudget) { !session.isStarted }

        // Editing may begin while the backend is alive and commit after the
        // worker exits. The completion must still fire with failure so the
        // View can discard its optimistic pendingRenameNames entry.
        var stoppedCompletion: Bool?
        model.rename(observed, name: "offline") { success in
            stoppedCompletion = success
        }
        guard waitUntil(0.2, { stoppedCompletion != nil }) else {
            fail("rename completion was lost when backend was already stopped")
        }
        if stoppedCompletion != false {
            fail("stopped-backend rename did not fail its completion")
        }
        if model.error != "host.save.error.backendUnavailable" {
            fail("stopped-backend rename did not surface the expected model error")
        }

        print("core_save_rename_completion_ok")
    }
}
