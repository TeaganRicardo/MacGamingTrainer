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
        model.rename(id: "snap", name: "new") { _ in
            callbackName = model.snapshots.first?.name
        }
        guard waitUntil(waitBudget, { callbackName != nil && !model.busy }) else {
            fail("rename completion did not run")
        }
        if callbackName != "new" {
            fail("rename completion ran before updated snapshot was visible: \(callbackName ?? "nil")")
        }
        session.stop()
        _ = waitUntil(waitBudget) { !session.isStarted }

        // Editing may begin while the backend is alive and commit after the
        // worker exits. The completion must still fire with failure so the
        // View can discard its optimistic pendingRenameNames entry.
        var stoppedCompletion: Bool?
        model.rename(id: "snap", name: "offline") { success in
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
