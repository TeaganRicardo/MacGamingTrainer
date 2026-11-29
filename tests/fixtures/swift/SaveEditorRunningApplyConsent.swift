import AppKit
import CoreFoundation
import Foundation
import ObjectiveC

/// Exercise each product editor's actual alert and model against its synthetic
/// worker. A running refusal is definite; only the player's next choice writes.
@MainActor
func exerciseSaveEditorRunningApplyConsent(
    window: NSWindow,
    localization: TrainerLocalizationStore,
    worker: URL,
    requests: () -> [[String: Any]],
    ready: () -> Bool,
    stage: () -> Void,
    apply: () -> Void,
    confirm: (TrainerStructuredSaveEditorClient.RunningApplyConsent) -> Void,
    consent: () -> TrainerStructuredSaveEditorClient.RunningApplyConsent?,
    baseline: () -> String?,
    pending: () -> Bool,
    receiptHot: () -> Bool?
) throws {
    var phase = "preceding ordinary requests"
    var nativeActions: [[String: Any]] = []
    func failConsent(_ message: String) -> Never {
        let sheet = window.attachedSheet
        let controls = sheet?.contentView.map { nativeAccessibilityControls($0) } ?? []
        let state: [String: Any] = [
            "phase": phase, "language": localization.language.rawValue,
            "appActive": NSApp.isActive, "activationPolicy": NSApp.activationPolicy().rawValue,
            "window": window.windowNumber, "windowVisible": window.isVisible,
            "windowKey": window.isKeyWindow, "sheet": sheet?.windowNumber ?? -1,
            "sheetParent": sheet?.sheetParent?.windowNumber ?? -1,
            "sheetVisible": sheet?.isVisible ?? false, "sheetKey": sheet?.isKeyWindow ?? false,
            "modalWindow": NSApp.modalWindow?.windowNumber ?? -1,
            "consent": consent()?.id.uuidString ?? "none", "baseline": baseline() ?? "none",
            "nativeActions": nativeActions,
            "buttons": controls.filter { $0.role == "AXButton" }.map { control -> [String: Any] in
                ["class": NSStringFromClass(type(of: control.object)), "label": control.label ?? "",
                 "value": control.valueText ?? "", "enabled": control.enabled,
                 "frame": NSStringFromRect(control.frame),
                 "pressSelector": control.object.responds(to: NSSelectorFromString("accessibilityPerformPress"))]
            },
            "applyRequests": Array(requests().filter { $0["command"] as? String == "save_editor_apply" }.suffix(3)),
        ]
        if let data = try? JSONSerialization.data(withJSONObject: state, options: .sortedKeys),
           let text = String(data: data, encoding: .utf8) {
            fputs("SAVE_CONSENT_DIAGNOSTIC \(text)\n", stderr)
        }
        fputs("FAIL: running Apply consent: \(message)\n", stderr)
        exit(1)
    }
    func checkConsent(_ condition: Bool, _ message: String) {
        if !condition { failConsent(message) }
    }
    func pressOnce(_ control: NativeAccessibilityControl, action: String) {
        let selector = NSSelectorFromString("accessibilityPerformPress")
        checkConsent(control.object.responds(to: selector), "native \(action) has no AX press action")
        let encoding: String
        if let method = class_getInstanceMethod(type(of: control.object), selector),
           let raw = method_getTypeEncoding(method) {
            encoding = String(cString: raw)
        } else { encoding = "unavailable" }
        var record: [String: Any] = [
            "phase": phase, "action": action, "class": NSStringFromClass(type(of: control.object)),
            "methodTypeEncoding": encoding, "label": control.label ?? "", "enabled": control.enabled,
            "sheetBefore": window.attachedSheet?.windowNumber ?? -1,
            "consentBefore": consent()?.id.uuidString ?? "none",
        ]
        // Native alerts can dismiss and invoke the selected action while AX
        // returns false. Send once, then verify the complete outcome below.
        record["returned"] = control.press()
        record["sheetAfter"] = window.attachedSheet?.windowNumber ?? -1
        record["consentAfter"] = consent()?.id.uuidString ?? "none"
        nativeActions.append(record)
        if let data = try? JSONSerialization.data(withJSONObject: record, options: .sortedKeys),
           let text = String(data: data, encoding: .utf8) {
            fputs("SAVE_CONSENT_NATIVE_ACTION \(text)\n", stderr)
        }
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
    func applyRequests() -> [[String: Any]] {
        requests().filter { $0["command"] as? String == "save_editor_apply" }
    }
    func permission(_ request: [String: Any]?) -> Bool? {
        guard let params = request?["params"] as? [String: Any] else { return nil }
        guard let value = params["allowRunning"] else { return false }
        guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
        return number.boolValue
    }
    func dialogControl(_ role: String, _ key: String) -> NativeAccessibilityControl? {
        guard let sheet = window.attachedSheet, sheet.sheetParent === window,
              sheet.isVisible, let content = sheet.contentView else { return nil }
        return namedNativeControl(content, role: role, name: localization.string(key))
    }
    func awaitDialog() {
        awaitConsent("definitive refusal did not offer the native choice") {
            ready() && consent() != nil
                && dialogControl("AXButton", "host.saveEditor.runningApply.confirm")?.enabled == true
                && dialogControl("AXButton", "host.cancel")?.enabled == true
        }
        checkConsent(dialogControl("AXStaticText", "host.saveEditor.runningApply.title") != nil,
                     "native alert title is missing")
        checkConsent(dialogControl("AXStaticText", "host.saveEditor.runningApply.message") != nil,
                     "native warning did not explain disk-only writes and later overwrites")
        checkConsent(permission(applyRequests().last) == false,
                     "ordinary Apply carried running permission")
    }
    func selectLanguage(_ language: TrainerPresentationLanguage) {
        localization.language = language
        // SwiftUI delivers onChange after this assignment. An idle old model
        // must not let the next batch race its pending language refresh.
        awaitConsent("language refresh did not settle for \(language.rawValue)") {
            let query = requests().last { $0["command"] as? String == "save_editor_query" }
            return ready() && (query?["params"] as? [String: Any])?["language"] as? String == language.rawValue
        }
    }
    for key in ["host.saveEditor.runningApply.title", "host.saveEditor.runningApply.message",
                "host.saveEditor.runningApply.confirm", "host.cancel"] {
        let english = localization.string(key, language: .en)
        let chinese = localization.string(key, language: .zhCN)
        checkConsent(!english.isEmpty && !chinese.isEmpty && english != key && chinese != key && english != chinese,
                     "consent copy must load distinct English and Chinese Host.strings values for \(key)")
    }
    checkConsent(!applyRequests().isEmpty && applyRequests().allSatisfy { permission($0) == false },
                 "the preceding ordinary journey did not default every Apply to stopped-game permission")
    let running = worker.deletingPathExtension().appendingPathExtension("running")
    try "running".write(to: running, atomically: true, encoding: .utf8)
    for language in [TrainerPresentationLanguage.en, .zhCN] {
        phase = "\(language.rawValue) cancellation"
        selectLanguage(language)
        stage()
        awaitConsent("pending edit did not settle") { ready() && pending() }
        let before = baseline()
        apply()
        awaitDialog()
        guard let cancelled = consent() else { failConsent("missing cancellation owner") }
        let declinedRequests = applyRequests().count
        guard let cancel = dialogControl("AXButton", "host.cancel") else { failConsent("native Cancel button disappeared") }
        checkConsent(cancel.enabled, "native Cancel button became disabled")
        pressOnce(cancel, action: "Cancel")
        awaitConsent("Cancel did not retire the choice") { consent() == nil && window.attachedSheet == nil }
        confirm(cancelled)
        pumpConsent(0.05)
        checkConsent(baseline() == before && pending() && applyRequests().count == declinedRequests,
                     "declining or reusing a cancelled choice sent a write or lost the pending edit")

        phase = "\(language.rawValue) explicit consent"
        apply()
        awaitDialog()
        guard let accepted = consent(),
              let applyButton = dialogControl("AXButton", "host.saveEditor.runningApply.confirm") else {
            failConsent("native opt-in disappeared")
        }
        checkConsent(applyButton.enabled, "native opt-in became disabled")
        pressOnce(applyButton, action: "Apply")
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
    phase = "revised batch"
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
    phase = "later stopped Apply"
    let beforeCold = baseline()
    apply()
    awaitConsent("later stopped Apply did not finish") {
        ready() && !pending() && baseline() != beforeCold && receiptHot() == false
    }
    checkConsent(permission(applyRequests().last) == false && consent() == nil,
                 "running permission leaked into a later stopped Apply")
    selectLanguage(.en)
}
