@testable import TrainerCore

import AppKit
import Foundation
import SwiftUI
import Synchronization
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
    private typealias Fields = [String: Any]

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
        let log = URL(fileURLWithPath: args[2]).deletingPathExtension().appendingPathExtension("deletions")
        func refuse(_ ids: Set<String>) {
            model.delete(ids: ids)
            if model.busy { fail("unreviewed backups dispatched a delete: \(ids)") }
        }
        refuse(["a", "b"])
        model.refresh()
        if !waitUntil(2.0, { !model.busy && model.snapshots.count == 6 }) { fail("initial inventory missing") }
        for id in ["missing", "duplicate", "future"] {
            refuse([id])
            refuse(["a", id])
        }
        if FileManager.default.fileExists(atPath: log.path) { fail("rejected backup deletion reached the Worker") }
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
        model.refresh()
        if !waitUntil(2.0, { !model.busy && model.pendingRestore == nil && model.snapshots.count == 7 }) {
            fail("fixture did not publish the reviewed backups")
        }
        model.delete(ids: Set(model.snapshots.map(\.id)))
        if !waitUntil(2.0, { !model.busy && model.notice == "host.save.notice.deletedMany" && model.noticeArguments == ["2"] }) {
            fail("batch deletion did not count only the reviewed, confirmed backups")
        }
        let deleted = try String(contentsOf: log, encoding: .utf8).split(separator: "\n")
        if deleted != ["a", "b", "c", "e", "i"] || !model.unconfirmedWrites.isEmpty
            || model.observationWarning != "host.save.warning.refreshFailed" {
            fail("deletion continued on changed or missing evidence, or lost a confirmed receipt: \(deleted)")
        }
        refuse(["j"])  // The retained list predates the failed inventory refresh.
        model.refresh()
        if !waitUntil(2.0, { !model.busy && model.snapshots.map(\.id) == ["m", "n"] }) {
            fail("replacement inventory missing")
        }
        model.delete(ids: ["m", "n"])
        if !waitUntil(2.0, { !model.busy && model.notice == "host.save.notice.deletedOne" }) {
            fail("batch continued after receiving duplicate rows for the next backup")
        }
        let final = try String(contentsOf: log, encoding: .utf8).split(separator: "\n")
        if final != deleted + ["m"] { fail("a stale or ambiguous backup was deleted: \(final)") }
        try checkReceipts(model, session: session, worker: URL(fileURLWithPath: args[2]))
        session.stop()
        _ = waitUntil(1.0) { !session.isStarted }
        print("core_save_batch_delete_ok")
    }

    /// Exercise the real Host transport, including both receipt projections.
    @MainActor
    private static func checkReceipts(_ model: TrainerSaveManagerModel, session: TrainerBackendSession, worker: URL) throws {
        let fixture = worker.deletingPathExtension().appendingPathExtension("result")
        let log = worker.deletingPathExtension().appendingPathExtension("attempts")
        let id = "caf\u{e9}", other = "cafe\u{301}"
        func backup(_ id: String) -> Fields { ["id": id, "name": "Backup", "valid": true] }
        let row = backup(id)
        let inventory: Fields = ["snapshots": [row], "pendingRestore": NSNull()]
        func respond(_ fields: Fields) throws {
            let data = try JSONSerialization.data(withJSONObject: inventory.merging(fields) { _, new in new })
            try data.write(to: fixture, options: .atomic)
        }
        func settle() {
            if !waitUntil(2, { !model.busy }) { fail("Manager receipt did not settle") }
        }
        func list(_ fields: Fields = [:]) throws {
            try respond(fields)
            model.refresh()
            settle()
        }

        let metadata: [(Fields, Bool)] = [
            ([:], false),
            (["pendingRestoreSnapshotIds": NSNull(), "stateRefreshFailed": NSNull()], false),
            (["pendingRestoreSnapshotIds": ["different"], "stateRefreshFailed": false], false),
            (["pendingRestoreSnapshotIds": [id, 1]], true),
            (["stateRefreshFailed": 0], true),
        ]
        for (fields, malformed) in metadata {
            try list(fields)
            if model.snapshots.count != 1 || model.canDelete(id) == malformed ||
                (model.error == "host.save.error.incomplete") != malformed {
                fail("inventory metadata lost a row or changed its eligibility: \(fields)")
            }
            for typed in [false, true] {
                var received: BackendReply?, finished: Bool?
                session.send("core.save.list",
                             typedParameters: typed ? BackendTypedParameters(TrainerSaveRequest.list.wire.params) : nil,
                             operation: "fixture", announceSuccess: false, pureObservation: true, requiresTrustedTarget: false,
                             reply: { received = $0 }, completion: { finished = $0 })
                guard waitUntil(2, { finished == true }), let reply = received, let save = reply.save,
                      (reply.deferredBody != nil) == typed, (reply.projectedResult == nil) == typed,
                      save.malformedInventoryMetadata == malformed, save.snapshots?.count == 1 else {
                    fail("unexpected Save receipt projection for typed=\(typed), fields=\(fields)")
                }
                let encoded = try JSONEncoder().encode(save)
                if String(decoding: encoded, as: UTF8.self).contains("malformedInventoryMetadata") {
                    fail("the internal observation flag appeared on the wire")
                }
            }
        }

        let rejected: [Fields] = [
            ["snapshots": [backup("")]], ["snapshots": [row, ["id": id]]],
            ["snapshots": [row, backup(other)]],
            ["snapshots": [row.merging(["valid": 1]) { _, new in new }]],
            ["snapshots": [row.merging(["newerSchemaVersion": 2]) { _, new in new }]],
            ["pendingRestore": 1], ["pendingRestore": ["snapshotId": id, "preserveCurrent": 1]],
            ["pendingRestoreSnapshotIds": [""]], ["stateRefreshFailed": true],
        ]
        for fields in rejected {
            try list(fields)
            model.delete(ids: [id])
            model.restore(id: id, preserveCurrent: true)
            if model.busy || model.canDelete(id) || (model.error.isEmpty && model.pendingRestore?.unreadable != true) {
                fail("a malformed observation authorized a write: \(fields)")
            }
        }
        try list(["pendingRestore": ["snapshotId": id, "preserveCurrent": false]])
        if model.canDelete(id) { fail("unprotected queued backup when the auxiliary ID list was absent") }
        try list()
        model.delete(ids: [other])
        model.restore(id: other, preserveCurrent: true)
        if model.busy || FileManager.default.fileExists(atPath: log.path) {
            fail("an unreviewed ID reached the Worker")
        }
        try list(["snapshots": [backup("a"), row]])
        try respond(["operation": ["id": "a", "deleted": true], "snapshots": [backup(other)]])
        model.delete(ids: ["a", id])
        settle()
        if try String(contentsOf: log, encoding: .utf8) != "core.save.delete a\n" || model.notice != "host.save.notice.deletedOne" {
            fail("a canonically equivalent replacement entered the approved deletion batch")
        }

        let restored: Fields = ["snapshotId": id, "restored": true, "previousSnapshotId": NSNull()]
        let staged: Fields = ["snapshotId": id, "staged": true]
        let receipts: [(String, Fields, String?)] = [
            ("restore", restored, "host.save.notice.restored"),
            ("restore", staged, "host.save.notice.restoreStaged"),
            ("restore", ["snapshotId": other, "restored": true], nil),
            ("restore", ["snapshotId": id, "restored": true, "staged": 1], nil),
            ("restore", ["snapshotId": id, "restored": "no", "staged": true], nil),
            ("restore", ["snapshotId": id, "staged": true, "preserveCurrent": false], nil),
            ("apply", ["applied": false], ""),
            ("apply", ["applied": false, "restore": NSNull()], ""),
            ("apply", ["applied": true, "snapshotId": id, "restore": restored], "host.save.notice.pendingApplied"),
            ("apply", ["applied": false, "snapshotId": id, "restore": restored], nil),
            ("apply", ["applied": true, "snapshotId": id,
                       "restore": ["snapshotId": id, "restored": true, "staged": true]], nil),
            ("delete", ["id": other, "deleted": true], nil),
            ("delete", ["id": id, "deleted": 1], nil),
        ]
        let pending: Fields = ["snapshotId": id, "preserveCurrent": true, "canRetryWhileRunning": true]
        for (command, operation, expectedNotice) in receipts {
            try list(command == "apply" ? ["pendingRestore": pending] : [:])
            try respond(command == "apply" ? ["beforeWrite": pending, "operation": operation] : ["operation": operation])
            switch command {
            case "restore": model.restore(id: id, preserveCurrent: true)
            case "apply": model.retryStaged(reviewID: model.pendingReviewID)
            default: model.delete(ids: [id])
            }
            if !model.busy { fail("did not exercise the receipt for \(operation)") }
            settle()
            if let expectedNotice {
                if !model.error.isEmpty || model.notice != expectedNotice || !model.unconfirmedWrites.isEmpty {
                    fail("a valid write or no-op was not recognized: \(operation)")
                }
            } else {
                guard model.notice.isEmpty, model.unconfirmedWrites.count == 1 else {
                    fail("a contradictory operation was confirmed: \(operation)")
                }
                model.acknowledgeUnconfirmedWrite(id: model.unconfirmedWrites[0].id)
                model.delete(ids: [id])
                model.restore(id: id, preserveCurrent: true)
                if model.busy { fail("acknowledging an uncertain outcome authorized another write") }
            }
        }
        try list()
        try respond(["operation": ["id": id, "deleted": true]])
        model.delete(ids: [id])
        settle()
        if model.notice != "host.save.notice.deletedOne" || model.canDelete(id) {
            fail("a stale row reauthorized the confirmed deletion")
        }
        try list()
        try respond(["operation": restored, "snapshots": "unavailable"])
        model.restore(id: id, preserveCurrent: true)
        settle()
        if model.notice != "host.save.notice.restored" || !model.unconfirmedWrites.isEmpty || model.canDelete(id) {
            fail("a restore without a fresh inventory lost its receipt or left a stale row eligible")
        }
        try list()
        try respond(["operation": ["id": id, "deleted": true], "pendingRestoreSnapshotIds": [1]])
        model.delete(ids: [id])
        settle()
        if !model.unconfirmedWrites.isEmpty || model.notice != "host.save.notice.deletedOne" ||
            model.observationWarning != "host.save.warning.refreshFailed" || model.canDelete(id) {
            fail("invalid optional inventory erased a confirmed operation or permitted another deletion")
        }
        try checkQueue(model, respond: respond, list: list, log: log)
        try list(["snapshots": (0..<12).map { backup("row\($0)") }])
        checkOwnRows(model)
    }

    /// Typing a name, choosing another row and a new notice each stay where they belong.
    @MainActor
    private static func checkOwnRows(_ model: TrainerSaveManagerModel) {
        let localization = TrainerLocalizationStore(defaults: InMemoryDefaults()), desk = TrainerSaveManagerDesk()
        localization.language = .en
        var closes = 0
        let host = NSHostingView(rootView: TrainerSaveManagerView(model: model, desk: desk)
            .environment(\.trainerCloseToolWindow, { closes += 1 })
            .environmentObject(localization).trainerTheme(.standard))
        let window = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: 830, height: 900),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderBack(nil)
        defer { window.contentView = nil; window.close() }
        func all<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
            ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { all(type, in: $0) }
        }
        func track(_ row: TrainerSaveSnapshot) -> () -> Bool {
            let told = Mutex(false)
            withObservationTracking {
                _ = (desk.isSelected(row.id), desk.rename(of: row), desk.name(of: row, language: .en),
                     model.isCurrent(row), model.canRestore(row), model.canDelete(row.id), model.revealRequest)
            } onChange: { told.withLock { $0 = true } }
            return { told.withLock { $0 } }
        }
        let renamed = model.snapshots[1], chosen = model.snapshots[2], neighbour = model.snapshots[3]
        desk.beginRename(renamed, in: model, language: .en)
        // The editor takes the focus itself.
        guard waitUntil(2, { all(NSTextField.self, in: host).contains { $0.isEditable && $0.currentEditor() != nil } }),
              let field = all(NSTextField.self, in: host).first(where: \.isEditable),
              let editor = field.currentEditor() as? NSTextView,
              let history = all(NSScrollView.self, in: host).max(by: { ($0.documentView?.bounds.height ?? 0) < ($1.documentView?.bounds.height ?? 0) })
        else { fail("the history did not open a name editor") }
        history.contentView.scroll(to: NSPoint(x: 0, y: 30))
        history.reflectScrolledClipView(history.contentView)
        _ = waitUntil(0.1) { false }
        let menus = all(NSPopUpButton.self, in: host), frame = field.convert(field.bounds, to: nil), top = history.contentView.bounds.minY
        func settle(_ step: String, others quiet: () -> Bool) {
            _ = waitUntil(0.1) { false }
            // The lazy list may have loaded more rows. Those that it had stay.
            let now = all(NSPopUpButton.self, in: host), kept = menus.allSatisfy { menu in now.contains { $0 === menu } }
            guard !quiet(), kept, field.window === window, field.currentEditor() === editor, editor.string == "Bacxkup",
                  editor.selectedRange() == NSRange(location: 4, length: 0), desk.rename?.text == "Bacxkup",
                  history.contentView.bounds.minY == top else {
                fail("\(step) reached another row: told \(quiet()), menus kept \(kept), text \(editor.string) at \(editor.selectedRange()), "
                     + "editor kept \(field.currentEditor() === editor), place \(top) → \(history.contentView.bounds.minY)")
            }
        }
        let typed = track(neighbour)
        editor.setSelectedRange(NSRange(location: 3, length: 0))
        editor.insertText("x", replacementRange: editor.selectedRange())
        settle("typing a name", others: typed)
        guard field.convert(field.bounds, to: nil) == frame else { fail("typing a name moved its field") }

        let other = track(neighbour), own = track(chosen)
        desk.select([chosen.id])
        model.recordUnconfirmedWrite(id: UUID(), operation: "host.save.operation.rename")
        guard waitUntil(2, { nativeAccessibilityControls(host).contains { $0.text == localization.localized("host.save.error.writeUnconfirmed") } }), own()
        else { fail("the new notice or the chosen row is missing") }
        settle("choosing a row or a notice", others: other)
        func done() -> NativeAccessibilityControl? { namedNativeControl(host, role: "AXButton", name: localization.localized("host.done")) }
        _ = done()?.press()
        guard done()?.enabled == false, closes == 0 else { fail("Done closed the window over a name being typed") }
        editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        guard waitUntil(2, { desk.rename == nil && !desk.isRenaming }), !other(), closes == 0 else { fail("Escape did not end the rename alone") }
        guard waitUntil(2, { done()?.enabled == true }), done()?.press() == true, waitUntil(2, { closes == 1 }) else { fail("Done did not close the window") }
        model.acknowledgeUnconfirmedWrite(id: model.unconfirmedWrites[0].id)
    }

    @MainActor
    private static func checkQueue(
        _ model: TrainerSaveManagerModel, respond: (Fields) throws -> Void,
        list: (Fields) throws -> Void, log: URL
    ) throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        app.finishLaunching()
        prepareNativeFixture()
        let localization = TrainerLocalizationStore(defaults: InMemoryDefaults())
        localization.language = .en
        func queued(_ id: String) -> Fields {
            ["snapshots": [["id": id, "name": id, "valid": true]],
             "pendingRestore": ["snapshotId": id, "preserveCurrent": true, "canRetryWhileRunning": true],
             "pendingRestoreSnapshotIds": [id]]
        }
        try Data().write(to: log)
        try respond(queued("first"))
        let windows = TrainerToolWindowStore()
        let window = windows.open(id: "manager", title: "Manager", localization: localization, theme: .standard) {
            model.windowContent()
        }
        defer { window.close() }
        let root = window.contentView!
        func button(_ key: String) -> NativeAccessibilityControl? {
            namedNativeControl(root, role: "AXButton", name: localization.localized(key))
        }
        func waitForQueue(_ id: String) {
            let name = localization.localized("host.save.pendingRetry", arguments: [id])
            guard waitUntil(2, {
                root.layoutSubtreeIfNeeded()
                return !model.busy && namedNativeControl(root, role: "AXStaticText", name: name) != nil
                    && button("host.save.retryRestore")?.enabled == true && button("host.cancel")?.enabled == true
            }) else { fail("missing controls for queued backup \(id)") }
        }
        waitForQueue("first")
        let firstRetry = button("host.save.retryRestore")!, firstCancel = button("host.cancel")!
        let firstReview = model.pendingReviewID
        try list(queued("next"))
        waitForQueue("next")
        _ = firstRetry.press()
        _ = firstCancel.press()
        model.retryStaged(reviewID: firstReview)
        model.cancelStaged(reviewID: firstReview)
        if model.busy { fail("old controls acted on the replacement restore") }

        var noChange = queued("next")
        noChange["operation"] = ["applied": false]
        try respond(noChange)
        guard button("host.save.retryRestore")?.press() == true, waitUntil(2, { !model.busy }) else {
            fail("current Retry did not finish")
        }
        waitForQueue("next")
        let cancel = button("host.cancel")!
        try list(["pendingRestore": ["indeterminate": true]])
        guard waitUntil(2, { button("host.clearStatus")?.enabled == true }) else { fail("interruption not actionable") }
        _ = cancel.press()
        if model.busy { fail("a retired Cancel cleared an interruption") }
        try respond(["pendingRestore": ["indeterminate": true], "operation": ["cancelled": false]])
        guard button("host.clearStatus")?.press() == true, waitUntil(2, { !model.busy }),
              model.notice.isEmpty, model.unconfirmedWrites.isEmpty else { fail("cancel no-op announced a write") }

        try list(queued("final"))
        waitForQueue("final")
        let retry = button("host.save.retryRestore")!
        try list(["snapshots": "unreadable"])
        guard waitUntil(2, { button("host.save.retryRestore")?.enabled == false && button("host.cancel")?.enabled == false })
        else { fail("failed listing left queue actions enabled") }
        _ = retry.press()
        let attempts = try String(contentsOf: log, encoding: .utf8).split(separator: "\n")
        if model.busy || attempts != ["core.save.apply_staged next", "core.save.cancel_staged None"] {
            fail("unexpected queued writes: \(attempts)")
        }

        // An older Worker has no observation IDs. A visible change at the
        // last list invalidates the request, even for Unicode-equivalent IDs.
        try Data().write(to: log)
        try list(queued("caf\u{e9}"))
        try respond(queued("cafe\u{301}"))
        model.cancelStaged(reviewID: model.pendingReviewID)
        guard waitUntil(2, { !model.busy }), model.error == "host.save.error.stagedChanged" else {
            fail("a legacy cancellation followed a different backup")
        }
        try list(queued("same"))
        var newPins = queued("same")
        newPins["pendingRestoreSnapshotIds"] = ["same", "rollback"]
        try respond(newPins)
        model.retryStaged(reviewID: model.pendingReviewID)
        guard waitUntil(2, { !model.busy }), model.error == "host.save.error.stagedChanged",
              try Data(contentsOf: log).isEmpty else { fail("a legacy retry ignored a changed pin set") }

        let a = String(repeating: "a", count: 32), b = String(repeating: "b", count: 32)
        func observed(_ value: Any) -> Fields {
            var fields = queued("same")
            fields["pendingRestore"] = ["snapshotId": "same", "preserveCurrent": true,
                                        "canRetryWhileRunning": true, "observationId": value]
            return fields
        }
        try list(observed(a))
        waitForQueue("same")
        let previous = model.pendingReviewID
        var changed = observed(b)
        changed["rejectObservation"] = true
        try respond(changed)
        guard button("host.cancel")?.press() == true, waitUntil(2, { !model.busy }),
              model.error == "host.save.error.stagedChanged", model.pendingReviewID != previous,
              model.unconfirmedWrites.isEmpty else { fail("a rejected guarded cancellation was retried or lost") }
        waitForQueue("same")
        model.cancelStaged(reviewID: previous)
        if model.busy { fail("a fresh queue inherited its predecessor's approval") }
        try respond(["operation": ["cancelled": true, "observationId": b]])
        guard button("host.cancel")?.press() == true, waitUntil(2, { !model.busy }),
              model.notice == "host.save.notice.pendingCancelled", model.pendingRestore == nil else {
            fail("a fresh guarded cancellation was not confirmed")
        }

        for retry in [true, false] {
            try list(observed(a))
            let operation: Fields = retry ? ["applied": false, "observationId": b] : ["cancelled": true]
            try respond(["operation": operation])
            if retry { model.retryStaged(reviewID: model.pendingReviewID) }
            else { model.cancelStaged(reviewID: model.pendingReviewID) }
            guard waitUntil(2, { !model.busy }), model.unconfirmedWrites.count == 1,
                  model.pendingReviewID == nil, model.notice.isEmpty else {
                fail("a broken observation echo confirmed a guarded request")
            }
            model.acknowledgeUnconfirmedWrite(id: model.unconfirmedWrites[0].id)
        }
        for bad in [observed(NSNull()), observed(1), observed(""), observed(a + "x"), queued("same")] {
            try list(bad)
            guard model.pendingReviewID == nil, model.pendingRestore?.unreadable == true else {
                fail("missing or malformed observation ID re-enabled legacy requests")
            }
        }
        let guarded = try String(contentsOf: log, encoding: .utf8).split(separator: "\n").map(String.init)
        if guarded != ["core.save.cancel_staged None \(a)", "core.save.cancel_staged None \(b)",
                       "core.save.apply_staged same \(a)", "core.save.cancel_staged None \(a)"] {
            fail("guarded request downgraded, retried, or changed subject: \(guarded)")
        }
    }
}
