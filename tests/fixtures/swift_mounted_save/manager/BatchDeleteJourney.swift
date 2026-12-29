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

enum BatchDeleteJourney {
    @MainActor
    static func run(_ args: [String]) throws {
        if args.count != 3 { fail("expected python + worker") }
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
        model.delete(ids: Set(["b", "a"]))
        if !model.busy { fail("batch delete did not enter busy state") }

        RunLoop.current.run(until: Date().addingTimeInterval(0.20))
        if !model.busy { fail("batch delete became idle between queued deletions") }
        if !model.notice.isEmpty { fail("batch delete announced completion too early") }

        if !waitUntil(2.0, { !model.busy && model.notice == "host.save.notice.deletedMany" && model.noticeArguments == ["2"] }) {
            fail("batch delete did not finish coherently: busy=\(model.busy) notice=\(model.notice)")
        }
        model.delete(ids: ["c", "d"])
        if !waitUntil(2.0, { !model.busy && model.notice == "host.save.notice.deletedOne"
                            && model.pendingRestore?.indeterminate == true }) {
            fail("batch deletion continued after its first receipt reported an interrupted restore")
        }
        session.stop()
        _ = waitUntil(1.0) { !session.isStarted }
        print("core_save_batch_delete_ok")
    }
}
