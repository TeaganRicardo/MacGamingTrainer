import AppKit
import Foundation

/// Exercise each product editor's actual alert and model against its synthetic
/// worker. A running refusal is definite; only the player's next choice writes.
@MainActor
func exerciseSaveEditorRunningApplyConsent(
    window: NSWindow,
    localization: TrainerLocalizationStore,
    worker: URL,
    ready: () -> Bool,
    stage: () -> Void,
    apply: () -> Void,
    confirm: (TrainerStructuredSaveEditorClient.RunningApplyConsent) -> Void,
    consent: () -> TrainerStructuredSaveEditorClient.RunningApplyConsent?,
    baseline: () -> String?,
    pending: () -> Bool,
    receiptHot: () -> Bool?
) throws {
    func failConsent(_ message: String) -> Never {
        fputs("FAIL: running Apply consent: \(message)\n", stderr)
        exit(1)
    }
    func checkConsent(_ condition: Bool, _ message: String) {
        if !condition { failConsent(message) }
    }
    func pumpConsent(_ seconds: TimeInterval = 0.01) {
        let end = Date().addingTimeInterval(seconds)
        repeat {
            RunLoop.current.run(until: Date().addingTimeInterval(0.005))
            while let event = NSApp.nextEvent(matching: .any, until: Date(), inMode: .default, dequeue: true) {
                NSApp.sendEvent(event)
            }
            NSApp.updateWindows()
        } while Date() < end
    }
    func awaitConsent(_ message: String, _ condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(3)
        while !condition() && Date() < deadline { pumpConsent() }
        checkConsent(condition(), message)
    }
    let commandLog = worker.deletingPathExtension().appendingPathExtension("commands.jsonl")
    func applyRequests() -> [[String: Any]] {
        guard let log = try? String(contentsOf: commandLog, encoding: .utf8) else { return [] }
        return log.split(separator: "\n").compactMap {
            try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any]
        }.filter { $0["command"] as? String == "save_editor_apply" }
    }
    func permission(_ request: [String: Any]?) -> Bool? {
        (request?["params"] as? [String: Any])?["allowRunning"] as? Bool
    }
    func dialogControl(_ role: String, _ key: String) -> NativeAccessibilityControl? {
        guard let content = window.attachedSheet?.contentView ?? window.contentView else { return nil }
        return namedNativeControl(content, role: role, name: localization.string(key))
    }
    func awaitDialog() {
        awaitConsent("definitive refusal did not offer the native choice") {
            ready() && consent() != nil
                && dialogControl("AXButton", "host.saveEditor.runningApply.confirm") != nil
        }
        checkConsent(dialogControl("AXStaticText", "host.saveEditor.runningApply.title") != nil,
                     "native alert title is missing")
        checkConsent(dialogControl("AXStaticText", "host.saveEditor.runningApply.message") != nil,
                     "native warning did not explain disk-only writes and later overwrites")
        checkConsent(permission(applyRequests().last) == false,
                     "ordinary Apply carried running permission")
    }
    checkConsent(!applyRequests().isEmpty && applyRequests().allSatisfy { permission($0) == false },
                 "the preceding ordinary journey did not default every Apply to stopped-game permission")
    let running = worker.deletingPathExtension().appendingPathExtension("running")
    try "running".write(to: running, atomically: true, encoding: .utf8)
    for language in [TrainerPresentationLanguage.en, .zhCN] {
        localization.language = language
        awaitConsent("language refresh did not settle", ready)
        stage()
        awaitConsent("pending edit did not settle") { ready() && pending() }
        let before = baseline()
        apply()
        awaitDialog()
        guard let cancelled = consent() else { failConsent("missing cancellation owner") }
        let declinedRequests = applyRequests().count
        guard let cancel = dialogControl("AXButton", "host.cancel"), cancel.press() else {
            failConsent("native Cancel button could not be pressed")
        }
        awaitConsent("Cancel did not retire the choice") { consent() == nil && window.attachedSheet == nil }
        confirm(cancelled)
        pumpConsent(0.05)
        checkConsent(baseline() == before && pending() && applyRequests().count == declinedRequests,
                     "declining or reusing a cancelled choice sent a write or lost the pending edit")

        apply()
        awaitDialog()
        guard let accepted = consent(),
              let applyButton = dialogControl("AXButton", "host.saveEditor.runningApply.confirm"),
              applyButton.press() else { failConsent("native opt-in could not be pressed") }
        awaitConsent("explicit choice did not finish one hot Apply") {
            ready() && !pending() && baseline() != before && receiptHot() == true
                && consent() == nil && window.attachedSheet == nil
        }
        let writtenRequests = applyRequests()
        checkConsent(writtenRequests.count == declinedRequests + 2 && permission(writtenRequests.last) == true,
                     "one explicit choice did not produce exactly one permitted request")
        confirm(accepted)
        pumpConsent(0.05)
        checkConsent(applyRequests().count == writtenRequests.count, "consumed consent was replayed")
    }

    // Staging a different batch invalidates a choice even when document IDs
    // and the baseline remain unchanged.
    stage()
    awaitConsent("next batch did not settle") { ready() && pending() }
    apply()
    awaitDialog()
    guard let previousBatch = consent() else { failConsent("missing batch owner") }
    let beforeChangedBatch = applyRequests().count
    stage()
    awaitConsent("changing the batch retained the previous choice") { ready() && consent() == nil && window.attachedSheet == nil }
    confirm(previousBatch)
    pumpConsent(0.05)
    checkConsent(applyRequests().count == beforeChangedBatch && pending(), "old batch consent wrote the revised batch")

    // Removing the running condition needs no opt-in, and carries false even
    // after earlier explicitly permitted writes in the same workspace.
    try FileManager.default.removeItem(at: running)
    let beforeCold = baseline()
    apply()
    awaitConsent("later stopped Apply did not finish") {
        ready() && !pending() && baseline() != beforeCold && receiptHot() == false
    }
    checkConsent(permission(applyRequests().last) == false && consent() == nil,
                 "running permission leaked into a later stopped Apply")
    localization.language = .en
    awaitConsent("final language refresh did not settle", ready)
}
