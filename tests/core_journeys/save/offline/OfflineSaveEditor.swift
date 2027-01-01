@testable import TrainerCore

import AppKit
import SwiftUI
import Synchronization

@MainActor
@main struct OfflineEditor {
    static func ownership(_ model: TrainerSaveEditorModel, _ session: TrainerBackendSession, peer: URL) throws {
        func wait(_ label: String, _ ready: () -> Bool) {
            let end = Date().addingTimeInterval(6)
            while !ready() && Date() < end { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
            precondition(ready(), "\(label): \(model.failures)")
        }
        let content = model.windowContent()
        model.open(language: .en)
        wait("initial document") { !model.busy && !model.queryLoading && model.rows.first?.name == "Amount" }
        let previousAction = model.rows[0]
        precondition(content.canClose() && content.approveClose(.window) { _ in preconditionFailure() })
        precondition(content.approveClose(.application) { _ in preconditionFailure() })
        let cleanRevision = content.closeRevision()

        // The picker must not redirect stale IDs to visually identical files.
        let source = "main/café.json", target = "main/cassé.json"
        model.beginRepair()
        model.selectRepairSource(source.decomposedStringWithCanonicalMapping)
        model.selectRepairTarget(target)
        precondition(!model.canPreviewRepair, "Changed source authorized a preview")
        model.selectRepairSource(source)
        precondition(model.canPreviewRepair)
        model.selectRepairTarget(target.decomposedStringWithCanonicalMapping)
        precondition(!model.canPreviewRepair, "Changed target authorized a preview")
        model.beginRepair()

        // Core and its Worker share one recovery slot across the live editor
        // and all backup windows. The fixture deliberately reuses the token.
        let backup = TrainerSaveEditorModel(session: session, snapshotID: "source-backup", repairState: model.repairState)
        backup.refreshInventory()
        wait("backup inventory") { !backup.busy && !backup.recoverySources.isEmpty }
        func preview(_ editor: TrainerSaveEditorModel) -> TrainerSaveRecoveryPlan {
            editor.beginRepair()
            editor.selectRepairSource("main/Slot1.json")
            editor.selectRepairTarget("main/Damaged.json")
            editor.previewRepair()
            wait("recovery preview") { !editor.busy && editor.repairPlan != nil }
            return editor.repairPlan!
        }
        let livePlan = preview(model)
        let backupPlan = preview(backup)
        precondition(livePlan.confirmationID == backupPlan.confirmationID && backupPlan.snapshotID == "source-backup")
        model.confirmRepair()
        precondition(!model.busy && model.repairPlan == nil && model.canPreviewRepair,
                     "A superseded live preview could confirm another window's backup")
        precondition(backup.repairPlan?.reviewID == backupPlan.reviewID)
        // A failed listing retires the selection even when no workspace
        // was opened and the next successful listing has the same paths.
        let invalidInventory = peer.deletingLastPathComponent().appendingPathComponent("bad-inventory")
        try Data("malformed".utf8).write(to: invalidInventory)
        backup.refreshInventory()
        wait("Malformed backup inventory") { !backup.busy && backup.failures["inventory"] != nil }
        backup.confirmRepair()
        precondition(!backup.busy && backup.repairPlan == nil && !backup.canChooseRepair)
        precondition(backup.recoverySources.isEmpty && backup.recoveryTargets.isEmpty)
        try FileManager.default.removeItem(at: invalidInventory)
        backup.refreshInventory()
        wait("Fresh backup inventory") { !backup.busy && backup.canChooseRepair && !backup.recoveryTargets.isEmpty }
        precondition(backup.repairSourceID.isEmpty && backup.repairTargetID.isEmpty && backup.repairPlan == nil)

        // Both requests are issued on this main-actor turn. The earlier
        // asynchronous preview must not repopulate a later listing.
        backup.selectRepairSource("main/Slot1.json")
        backup.selectRepairTarget("main/Damaged.json")
        backup.previewRepair()
        backup.refreshInventory()
        wait("Replacement backup inventory") { !backup.busy && backup.canChooseRepair }
        precondition(backup.recovery.prepared == nil && backup.repairSourceID.isEmpty && backup.repairTargetID.isEmpty)
        backup.beginRepair()
        model.beginRepair()

        let wrongOpen = peer.deletingLastPathComponent().appendingPathComponent("wrong-open")
        try Data().write(to: wrongOpen)
        model.selectedSourceID = "main/Slot2.json"
        model.openSelection()
        wait("open cannot bind another source") { !model.busy && model.failures["open"]?.key == "host.saveEditor.invalidResponse" }
        precondition(model.workspaceID == "editor" && model.selectedSourceID == "main/Slot1.json"
                        && model.selectedTargetID == "main/Slot1.json" && model.canEditRows)
        try FileManager.default.removeItem(at: wrongOpen)

        // Entry IDs are opaque bytes. Two Unicode spellings and the name of
        // the failed Open operation must each own an independent draft error.
        func row(_ id: String) throws -> TrainerSaveEditorRow {
            let json = """
            {"id":"\(id)","baselineGeneration":"original","domain":"general","name":"Value",
             "englishName":"Value","group":"Group","groupId":"group","owner":"Owner","ownerId":"owner",
             "valueType":"json","displayValue":"{}","editable":true,"operations":["set"],"choices":[]}
            """
            return try JSONDecoder().decode(TrainerSaveEditorRow.self, from: Data(json.utf8))
        }
        let composed = try row("caf\u{e9}"), decomposed = try row("cafe\u{301}"), open = try row("open")
        let existing = model.failures.count
        for entry in [composed, decomposed, open] {
            precondition(!model.commitSheet(entry, text: "{", workspace: model.workspaceID))
        }
        precondition(model.failures.count == existing + 3, "Draft and operation errors collided")
        precondition(model.failures[.entry(open.byteID)]?.key == "host.saveEditor.invalidValue")
        precondition(model.failures["open"]?.key == "host.saveEditor.invalidResponse")
        model.discardDraft(decomposed, workspace: model.workspaceID)
        precondition(model.hasFailedDraft(composed) && !model.hasFailedDraft(decomposed))
        precondition(model.failures[.entry(composed.byteID)]?.key == "host.saveEditor.invalidValue")
        precondition(model.failures[.entry(decomposed.byteID)] == nil)
        model.discardDraft(composed, workspace: model.workspaceID)
        model.discardDraft(open, workspace: model.workspaceID)
        precondition(model.failures.count == existing && model.failures["open"]?.key == "host.saveEditor.invalidResponse")

        // Typing precedes a target click, but its debounce expires before the target reply.
        let hold = peer.deletingLastPathComponent().appendingPathComponent("hold-target")
        try Data().write(to: hold)
        model.search = "old"
        model.searchChanged()
        model.selectTarget("main/Slot2.json", baseline: "original")
        wait("search issued on the old target binding") { model.hasWorkspaceLock && model.queryLoading }
        try FileManager.default.removeItem(at: hold)
        wait("search restored without manual refresh") {
            !model.busy && !model.queryLoading && model.selectedTargetID == "main/Slot2.json"
                && model.search == "old" && model.rows.first?.name == "Obsolete"
        }
        // No stale issued request: this target switch must not fetch the page again.
        model.selectTarget("main/Slot1.json", baseline: "original")
        wait("idle retarget") { !model.busy && model.selectedTargetID == "main/Slot1.json" }

        // Same workspace, generation and entry ID, but the action value changed.
        model.performRowAction(previousAction, workspace: model.workspaceID)
        precondition(!model.busy, "A retained action staged its old value")
        model.performRowAction(model.rows[0], workspace: model.workspaceID)
        var quit: Bool?
        precondition(!content.canClose() && !content.approveClose(.application) { quit = $0 })
        wait("quit sees newly staged edit") { model.confirmingClose && model.review.count == 1 }
        precondition(quit == nil && content.closeRevision() != cleanRevision)
        model.resolveClose(discard: false)
        precondition(quit == false && model.canApply && model.review.actions.first?.value == .int(46))

        let pinned = model.workspaceID, draft = model.review
        let forged = peer.deletingLastPathComponent().appendingPathComponent("wrong-retarget")
        for field in ["workspace", "target", "source", "review"] {
            try Data(field.utf8).write(to: forged)
            model.selectTarget("main/Slot2.json", baseline: "original")
            wait("wrong retarget " + field) { !model.busy && model.failures["target"]?.key == "host.saveEditor.invalidResponse" }
            precondition(model.workspaceID == pinned && model.selectedTargetID.isEmpty && !model.canApply && model.review == draft)
        }
        try FileManager.default.removeItem(at: forged)
        model.selectTarget("main/Slot1.json", baseline: "original")
        wait("explicit target restores draft") { !model.busy && model.canApply && model.review == draft }

        // A refusal proves the old target remains. An unknown receipt after the peer retargeted does not.
        try Data("definite".utf8).write(to: forged)
        model.selectTarget("main/Slot2.json", baseline: "original")
        wait("definite refusal keeps prior target") {
            !model.busy && model.failures["target"]?.key == "host.saveEditor.targetChanged"
        }
        precondition(model.selectedTargetID == "main/Slot1.json" && model.canApply && model.review == draft)
        try Data("unknown".utf8).write(to: forged)
        model.selectTarget("main/Slot2.json", baseline: "original")
        wait("unconfirmed retarget withdraws write authority") {
            !model.busy && model.failures["target"]?.key == "host.save.error.incomplete"
        }
        precondition(model.workspaceID == pinned && model.selectedTargetID.isEmpty && !model.canApply && model.review == draft)
        model.apply(baseline: "original") // must not dispatch a write to the changed slot
        try FileManager.default.removeItem(at: forged)
        model.selectTarget("main/Slot1.json", baseline: "original")
        wait("explicit target after unknown") { !model.busy && model.canApply && model.review == draft }

        var window: Bool?
        quit = nil
        precondition(!content.approveClose(.window) { window = $0 })
        precondition(!content.approveClose(.application) { quit = $0 })
        model.resolveClose(discard: true)
        precondition(quit == true && window == nil && model.workspaceID == "editor")
        content.onClose()
        wait("discard releases only the workspace") { model.workspaceID == nil && !session.currentStatus.busy }
        precondition(model.review.count == 0 && !model.canChooseRepair && model.recoveryTargets.isEmpty)
        let backend = session.lifecycleID
        precondition(backup.canChooseRepair && backup.workspaceID == nil)
        session.stop()
        wait("Worker stopped") { session.lifecycleID != backend }
        precondition(!backup.canChooseRepair && backup.recoverySources.isEmpty && backup.recoveryTargets.isEmpty)
    }

    private static func browse(_ model: TrainerSaveEditorModel, peer: URL) throws {
        let localization = TrainerLocalizationStore(defaults: InMemoryDefaults(), defaultLanguage: .en)
        model.pageSize = 12
        let host = NSHostingView(rootView: TrainerSaveEditorView(model: model)
            .environmentObject(localization).trainerTheme(.standard))
        let window = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: 920, height: 660),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderBack(nil)
        defer { window.contentView = nil; window.close(); model.close() }

        func views<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
            (view as? T).map { [$0] } ?? view.subviews.flatMap { views(type, in: $0) }
        }
        func results() -> NSScrollView? {
            views(NSScrollView.self, in: host).first {
                ($0.documentView?.bounds.height ?? 0) > $0.contentView.bounds.height + 100
            }
        }
        func wait(_ label: String, _ ready: () -> Bool) {
            let deadline = Date().addingTimeInterval(5)
            // SwiftUI can still apply the accepted page's scroll request on
            // the next layout pass, before a reader can scroll it manually.
            var previous = false
            repeat {
                RunLoop.current.run(until: Date().addingTimeInterval(0.02))
                host.layoutSubtreeIfNeeded()
                let current = ready()
                if previous && current { return }
                previous = current
            } while Date() < deadline
            fatalError("\(label): \(model.failures), \(model.rows.first?.name ?? "empty"), \(String(describing: results()?.contentView.bounds))")
        }
        func expectTop(_ name: String) {
            wait("First row of \(name) was not shown") {
                model.canBrowse && model.failures["query"] == nil && model.rows.first?.name == name &&
                    abs(results()?.contentView.bounds.minY ?? .infinity) < 1
            }
        }
        func retry(_ domain: String) {
            wait("Query failure for \(domain)") {
                model.selectedDomainID == domain && !model.queryLoading && model.failures["query"] != nil
            }
            let empty = localization.localized("host.saveEditor.empty")
            let refresh = localization.localized("host.saveEditor.refreshRows")
            wait("A failed query displayed a previous page or a false empty result") {
                results() == nil && namedNativeControl(host, role: "AXStaticText", name: empty) == nil &&
                    namedNativeControl(host, role: "AXButton", name: localization.localized("host.saveEditor.next")) == nil
            }
            precondition(!model.canBrowse && !model.canNextPage && !model.canPreviousPage)
            precondition(model.rows.isEmpty && model.total == 0 && model.offset == 0)
            let button = nativeAccessibilityControls(host).first { $0.role == "AXButton" && $0.label == refresh }
            precondition(button?.enabled == true && button?.press() == true)
        }
        func scrollDown() {
            guard let scroll = results(), let document = scroll.documentView else { fatalError("Missing results") }
            let clip = scroll.contentView
            clip.scroll(to: NSPoint(x: 0, y: document.bounds.height - clip.bounds.height - 40))
            scroll.reflectScrolledClipView(clip)
            wait("Scrolling the result list") { clip.bounds.minY > 40 }
        }
        retry("advanced")
        expectTop("advanced.root..0")
        let previousAction = namedNativeControl(host, role: "AXButton", name: "Sample row action")!
        let previousDetail = namedNativeControl(host, role: "AXButton", name: localization.localized("host.saveEditor.detail"))!
        precondition(previousAction.enabled && previousDetail.enabled)
        scrollDown()
        model.nextPage()
        expectTop("advanced.root..12")
        _ = previousAction.press()
        _ = previousDetail.press()
        precondition(!model.busy && model.editingRow == nil, "A control still targeted the previous page")
        scrollDown()
        let secondPageY = results()!.contentView.bounds.minY
        localization.language = .zhCN
        wait("Second page translation") { model.language == .zhCN && model.canBrowse && model.hasCurrentReview }
        precondition(model.offset == 12 && model.rows.first?.name == "advanced.root..12",
                     "Changing language reset the reader to the first page")
        precondition(abs((results()?.contentView.bounds.minY ?? .infinity) - secondPageY) < 1)

        let wrong = peer.deletingLastPathComponent().appendingPathComponent("wrong-query")
        try Data("workspaceId".utf8).write(to: wrong)
        localization.language = .en
        wait("Failed translation") { model.language == .en && !model.queryLoading && model.failures["query"] != nil }
        precondition(!model.canBrowse && !model.canPreviousPage && !model.canNextPage && model.offset == 12)
        try FileManager.default.removeItem(at: wrong)
        let refresh = localization.localized("host.saveEditor.refreshRows")
        let button = namedNativeControl(host, role: "AXButton", name: refresh)
        precondition(button?.enabled == true && button?.press() == true)
        wait("Retry second page translation") { model.canBrowse && model.failures["query"] == nil }
        precondition(model.offset == 12 && model.canPreviousPage)
        model.previousPage()
        expectTop("advanced.root..0")

        model.nextPage()
        expectTop("advanced.root..12")
        scrollDown()
        guard let search = views(NSTextField.self, in: host).first(where: { $0.isEditable }),
              window.makeFirstResponder(search), let editor = search.currentEditor() as? NSTextView else {
            fatalError("Missing search field")
        }
        editor.insertText("trial", replacementRange: editor.selectedRange())
        retry("advanced")
        expectTop("advanced.root.trial.0")
        precondition(search.currentEditor() === editor && editor.string == "trial")
        scrollDown()
        editor.insertText("sample", replacementRange: NSRange(location: 0, length: 5))
        expectTop("advanced.root.sample.0")
        precondition(search.currentEditor() === editor && editor.string == "sample")

        scrollDown()
        model.browse(model.rows.last!, workspace: model.workspaceID)
        expectTop("advanced.folder-11.sample.0")
        scrollDown()
        model.browse(model.breadcrumbs.first!, workspace: model.workspaceID, baseline: model.baselineGeneration)
        expectTop("advanced.root.sample.0")
        scrollDown()
        let y = results()!.contentView.bounds.minY
        model.query()
        wait("Same-page refresh") { model.canBrowse }
        precondition(results()?.contentView.bounds.minY == y && search.currentEditor() === editor)
        localization.language = .zhCN
        wait("Translation") { model.language == .zhCN && model.canBrowse && model.hasCurrentReview }
        precondition(abs((results()?.contentView.bounds.minY ?? .infinity) - y) < 1)
        precondition(search.currentEditor() === editor && editor.string == "sample" && model.failures.isEmpty)
        model.selectDomain("discovery")
        retry("discovery")
        expectTop("discovery.root.sample.0")
        scrollDown()
        model.query()
        wait("A failed refresh must preserve the accepted page") {
            model.canBrowse && model.failures["query"] != nil && (results()?.contentView.bounds.minY ?? 0) > 40
        }
        model.query()
        wait("Refreshing the same page after a failure") {
            model.canBrowse && model.failures["query"] == nil && (results()?.contentView.bounds.minY ?? 0) > 40
        }
        model.selectDomain("café")
        expectTop("café.root.sample.0")
        for field in ["domain", "row.domain", "domains", "workspaceId", "baselineGeneration", "row.baselineGeneration",
                      "nextOffset", "offset", "total"] {
            try Data(field.utf8).write(to: wrong)
            model.query()
            wait("Refresh with a mismatched \(field)") { !model.queryLoading }
            precondition(model.failures["query"]?.key == "host.saveEditor.invalidResponse", "Accepted \(field)")
            precondition(model.rows.first?.name == "café.root.sample.0" && model.selectedDomain?.title == "Café")
        }
        for field in ["repeat", "gap"] {
            try Data(field.utf8).write(to: wrong)
            model.nextPage()
            wait("Next returned a \(field)") { !model.queryLoading }
            precondition(model.failures["query"]?.key == "host.saveEditor.invalidResponse", "Accepted \(field)")
            precondition(model.rows.first?.name == "café.root.sample.0" && model.offset == 0 && model.canNextPage)
        }
        // A group spanning the requested offset is legal, including more
        // rows than the limit. A later refresh may remove the tail.
        try Data("group".utf8).write(to: wrong)
        model.nextPage()
        wait("Grouped page") { model.canBrowse && model.offset == 11 && model.nextOffset == 24 }
        precondition(model.rows.count == 13 && model.canPreviousPage && model.canNextPage)
        try FileManager.default.removeItem(at: wrong)
        model.nextPage()
        wait("Page after a group") { model.canBrowse && model.offset == 24 }
        localization.language = .en
        wait("Translated page after a group") { model.language == .en && model.canBrowse && model.offset == 24 }
        model.previousPage()
        wait("Translation lost the grouped page history") { model.canBrowse && model.offset == 11 }
        try Data("shrink".utf8).write(to: wrong)
        localization.language = .zhCN
        wait("Shortened results") { model.language == .zhCN && model.canBrowse && model.rows.isEmpty && model.total == 3 }
        precondition(model.canPreviousPage && !model.canNextPage && model.offset == model.total)
        try FileManager.default.removeItem(at: wrong)
        model.previousPage()
        expectTop("café.root.sample.0")
        precondition(search.currentEditor() === editor && editor.string == "sample")
        editor.insertText("empty", replacementRange: NSRange(location: 0, length: 6))
        wait("An accepted empty page must still show the no-match message") {
            model.canBrowse && model.failures["query"] == nil && model.rows.isEmpty &&
                namedNativeControl(host, role: "AXStaticText", name: localization.localized("host.saveEditor.empty")) != nil
        }
        // The same document opened again is another owner of the same choices.
        editor.insertText("choice", replacementRange: NSRange(location: 0, length: 5))
        expectTop("Rarity")
        guard let earlier = views(NSPopUpButton.self, in: host).first(where: { $0.identifier?.rawValue == "Rarity" })?.openedItems.first,
              let earlierTarget = earlier.target, let earlierAction = earlier.action else { fatalError("Missing original choice action") }
        let opened = model.documentID
        model.openSelection()
        wait("The document opened again") { model.documentID != opened && model.canBrowse && model.search.isEmpty && search.stringValue.isEmpty }
        precondition(search.window === window && window.makeFirstResponder(search) && search.currentEditor() === editor)
        editor.insertText("choice", replacementRange: NSRange(location: 0, length: 0))
        expectTop("Rarity")
        @MainActor
        func assertRetiredChoice(_ item: NSMenuItem, target: AnyObject, action: Selector) {
            let permission = item.isEnabled
            item.isEnabled = true
            let delivered = NSApp.sendAction(action, to: target, from: item)
            item.isEnabled = permission
            precondition(delivered, "The retained native sender did not reach its original target")
            precondition(!model.busy && model.review.count == 0, "A menu of an earlier owner staged a choice")
        }
        assertRetiredChoice(earlier, target: earlierTarget, action: earlierAction)
        // Two values that compare equal as Swift Strings are two choices.
        wait("The choice with the exact value") {
            namedNativeControl(host, role: "AXPopUpButton", name: "Accent")?.valueText == "Dot second"
        }
        // The choices can come back in another order while their menu is open.
        guard let popup = views(NSPopUpButton.self, in: host).first(where: { $0.identifier?.rawValue == "Rarity" }),
              let alpha = popup.openedItems.first(where: { $0.title == "Alpha" }), let menu = popup.menu else { fatalError("Missing choices") }
        menu.delegate?.menuWillOpen?(menu)
        let reordered = peer.deletingLastPathComponent().appendingPathComponent("reordered")
        try Data().write(to: reordered)
        model.query()
        wait("Reordered choices") { model.canBrowse && model.rows.first?.choices.map(\.name) == ["Beta", "Alpha"] }
        precondition(popup.itemArray.contains { $0 === alpha } && alpha.title == "Alpha" && alpha.isEnabled)
        NSApp.sendAction(alpha.action!, to: alpha.target, from: alpha)
        menu.delegate?.menuDidClose?(menu)
        wait("Staging a choice") { !model.busy && model.canBrowse }
        precondition(model.failures.isEmpty && popup.openedItems.map(\.title) == ["Beta", "Alpha"])
        // The Worker can preserve domain, entry and choices while replacing the
        // owning row with canonically equivalent but byte-distinct owner IDs.
        guard let beta = popup.openedItems.first(where: { $0.title == "Beta" }),
              let betaTarget = beta.target, let betaAction = beta.action else { fatalError("Missing owner choice") }
        menu.delegate?.menuWillOpen?(menu)
        let priorRow = model.rows[0], priorOwner = model.choiceOwner(priorRow)
        let ownerSpelling = peer.deletingLastPathComponent().appendingPathComponent("choice-owner")
        try Data().write(to: ownerSpelling)
        model.query()
        wait("The replacement choice owner") {
            model.canBrowse && model.rows.first?.ownerId.utf8.elementsEqual("cafe\u{301}".utf8) == true &&
                model.rows.first?.choices.map(\.name) == ["Beta", "Alpha"] &&
                views(NSPopUpButton.self, in: host).contains { $0.identifier?.rawValue == "Rarity" }
        }
        precondition(model.documentID == priorOwner.document && model.rows[0].byteID == priorRow.byteID &&
                     model.rows[0].domain == priorRow.domain && model.rows[0].ownerId == priorRow.ownerId &&
                     model.choiceOwner(model.rows[0]) != priorOwner)
        assertRetiredChoice(beta, target: betaTarget, action: betaAction)
        menu.delegate?.menuDidClose?(menu)

        // Retarget keeps the same workspace/baseline/row, but is a new document
        // authority. Deliver the actual held native item after this transition.
        guard let currentPopup = views(NSPopUpButton.self, in: host).first(where: { $0.identifier?.rawValue == "Rarity" }),
              let currentBeta = currentPopup.openedItems.first(where: { $0.title == "Beta" }),
              let currentTarget = currentBeta.target, let currentAction = currentBeta.action,
              let currentMenu = currentPopup.menu else { fatalError("Missing current choice") }
        currentMenu.delegate?.menuWillOpen?(currentMenu)
        let previousWorkspace = model.workspaceID, previousBaseline = model.baselineGeneration
        let previousOwner = model.choiceOwner(model.rows[0])
        model.selectTarget("main/Slot2.json", baseline: previousBaseline)
        wait("Choice document retarget") {
            model.canBrowse && model.selectedTargetID == "main/Slot2.json" &&
                model.documentID != previousOwner.document
        }
        precondition(model.workspaceID == previousWorkspace && model.baselineGeneration == previousBaseline &&
                     model.choiceOwner(model.rows[0]).entry == previousOwner.entry &&
                     model.choiceOwner(model.rows[0]).owner == previousOwner.owner)
        assertRetiredChoice(currentBeta, target: currentTarget, action: currentAction)
        currentMenu.delegate?.menuDidClose?(currentMenu)
        // The search field is disabled while the target changes.
        wait("The search field after the retarget") { search.isEnabled }
        precondition(search.window === window && window.makeFirstResponder(search) && search.currentEditor() === editor)
        // A field editor keeps the completion captured when editing began.
        // Changing only the label must still validate its draft on focus loss.
        editor.insertText("scalar", replacementRange: NSRange(location: 0, length: 6))
        expectTop("数量")
        let fields = views(NSTextField.self, in: host).filter { $0.isEditable }
        let field = fields.first { $0.stringValue == "42" }!
        let other = fields.first { $0.stringValue == "43" }!
        let sibling = fields.first { $0.stringValue == "44" }!
        // The first owner's second entry must follow its first, even though
        // the other owner's canonically equivalent ID was interleaved.
        func centerY(_ view: NSView) -> CGFloat { view.convert(view.bounds, to: host).midY }
        precondition(abs(centerY(field) - centerY(sibling)) < abs(centerY(field) - centerY(other)))
        precondition(window.makeFirstResponder(field))
        let input = field.currentEditor() as! NSTextView
        input.insertText("invalid", replacementRange: NSRange(location: 0, length: 2))
        let amount = model.rows[0]
        wait("Numeric draft") { model.textDraft(amount) == "invalid" }
        // Mouse-down on a guarded action must leave the draft alone until
        // activation. Exercise the click observer without pressing a button.
        for (role, key) in [("AXButton", "host.done"), ("AXButton", "host.saveEditor.read"),
                            ("AXPopUpButton", "host.saveEditor.readSourcePicker")] {
            let label = localization.localized(key)
            guard let control = namedNativeControl(host, role: role, name: label), !control.frame.isEmpty else {
                fatalError("Missing guarded control \(label)")
            }
            let frame = window.convertFromScreen(control.frame)
            let event = NSEvent.mouseEvent(
                with: .leftMouseDown, location: NSPoint(x: frame.midX, y: frame.midY),
                modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: 1
            )!
            precondition(event.window === window && window.firstResponder === input)
            _ = TrainerTextEditingDismissal.handle(event, in: window)
            precondition(field.currentEditor() === input && input.string == "invalid", "Lost draft at \(label)")
        }
        // An independent draft changes while this native editor owns focus.
        // No review or protection change should be needed to refresh it.
        for draft: String? in ["104", "107", nil] {
            model.updateTextDraft(draft, row: model.rows[2], workspace: model.workspaceID)
            wait("Sibling draft") {
                sibling.window === window && sibling.stringValue == (draft ?? "44") &&
                    other.stringValue == "43" && model.textDraft(amount) == "invalid" &&
                    field.currentEditor() === input && input.string == "invalid"
            }
        }
        localization.language = .en
        wait("Translated numeric field") { model.rows.first?.name == "Amount" && model.canBrowse && model.hasCurrentReview }
        precondition(field.currentEditor() === input && window.makeFirstResponder(nil))
        wait("Rejection of a translated numeric draft") { model.hasFailedDraft(amount) && model.hasUnsavedDrafts }
    }

    static func main() throws {
        let args = CommandLine.arguments
        let process = BackendProcess(executableURL: URL(fileURLWithPath: args[1]), argumentsPrefix: ["-I", "-S"])
        let session = TrainerBackendSession(client: BackendClient(process: process))
        try session.start(
            descriptor: GameModuleDescriptor(
                id: "offline", displayName: "Offline", targetProcessName: "Offline", targetBundleIdentifier: "",
                expectedHostProtocolVersion: 6, expectedModuleProtocolVersion: 1, supportsSaveManagement: true
            ),
            backendScriptURL: URL(fileURLWithPath: args[2]),
            applyPayload: { _ in }, resetGameState: {}, log: { _ in }
        )
        if args.last == "--ownership" {
            try ownership(TrainerSaveEditorModel(session: session), session, peer: URL(fileURLWithPath: args[2]))
            return
        }
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        app.finishLaunching()
        prepareNativeFixture()
        if args.last == "--browse" {
            try browse(TrainerSaveEditorModel(session: session, offersRecovery: false), peer: URL(fileURLWithPath: args[2]))
            session.stop()
            print("core_save_editor_browsing_ok")
            return
        }
        recordPhase("offline.open-tool-windows")
        let localization = TrainerLocalizationStore(defaults: InMemoryDefaults())
        localization.language = .en
        let recoveryState = TrainerSaveRecoveryState()
        let model = TrainerSaveEditorModel(session: session, repairState: recoveryState)
        let manager = TrainerSaveManagerModel(session: session)
        model.saveManager = manager
        recoveryState.saveManager = manager
        let windows = TrainerToolWindowStore()
        var managementOpens = 0
        let editorAction = TrainerManagementAction(.saveEditor, localization: localization) { [weak windows] in
            windows?.open(id: "offline", title: "Editor", localization: localization, theme: .standard) {
                model.windowContent()
            }
        }
        windows.makeSaveManagementAction = { [weak windows] localization, theme in
            .init(canOpen: { !manager.busy }, open: { snapshotID in
                managementOpens += 1
                manager.requestReveal(snapshotID: snapshotID)
                windows?.open(id: "manager", title: "Manager", localization: localization, theme: theme) {
                    manager.windowContent(currentEditor: editorAction)
                }
            })
        }
        let originalManager = manager.windowContent(currentEditor: editorAction)
        let managerWindow = windows.open(id: "manager", title: "Manager", localization: localization, theme: .standard) {
            originalManager
        }
        let window = windows.open(id: "offline", title: "Editor", localization: localization, theme: .standard) {
            model.windowContent()
        }
        let root = window.contentView!
        func wait(_ message: String, until ready: () -> Bool) {
            recordPhase("offline.wait: \(message)")
            let deadline = Date().addingTimeInterval(6)
            repeat {
                RunLoop.current.run(until: Date().addingTimeInterval(0.02))
                root.layoutSubtreeIfNeeded()
                if ready() { return }
            } while Date() < deadline
            fatalError("\(message); failures: \(model.failures)")
        }
        wait("Manager did not observe initial backups") {
            !manager.busy && managerWindow.isVisible && manager.snapshots.map(\.id) == ["auto-old", "manual"]
        }
        let oldBackup = manager.snapshots[0]
        precondition(manager.canRestore(oldBackup) && manager.canDelete(oldBackup.id))
        func openManager() -> NativeAccessibilityControl? {
            nativeAccessibilityControls(root).first { $0.identifier == "trainer.save.openManagement" && $0.enabled }
        }
        wait("Save Management link becomes available") { openManager() != nil }
        precondition(openManager()?.press() == true)
        wait("Editor opens the existing Save Management") {
            managementOpens == 1 && managerWindow.isVisible && manager.revealRequest == nil
        }
        // Leave the manager as the key tool window, then interact with its
        // sibling Editor. Native tool windows must not implicitly close.
        recordPhase("offline.sibling-window-click")
        managerWindow.makeKeyAndOrderFront(nil)
        FixtureSheetGesture.click(in: window)
        RunLoop.current.run(until: Date().addingTimeInterval(0.08))
        precondition(managerWindow.isVisible && windows.owns(managerWindow) && window.isVisible,
                     "clicking a sibling tool window closed Save Management")
        func backToEditor() -> NativeAccessibilityControl? {
            nativeAccessibilityControls(managerWindow.contentView!).first { $0.identifier == "trainer.save.openEditor" && $0.enabled }
        }
        wait("Save Editor link becomes available") { backToEditor() != nil }
        precondition(backToEditor()?.press() == true)
        wait("Save Management returns to the existing Save Editor") {
            window.isVisible && windows.owns(window) && managerWindow.isVisible
        }
        func field(_ view: NSView) -> NSTextField? {
            if let input = view as? NSTextField, input.identifier?.rawValue == "Amount" { return input }
            return view.subviews.lazy.compactMap(field).first
        }
        func button() -> NativeAccessibilityControl? {
            namedNativeControl(root, role: "AXButton", name: localization.localized("host.saveEditor.applyChanges"))
        }
        func shows(_ key: String, arguments: [String] = []) -> Bool {
            let text = localization.localized(key, arguments: arguments)
            return text != key && namedNativeControl(root, role: "AXStaticText", name: text) != nil
        }
        func edit(_ amount: Int) {
            guard let input = field(root), input.isEnabled, window.makeFirstResponder(input),
                  let editor = input.currentEditor() as? NSTextView else { fatalError("Amount not editable") }
            editor.selectAll(nil)
            editor.insertText(String(amount), replacementRange: editor.selectedRange())
            editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
            window.makeFirstResponder(nil)
            wait("Draft \(amount) not staged") {
                !model.busy && !model.queryLoading && model.review.actions.map(\.value) == [.int(amount)]
            }
        }
        @discardableResult
        func fileMenu(_ view: NSView, _ title: String, _ id: String, choose: Bool = true) -> () -> Void {
            // Exercise the actual SwiftUI Picker and its enabled native menu
            // item in AppKit's nested tracking loop, without moving the mouse.
            var action: (() -> Void)?
            let observer = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification,
                                                                   object: nil, queue: .main) { notification in
                MainActor.assumeIsolated {
                    guard let menu = notification.object as? NSMenu else { return }
                    RunLoop.main.perform(inModes: [.eventTracking]) {
                        MainActor.assumeIsolated {
                            defer { menu.cancelTrackingWithoutAnimation() }
                            guard let index = menu.items.firstIndex(where: { $0.title == id && $0.isEnabled }) else { return }
                            if choose {
                                action = { menu.performActionForItem(at: index) }
                                action?()
                                return
                            }
                            // Keep the original selector, target and sender. Looking
                            // up a later item by index can silently test a different
                            // action, or skip delivery altogether.
                            let item = menu.items[index], owner = model.fileMenuIdentity
                            guard let selector = item.action, let target = item.target else { fatalError("No action for \(id)") }
                            action = {
                                let current = model.fileMenuIdentity
                                let source = model.selectedSourceID, destination = model.selectedTargetID
                                let details = "\(title) \(id), menu \(ObjectIdentifier(menu)), item \(ObjectIdentifier(item)), " +
                                    "held \(owner), current \(current)"
                                precondition(item.title.utf8.elementsEqual(id.utf8), "Reused menu item: \(details)")
                                precondition(NSApp.sendAction(selector, to: target, from: item), "Undelivered action: \(details)")
                                if owner != current {
                                    precondition(model.selectedSourceID.utf8.elementsEqual(source.utf8) &&
                                        model.selectedTargetID.utf8.elementsEqual(destination.utf8) && !model.busy,
                                        "Retired menu changed the document: \(details), " +
                                        "source \(Array(source.utf8)) → \(Array(model.selectedSourceID.utf8)), " +
                                        "loaded \(Array((model.source?.id ?? "").utf8)), target \(destination) → \(model.selectedTargetID), " +
                                        "busy \(model.busy), query \(model.queryLoading), operation \(session.currentStatus.operation.key)")
                                }
                            }
                        }
                    }
                }
            }
            defer { NotificationCenter.default.removeObserver(observer) }
            // SwiftUI's popup node can decline accessibility activation.
            // Click only in this fixture's window or its own sheet.
            guard let question = view.window, question === window || question === window.attachedSheet else {
                fatalError("missing picker window for \(title)")
            }
            var center = NSPoint.zero
            wait("visible enabled native \(title) picker") {
                guard question.isVisible, let picker = namedNativeControl(view, role: "AXPopUpButton", name: title),
                      picker.enabled, !picker.frame.isEmpty else { return false }
                let rect = question.convertFromScreen(picker.frame)
                center = NSPoint(x: rect.midX, y: rect.midY)
                return view.bounds.contains(view.convert(rect, from: nil))
            }
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                guard let event = NSEvent.mouseEvent(
                    with: type, location: center, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: question.windowNumber, context: nil, eventNumber: 0,
                    clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0
                ) else { fatalError("could not create native \(title) picker event") }
                question.sendEvent(event)
            }
            wait("native menu item \(id)") { action != nil }
            return action!
        }
        let readSource = localization.localized("host.saveEditor.readSourcePicker")
        let writeTarget = localization.localized("host.saveEditor.target")
        func retarget(_ id: String) {
            // Refusal and recovery banners must leave both ends of the
            // editor reachable in the default window.
            wait("A warning moved the source or review outside the editor") {
                guard let source = namedNativeControl(root, role: "AXPopUpButton", name: readSource),
                      let apply = button() else { return false }
                return [source, apply].allSatisfy {
                    !$0.frame.isEmpty && root.bounds.contains(root.convert(window.convertFromScreen($0.frame), from: nil))
                }
            }
            fileMenu(root, writeTarget, id)
            wait("Target \(id) did not release Apply") {
                model.selectedTargetID == id && !model.recoveryUnresolved && model.recoveryPath == nil
                    && model.failures["apply"] == nil && model.canApply && button()?.enabled == true
            }
        }

        let recoveryTitle = localization.localized("host.saveEditor.recovery.title")
        func openRecovery() -> NSView {
            precondition(namedNativeControl(root, role: "AXButton", name: recoveryTitle)?.press() == true)
            wait("Recovery sheet missing") { window.attachedSheet?.contentView != nil }
            guard let sheet = window.attachedSheet?.contentView else { fatalError("Recovery sheet missing") }
            return sheet
        }

        wait("Initial amount missing") { field(root)?.stringValue == "12" }
        // The peer reuses workspace and baseline IDs across this round trip.
        // An old menu must not read another file or redirect a later edit.
        let slot1 = "main/Slot1.json", slot2 = "main/Slot2.json"
        let retiredRead = fileMenu(root, readSource, slot2, choose: false)
        let retiredTarget = fileMenu(root, writeTarget, slot2, choose: false)
        let heldRead = fileMenu(root, readSource, slot2, choose: false)
        let initial = model.fileMenuIdentity
        model.query()
        wait("Refresh changed the file menus") { model.canBrowse && !model.queryLoading }
        precondition(initial == model.fileMenuIdentity)
        func opened(_ slot: String) {
            wait("Open \(slot)") {
                !model.busy && !model.queryLoading && model.source?.id == slot &&
                    model.selectedSourceID == slot && field(root)?.stringValue == "12"
            }
        }
        heldRead()
        opened(slot2)
        fileMenu(root, readSource, slot1)
        opened(slot1)
        precondition(initial != model.fileMenuIdentity)
        retiredRead()
        precondition(model.selectedSourceID == slot1 && !model.busy)
        let beforeReopen = fileMenu(root, readSource, slot2, choose: false)
        let previous = model.fileMenuIdentity
        model.requestRead()
        opened(slot1)
        precondition(previous.document != model.fileMenuIdentity.document)
        beforeReopen()
        precondition(model.selectedSourceID == slot1 && !model.busy)
        fileMenu(root, readSource, localization.localized("host.saveEditor.chooseSource"))
        precondition(model.selectedSourceID == slot1 && model.source?.id == slot1)
        let priorListing = fileMenu(root, writeTarget, slot2, choose: false)
        model.refreshInventory()
        wait("Replacement file listing") { !model.busy }
        priorListing()
        precondition(!model.busy && model.selectedTargetID == slot1)

        // One path is replaced by a canonically equivalent spelling. The
        // native selection must distinguish their wire IDs, even on one menu.
        let replacement = URL(fileURLWithPath: args[2]).deletingLastPathComponent().appendingPathComponent("file-spelling")
        let originalID = "main/caf\u{e9}.json", replacementID = "main/cafe\u{301}.json"
        func listFile(_ name: String) throws {
            try Data(name.utf8).write(to: replacement)
            model.refreshInventory()
            wait("File listing \(name)") { !model.busy && model.targets.last?.label == name }
        }
        func pickerLabel(_ role: String) -> String? {
            namedNativeControl(root, role: "AXPopUpButton", name: role)?.valueText
        }
        try listFile("Original")
        fileMenu(root, readSource, "Original")
        wait("Open original spelling") {
            !model.busy && !model.queryLoading && model.source?.id.utf8.elementsEqual(originalID.utf8) == true
        }
        try listFile("Replacement")
        precondition(model.selectedTargetID.isEmpty && pickerLabel(readSource) == localization.localized("host.saveEditor.chooseSource"),
                     "The picker showed a different file as the loaded source")
        fileMenu(root, readSource, "Replacement")
        wait("Open replacement spelling") {
            !model.busy && !model.queryLoading && model.source?.id.utf8.elementsEqual(replacementID.utf8) == true
        }
        fileMenu(root, readSource, slot1)
        wait("Return to first slot") { !model.busy && !model.queryLoading && model.source?.id == slot1 }
        precondition(model.selectedTargetID.utf8.elementsEqual(replacementID.utf8))

        func editorControl(_ view: NSView, _ key: String) -> NativeAccessibilityControl? {
            namedNativeControl(view, role: "AXButton", name: localization.localized(key))
        }
        // A keystroke is its own row's. It leaves the other rows, the file
        // menus, the review and the place of everything alone.
        do {
            func menus(_ view: NSView) -> [NSPopUpButton] {
                ((view as? NSPopUpButton).map { [$0] } ?? []) + view.subviews.flatMap(menus)
            }
            func track(_ read: () -> Void) -> () -> Bool {
                let told = Mutex(false)
                withObservationTracking(read) { told.withLock { $0 = true } }
                return { told.withLock { $0 } }
            }
            guard let amount = field(root), window.makeFirstResponder(amount), let typing = amount.currentEditor() as? NSTextView,
                  let edited = model.rows.first(where: { $0.id == "amount" }),
                  let neighbour = model.rows.first(where: { $0.id == "payload" }) else { fatalError("missing rows") }
            typing.setSelectedRange(NSRange(location: 1, length: 0))
            RunLoop.current.run(until: Date().addingTimeInterval(0.08))
            let popups = menus(root), frames = popups.map { $0.convert($0.bounds, to: nil) } + [amount.convert(amount.bounds, to: nil)]
            let others = track {
                _ = (model.documentID, model.canEdit(neighbour), model.textDraft(neighbour), model.stagedEdit(neighbour), model.rows)
                _ = (model.fileMenuIdentity, model.selectedSourceID, model.selectedTargetID, model.review, model.reviewIdentity)
            }
            let own = track { _ = model.textDraft(edited) }
            typing.insertText("5", replacementRange: typing.selectedRange())
            wait("The keystroke is not a draft") { model.textDraft(edited) == "152" && model.hasUnsavedDrafts }
            RunLoop.current.run(until: Date().addingTimeInterval(0.08))
            precondition(own() && !others(), "A keystroke reached another row, a file menu or the review")
            precondition(amount.currentEditor() === typing && typing.string == "152" && typing.selectedRange().location == 2
                         && zip(menus(root), popups).allSatisfy { $0 === $1 } && menus(root).count == popups.count
                         && frames == popups.map { $0.convert($0.bounds, to: nil) } + [amount.convert(amount.bounds, to: nil)],
                         "A keystroke replaced or moved a native control")
            typing.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
            wait("Escape kept the draft") { !model.hasUnsavedDrafts && amount.stringValue == "12" }
        }
        // Change only opaque grouping bytes; labels and entry values are identical.
        let rowSpelling = URL(fileURLWithPath: args[2]).deletingLastPathComponent().appendingPathComponent("row-spelling")
        let composedID = "caf\u{e9}", decomposedID = "cafe\u{301}"
        func headingCount(_ label: String) -> Int {
            nativeAccessibilityControls(root).filter { $0.role == "AXStaticText" && $0.text == label }.count
        }
        for spelling in ["original", "owner", "group", "original"] {
            try Data(spelling.utf8).write(to: rowSpelling)
            model.query()
            wait("Exact owner/group spelling was suppressed: \(spelling)") {
                guard !model.queryLoading, let last = model.rows.last else { return false }
                return last.ownerId.utf8.elementsEqual((spelling == "owner" ? decomposedID : composedID).utf8)
                    && last.groupId.utf8.elementsEqual((spelling == "group" ? decomposedID : composedID).utf8)
                    && headingCount("Owner") == (spelling == "owner" ? 2 : 1)
                    && headingCount("Group") == (spelling == "original" ? 1 : 2)
            }
        }
        try FileManager.default.removeItem(at: rowSpelling)
        model.query()
        wait("Restore original groups") { !model.queryLoading && model.rows.last?.ownerId == "owner" }

        let note = editorControl(root, "host.saveEditor.detail")!
        let editPayload = editorControl(root, "host.saveEditor.editJson")!
        precondition(note.press())
        func detailControl(_ key: String) -> NativeAccessibilityControl? {
            window.attachedSheet?.contentView.flatMap { editorControl($0, key) }
        }
        wait("Evidence did not open") { model.editingRow?.id == "evidence" && detailControl("host.done")?.enabled == true }
        let retiredDone = detailControl("host.done")!
        precondition(retiredDone.press())
        wait("Evidence did not close") { model.editingRow == nil && window.attachedSheet == nil }
        precondition(editPayload.press())
        wait("Payload did not open") { model.editingRow?.id == "payload" && detailControl("host.cancel")?.enabled == true }
        func payloadField(_ view: NSView) -> NSTextView? {
            if let text = view as? NSTextView, text.identifier?.rawValue == "Payload" { return text }
            return view.subviews.lazy.compactMap(payloadField).first
        }
        let opened = model.detailID
        let textView = payloadField(window.attachedSheet!.contentView!)!
        precondition(textView.window!.makeFirstResponder(textView))
        textView.selectAll(nil)
        textView.insertText("unfinished", replacementRange: textView.selectedRange())
        wait("Payload has no draft") { model.hasUnsavedDrafts }
        _ = retiredDone.press()
        precondition(model.detailID == opened && model.editingRow?.id == "payload",
                     "Retired Evidence Done closed the new editor")
        _ = note.press()
        wait("Evidence request pending") { !model.busy }
        precondition(model.detailID == opened && model.editingRow?.id == "payload"
                     && textView.string == "unfinished" && model.hasUnsavedDrafts,
                     "A covered detail button replaced the new editor")
        precondition(detailControl("host.cancel")?.press() == true)
        wait("Payload did not close") { model.editingRow == nil && window.attachedSheet == nil }

        // Repeat with valid JSON: Return is a native newline, not an implicit
        // stage, an outside click keeps the draft, and Escape cancels it.
        let reviewBeforeCancel = model.review
        precondition(editPayload.press())
        wait("Payload did not reopen") { model.editingRow?.id == "payload" && detailControl("host.cancel")?.enabled == true }
        let editableSheet = window.attachedSheet!
        precondition(editableSheet.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua)
        let validDraft = payloadField(editableSheet.contentView!)!
        precondition(editableSheet.makeFirstResponder(validDraft))
        let json = #"{"cancelled":41}"#
        func enterDraft(_ editor: NSTextView) {
            editor.selectAll(nil)
            editor.insertText(json, replacementRange: editor.selectedRange())
        }
        enterDraft(validDraft)
        wait("valid JSON draft was not retained") { model.hasUnsavedDrafts && validDraft.string == json }
        // Both actual key events belong to the active native IME composition.
        // The native editor may commit or cancel its marked text, but neither
        // event can stage or dismiss the sheet.
        for gesture in [FixtureSheetGesture.returnKey, .escape] {
            precondition(editableSheet.makeFirstResponder(validDraft))
            enterDraft(validDraft)
            validDraft.setMarkedText("输入", selectedRange: NSRange(location: 1, length: 0),
                                     replacementRange: validDraft.selectedRange())
            precondition(validDraft.hasMarkedText(), "missing native Advanced marked text")
            if gesture == .escape {
                // A Cancel command can also arrive directly via AppKit's
                // responder chain after the input context declines the key.
                let marked = validDraft.markedRange(), selection = validDraft.selectedRange()
                let draft = validDraft.string
                validDraft.cancelOperation(nil)
                precondition(validDraft.hasMarkedText() && validDraft.markedRange() == marked
                    && validDraft.selectedRange() == selection && validDraft.string == draft
                    && window.attachedSheet === editableSheet && model.review == reviewBeforeCancel
                    && model.hasUnsavedDrafts && !model.busy,
                    "Native cancel command changed an Advanced composition")
            }
            gesture.send(toSheetOf: window)
            RunLoop.current.run(until: Date().addingTimeInterval(0.08))
            precondition(window.attachedSheet === editableSheet && model.editingRow?.id == "payload"
                         && model.review == reviewBeforeCancel && model.hasUnsavedDrafts && !model.busy,
                         "IME \(gesture) staged or discarded an Advanced draft")
            if validDraft.hasMarkedText() { validDraft.unmarkText() }
        }
        precondition(editableSheet.makeFirstResponder(validDraft))
        enterDraft(validDraft)
        FixtureSheetGesture.returnKey.send(toSheetOf: window)
        wait("Return did not insert a multiline newline") {
            window.attachedSheet === editableSheet && validDraft.string == json + "\n"
        }
        FixtureSheetGesture.parentClick.send(toSheetOf: window)
        RunLoop.current.run(until: Date().addingTimeInterval(0.08))
        precondition(window.attachedSheet === editableSheet && validDraft.string == json + "\n"
                     && model.review == reviewBeforeCancel && !model.busy)
        precondition(editableSheet.makeFirstResponder(nil))
        RunLoop.current.run(until: Date().addingTimeInterval(0.08))
        precondition(model.review == reviewBeforeCancel && !model.busy
                     && validDraft.string == json + "\n" && window.attachedSheet === editableSheet,
                     "native Advanced editor blur staged an unsubmitted draft")
        precondition(editableSheet.makeFirstResponder(validDraft))
        FixtureSheetGesture.escape.send(toSheetOf: window)
        wait("Escape did not cancel the valid JSON draft") { window.attachedSheet == nil && model.editingRow == nil && !model.busy }
        precondition(model.review == reviewBeforeCancel && !model.hasUnsavedDrafts, "Escape staged a valid local JSON draft")

        // Exercise the editor's native cancellation command independently
        // from the key monitor, and Escape when no editor owns the key.
        for nativeCommand in [true, false] {
            precondition(editPayload.press())
            wait("Advanced cancellation witness did not reopen") {
                model.editingRow?.id == "payload" && detailControl("host.cancel")?.enabled == true
            }
            let sheet = window.attachedSheet!
            let draft = payloadField(sheet.contentView!)!
            precondition(sheet.makeFirstResponder(draft))
            enterDraft(draft)
            wait("Advanced cancellation draft missing") { model.hasUnsavedDrafts && draft.string == json }
            if nativeCommand {
                draft.cancelOperation(nil)
            } else {
                precondition(sheet.makeFirstResponder(nil))
                FixtureSheetGesture.escape.send(toSheetOf: window)
            }
            wait("Advanced native cancellation did not close") {
                window.attachedSheet == nil && model.editingRow == nil && !model.busy
            }
            precondition(model.review == reviewBeforeCancel && !model.hasUnsavedDrafts,
                         "Native cancellation changed staged JSON")
        }

        edit(41)
        wait("First draft unavailable") { button()?.enabled == true }

        // A changed Effect ID must reach both the full review and the entry's
        // scoped staged value, even with identical displayed text.
        let effectSpelling = URL(fileURLWithPath: args[2]).deletingLastPathComponent().appendingPathComponent("effect-spelling")
        for (spelling, identity) in [("original", composedID), ("replacement", decomposedID)] {
            try Data(spelling.utf8).write(to: effectSpelling)
            model.refreshReview()
            wait("Exact review Effect spelling was suppressed: \(spelling)") {
                guard model.hasCurrentReview, let row = model.rows.first,
                      let effect = model.review.actions.first?.effects.first,
                      let stagedEffect = model.stagedEdit(row)?.effects.first else { return false }
                return effect.byteID == Data(identity.utf8) && stagedEffect.byteID == effect.byteID
            }
        }
        try FileManager.default.removeItem(at: effectSpelling)

        // Reuse the actual native review actions while a newer local draft
        // arrives. Both controls may remove the staged edit, but neither owns
        // the replacement local text. A keystroke does not retire the review.
        for identifier in [localization.localized("host.saveEditor.discardPrompt.discard"), "saveEditor.remove.amount"] {
            let row = model.rows.first!
            model.updateTextDraft("47", row: row, workspace: model.workspaceID)
            wait("First local draft") { model.textDraft(row) == "47" && !model.canApply }
            let owner = model.reviewIdentity
            guard let retained = namedNativeControl(root, role: "AXButton", name: identifier), retained.enabled else {
                fatalError("Missing disposal control: \(identifier)")
            }
            model.updateTextDraft("48", row: row, workspace: model.workspaceID)
            RunLoop.current.run(until: Date().addingTimeInterval(0.08))
            precondition(owner == model.reviewIdentity && model.textDraft(row) == "48")
            precondition(retained.press())
            wait("Review disposal erased a later local draft: \(identifier)") {
                !model.busy && !model.queryLoading && model.review.count == 0 && model.textDraft(row) == "48"
            }
            model.updateTextDraft(nil, row: row, workspace: model.workspaceID)
            wait("Clean after explicit draft discard") { !model.hasUnsavedDrafts && field(root)?.stringValue == "12" }
            edit(41)
            wait("Restaged edit unavailable") { button()?.enabled == true }
        }
        retiredTarget()
        precondition(!model.busy && model.selectedTargetID.utf8.elementsEqual(replacementID.utf8) && model.canApply)
        let staged = model.review
        try listFile("Relabeled")
        precondition(model.canApply && model.review == staged && pickerLabel(writeTarget) == "Relabeled")
        let staleApply = button()!
        for label in ["Original", "Replacement"] {
            try listFile(label)
            _ = staleApply.press()
            precondition(!model.busy && model.selectedTargetID.isEmpty && !model.canApply && model.review == staged
                         && pickerLabel(writeTarget) == localization.localized("host.saveEditor.chooseTarget"),
                         "The previous destination was silently reselected")
        }
        fileMenu(root, writeTarget, "Replacement")
        wait("Confirm replacement target") {
            !model.busy && model.selectedTargetID.utf8.elementsEqual(replacementID.utf8) && model.canApply
        }
        precondition(model.review == staged)
        fileMenu(root, writeTarget, slot1)
        wait("Return destination to first slot") { !model.busy && model.selectedTargetID == slot1 && model.canApply }
        try FileManager.default.removeItem(at: replacement)
        let priorApply = button()!
        let priorDiscard = editorControl(root, "host.saveEditor.discardPrompt.discard")!
        let priorRemove = namedNativeControl(root, role: "AXButton", name: "saveEditor.remove.amount")!
        edit(46)
        wait("Apply unavailable") { button()?.enabled == true }
        _ = priorApply.press()
        _ = priorDiscard.press()
        _ = priorRemove.press()
        precondition(!model.busy && model.canApply && model.review.actions.first?.value == .int(46))
        let draft = model.review
        precondition(!model.canChooseRepair)
        let readLabel = localization.localized("host.saveEditor.read")
        func readChoice(_ name: String) -> NSButton? {
            func find(_ view: NSView) -> NSButton? {
                if let button = view as? NSButton, button.title == name { return button }
                return view.subviews.lazy.compactMap(find).first
            }
            return window.attachedSheet?.contentView.flatMap(find)
        }
        func askToRead() -> NSButton {
            precondition(namedNativeControl(root, role: "AXButton", name: readLabel)?.press() == true)
            wait("Missing draft-discard question") { model.confirmingRead && readChoice(readLabel)?.isEnabled == true }
            return readChoice(readLabel)!
        }
        func finishRead(_ answer: NSButton) {
            precondition(answer.isEnabled)
            answer.performClick(nil)
            wait("Read decision did not retire") {
                !model.busy && !model.queryLoading && !model.confirmingRead && window.attachedSheet == nil
            }
            precondition(model.source?.id == "main/Slot1.json" && model.selectedSourceID == "main/Slot1.json"
                         && model.review == draft, "Read Source lost the reviewed file or draft")
        }
        func retainedReview() -> () -> Void {
            let apply = button()!
            let discard = editorControl(root, "host.saveEditor.discardPrompt.discard")!
            let remove = namedNativeControl(root, role: "AXButton", name: "saveEditor.remove.amount")!
            return {
                _ = apply.press()
                _ = discard.press()
                _ = remove.press()
                precondition(!model.busy && model.review == draft, "An action behind the sheet changed the document")
            }
        }
        let behindRead = retainedReview()
        fileMenu(root, readSource, slot2)
        wait("Missing question for changed source") { model.confirmingRead && readChoice(readLabel) != nil }
        behindRead()
        precondition(!model.canApply && model.selectedSourceID == slot2 && model.source?.id == slot1)
        var removed: Bool?
        model.unstage("amount", baseline: "original") { removed = $0 }
        precondition(removed == false && !model.busy)
        finishRead(readChoice(localization.localized("host.cancel"))!)
        precondition(model.canApply)

        // Drive the same binding as the native file picker while AppKit
        // still holds a question about the first file.
        let originalRead = askToRead()
        model.selectedSourceID = "main/Slot2.json"
        finishRead(originalRead)
        precondition(model.canApply)

        // The file alone is insufficient if a newer draft arrived.
        let changedDraft = askToRead()
        let row = model.rows.first!
        model.updateTextDraft("47", row: row, workspace: model.workspaceID)
        finishRead(changedDraft)
        precondition(model.textDraft(row) == "47")
        model.updateTextDraft(nil, row: row, workspace: model.workspaceID)

        _ = askToRead()
        finishRead(readChoice(localization.localized("host.cancel"))!)
        precondition(model.canApply)
        // Presenting and retiring the recovery sheet must leave the editor
        // and its pending changes mounted, even when recovery is unavailable.
        let draftField = field(root)!
        let behindRecovery = retainedReview()
        let blocked = openRecovery()
        behindRecovery()
        wait("pending edits did not disable recovery") {
            namedNativeControl(blocked, role: "AXButton",
                               name: localization.localized("host.saveEditor.recovery.preview"))?.enabled == false
        }
        FixtureSheetGesture.escape.send(toSheetOf: window)
        wait("pending draft review dismissed") { window.attachedSheet == nil }
        precondition(field(root) === draftField && draftField.stringValue == "46" && model.review == draft)
        precondition(model.baselineGeneration == "original" && model.canApply && button()?.enabled == true)
        model.beginRepair()
        model.selectRepairSource("main/Slot1.json")
        model.selectRepairTarget("main/Damaged.json")
        model.previewRepair(); model.confirmRepair()
        precondition(model.repairSourceID.isEmpty && model.repairTargetID.isEmpty && !model.canPreviewRepair)

        // An old review stays visible while it is translated. Neither a
        // stale reply nor an incomplete action list can authorize Apply.
        let englishApply = button()!
        let holdReview = URL(fileURLWithPath: args[2]).deletingLastPathComponent().appendingPathComponent("hold-review")
        try Data().write(to: holdReview)
        localization.language = .zhCN
        wait("English Apply stayed live during translation") {
            !model.canApply && button()?.enabled == false
        }
        _ = englishApply.press()
        model.apply(baseline: "original")
        try FileManager.default.removeItem(at: holdReview)
        for reason in ["wrong baseline", "missing edit", "duplicate edit", "missing effect"] {
            wait("Trusted a translated review with \(reason)") {
                !model.queryLoading && model.failures["review"]?.key == "host.saveEditor.invalidResponse"
            }
            precondition(!model.canApply && button()?.enabled == false && model.review == draft)
            precondition(editorControl(root, "host.saveEditor.refreshRows")?.press() == true)
        }
        wait("The complete translated review did not restore Apply") {
            !model.queryLoading && model.failures["review"] == nil && model.canApply && button()?.enabled == true
                && model.review.actions.first?.name == "数量"
                && namedNativeControl(root, role: "AXStaticText", name: "数量") != nil
                && namedNativeControl(managerWindow.contentView!, role: "AXButton", name: localization.localized("host.saveEditor.title")) != nil
        }
        _ = englishApply.press()
        precondition(!model.busy && model.canApply)
        // No actor yield: the reply can arrive only after Apply invalidates the query.
        model.search = "old"
        model.query()
        model.search = ""
        precondition(button()?.press() == true)
        wait("Target refusal not shown") {
            !model.busy && shows("host.saveEditor.targetChanged") && button()?.enabled == false
        }
        localization.language = .en
        wait("English review not restored") { !model.queryLoading && model.review == draft && button()?.enabled == false }
        precondition(model.selectedTargetID.isEmpty && model.source?.id == "main/Slot1.json")
        precondition(model.review == draft && model.receipt == nil && model.canSelectTarget)
        precondition(model.rows.first?.name == "Amount" && field(root)?.stringValue == "46")
        precondition(model.failures["query"] == nil && !model.queryLoading)

        retarget("main/Slot2.json")
        precondition(button()?.press() == true)
        let path = "/fixture/recovery/Slot2"
        wait("Recovery evidence missing") {
            !model.busy && shows("host.save.error.rollbackFailed", arguments: [path])
                && shows("host.saveEditor.recovery") && button()?.enabled == false
        }
        precondition(model.review == draft && model.recoveryPath == path && model.receipt == nil)
        precondition(model.recoveryUnresolved && !model.canApply && model.canSelectTarget)
        edit(58)
        precondition(model.recoveryUnresolved && !model.canApply)
        model.apply(baseline: "original")  // Must not dispatch even if called outside the button.
        retarget("main/Slot1.json")
        precondition(model.review.actions.first?.value == .int(58))
        // Leave a review open for the backup that retention will retire.
        precondition(editorControl(managerWindow.contentView!, "host.restore")?.press() == true)
        wait("Restore confirmation missing") { managerWindow.attachedSheet?.contentView != nil }
        let restoreSheet = managerWindow.attachedSheet!.contentView!
        let staleRestore = editorControl(restoreSheet, "host.restore")!
        precondition(staleRestore.enabled)
        let preApplyField = field(root)!
        precondition(button()?.press() == true)
        wait("Verified Apply did not reload the draft as the new baseline") {
            !model.busy && !model.queryLoading && model.receipt?.verified == true
                && model.baselineGeneration == "verified" && model.review.count == 0
                && model.rows.first?.value == .int(58) && field(root)?.stringValue == "58"
                && !model.canApply && button()?.enabled != true && shows("host.saveEditor.applied")
        }
        // The retired field already displayed the staged value. It must not
        // overlap the new baseline or be mistaken for its verified control.
        precondition(preApplyField.window == nil && field(root) !== preApplyField,
                     "Verified Apply kept the previous baseline mounted")
        precondition(model.receipt?.target.id == "main/Slot1.json" && model.failures.isEmpty)
        wait("Manager did not observe the checkpoint and automatic retention after Apply") {
            !manager.busy && managerWindow.isVisible && manager.snapshots.map(\.id) == ["auto-edit", "manual"]
        }
        precondition(!manager.canRestore(oldBackup) && !manager.canDelete(oldBackup.id) && manager.canDelete("manual"))
        _ = staleRestore.press()
        precondition(!manager.busy && managerWindow.attachedSheet != nil)
        precondition(editorControl(restoreSheet, "host.cancel")?.press() == true)
        wait("Restore confirmation did not close") { managerWindow.attachedSheet == nil }
        let installedBackup = model.receipt!.previousSnapshotId!
        let reveal = nativeAccessibilityControls(root).first {
            $0.identifier == "trainer.save.revealBackup" && $0.enabled
        }
        precondition(reveal?.press() == true)
        wait("verified editor receipt reveals its exact backup in the existing manager") {
            managementOpens == 2 && managerWindow.isVisible
                && manager.revealRequest?.byteID == Data(installedBackup.utf8)
        }
        precondition(model.baselineGeneration == "verified" && model.receipt?.verified == true
                     && managerWindow.attachedSheet == nil && manager.canDelete("manual"))
        managerWindow.performClose(nil)
        wait("Manager did not close") { !managerWindow.isVisible }
        manager.refreshAfterEditorWrite(lifecycle: session.lifecycleID)
        precondition(!manager.busy, "Closed Manager requested another inventory")
        let reopenedManager = windows.open(id: "manager", title: "Manager", localization: localization, theme: .standard) {
            manager.windowContent()
        }
        wait("Manager did not reopen") { !manager.busy && reopenedManager.isVisible }
        originalManager.onClose()
        manager.refreshAfterEditorWrite(lifecycle: UUID())
        precondition(!manager.busy && manager.canDelete("manual"), "Retired window or unrelated session affected Manager")
        precondition(model.recoveryTargets.map(\.id) == ["main/Damaged.json"] && model.canChooseRepair)
        // The actual Core sheet owns the workflow, including a verified receipt.
        let verifiedField = field(root)!
        var sheet = openRecovery()
        func recoveryControl(_ suffix: String, role: String = "AXButton") -> NativeAccessibilityControl? {
            sheet.layoutSubtreeIfNeeded()
            return namedNativeControl(sheet, role: role, name: localization.localized("host.saveEditor.recovery." + suffix))
        }
        func pick(_ role: String, _ id: String) {
            fileMenu(sheet, localization.localized("host.saveEditor.recovery." + role), id)
            wait("native recovery \(role) selection") {
                recoveryControl(role, role: "AXPopUpButton")?.valueText == id
            }
        }
        func selectFiles() {
            wait("recovery initially requires both choices") {
                recoveryControl("source", role: "AXPopUpButton")?.enabled == true &&
                recoveryControl("target", role: "AXPopUpButton")?.enabled == true &&
                recoveryControl("preview")?.enabled == false && recoveryControl("confirm") == nil
            }
            pick("source", "main/Slot1.json")
            precondition(model.repairSourceID == "main/Slot1.json" && !model.canPreviewRepair)
            precondition(recoveryControl("preview")?.enabled == false)
            pick("target", "main/Damaged.json")
            wait("preview enabled") { model.canPreviewRepair && recoveryControl("preview")?.enabled == true }
        }
        let sourceMenu = localization.localized("host.saveEditor.recovery.source")
        let targetMenu = localization.localized("host.saveEditor.recovery.target")
        let oldSource = fileMenu(sheet, sourceMenu, slot2, choose: false)
        let oldTarget = fileMenu(sheet, targetMenu, "main/Damaged.json", choose: false)
        model.refreshRecoveryInventory()
        wait("Replacement recovery listing") { !model.busy && model.canChooseRepair }
        oldSource()
        oldTarget()
        precondition(model.repairSourceID.isEmpty && model.repairTargetID.isEmpty && !model.canPreviewRepair,
                     "Old menus repopulated a new recovery listing")
        selectFiles()
        let beforePreview = fileMenu(sheet, sourceMenu, slot2, choose: false)
        model.confirmRepair() // No write without a preview receipt, even outside the buttons.
        precondition(model.canPreviewRepair)
        func preview() {
            precondition(recoveryControl("preview")?.press() == true)
            precondition(model.busy)
            FixtureSheetGesture.returnKey.send(toSheetOf: window)
            wait("only the reviewed selection can be confirmed") {
                !model.busy && model.repairPlan != nil && recoveryControl("confirm")?.enabled == true
                    && recoveryControl("changeSelection")?.enabled == true && recoveryControl("preview") == nil
            }
        }
        preview()
        let firstConfirm = recoveryControl("confirm")!
        let firstChange = recoveryControl("changeSelection")!
        precondition(firstChange.press())
        wait("changing the selection discards the previous confirmation") {
            model.repairPlan == nil && recoveryControl("confirm") == nil && recoveryControl("preview")?.enabled == true
                && recoveryControl("source", role: "AXPopUpButton")?.valueText == "main/Slot1.json"
                && recoveryControl("target", role: "AXPopUpButton")?.valueText == "main/Damaged.json"
        }
        beforePreview()
        precondition(model.repairSourceID == slot1 && model.canPreviewRepair, "Old menu changed the next recovery")
        preview()
        // The peer deliberately reuses the first opaque value. AppKit may
        // retain both old actions even though the visible preview is new.
        let revisedPreview = model.repairPlan!.confirmationID
        _ = firstConfirm.press()
        _ = firstChange.press()
        precondition(!model.busy && model.repairPlan?.confirmationID == revisedPreview)

        let cancelledConfirm = recoveryControl("confirm")!
        let cancel = namedNativeControl(sheet, role: "AXButton", name: localization.localized("host.cancel"))!
        // Neither keyboard Return nor a blocked parent click authorizes
        // or dismisses the destructive preview. Only Escape is Cancel.
        let proposedRepair = model.repairPlan
        let previewWindow = window.attachedSheet
        for gesture in [FixtureSheetGesture.returnKey, .parentClick] {
            gesture.send(toSheetOf: window)
            RunLoop.current.run(until: Date().addingTimeInterval(0.08))
            precondition(window.attachedSheet === previewWindow && !model.busy
                         && model.repairPlan?.reviewID == proposedRepair?.reviewID)
        }
        FixtureSheetGesture.escape.send(toSheetOf: window)
        _ = cancelledConfirm.press()
        wait("cancelled preview retired") { window.attachedSheet == nil && model.repairPlan == nil && !model.busy }
        sheet = openRecovery()
        selectFiles()
        preview()
        precondition(window.sheets.count == 1)
        let reopenedPreview = model.repairPlan!.confirmationID
        _ = cancel.press()
        _ = cancelledConfirm.press()
        precondition(!model.busy && model.repairPlan?.confirmationID == reopenedPreview)
        let sibling = TrainerSaveEditorModel(session: session, snapshotID: "source-backup", repairState: recoveryState)
        sibling.refreshInventory()
        wait("Backup sees the same damaged slot") { !sibling.busy && !sibling.recoveryTargets.isEmpty }
        sibling.selectRepairSource("main/Slot1.json")
        sibling.selectRepairTarget("main/Damaged.json")
        precondition(sibling.canPreviewRepair)
        let gate = URL(fileURLWithPath: args[2]).deletingLastPathComponent().appendingPathComponent("hold-manager-read")
        try Data().write(to: gate)
        precondition(recoveryControl("confirm")?.press() == true)
        wait("Verified recovery receipt") { !model.busy && model.repairReceipt?.previousSnapshotID == "pre-recovery" }
        precondition(model.repairReceipt?.plan.sourceSHA256 == String(repeating: "a", count: 64))
        // A newer failed read must not silently reinstall the older reply.
        wait("Recovery did not queue its inventory read") { manager.busy }
        manager.refresh(preservingFeedback: true)
        try FileManager.default.removeItem(at: gate)
        wait("Failed inventory did not surface separately from successful Recovery") {
            !manager.busy && manager.observationWarning == "host.save.warning.refreshFailed"
        }
        precondition(!manager.canDelete("manual") && manager.snapshots.map(\.id) == ["auto-edit", "manual"])
        precondition(model.repairReceipt?.previousSnapshotID == "pre-recovery" && manager.unconfirmedWrites.isEmpty)
        wait("Sibling retires the repaired slot while the receipt is visible") {
            !sibling.busy && sibling.recoveryInventoryFailure == nil && sibling.sourceIssues.isEmpty
                && sibling.recoveryTargets.isEmpty && sibling.repairTargetID.isEmpty
        }
        precondition(!sibling.canPreviewRepair && !sibling.recoverySources.isEmpty)
        sibling.close()
        // The next scenario starts with a new damaged slot at the same path.
        try FileManager.default.removeItem(at: gate.deletingLastPathComponent().appendingPathComponent("repaired"))
        manager.refresh()
        wait("Recovery Done control") {
            sheet.layoutSubtreeIfNeeded()
            return namedNativeControl(sheet, role: "AXButton", name: localization.localized("host.done"))?.enabled == true
        }
        precondition(namedNativeControl(sheet, role: "AXButton", name: localization.localized("host.done"))?.press() == true)
        wait("Receipt dismissed") { window.attachedSheet == nil && !model.busy }
        precondition(field(root) === verifiedField && verifiedField.stringValue == "58")
        precondition(model.baselineGeneration == "verified" && model.receipt?.verified == true)
        wait("Manager did not observe the backup created by Recovery") {
            !manager.busy && manager.snapshots.map(\.id) == ["pre-recovery", "auto-edit", "manual"]
        }
        precondition(manager.observationWarning.isEmpty && manager.canDelete("manual"))
        reopenedManager.performClose(nil)
        wait("Reopened Manager did not close") { !reopenedManager.isVisible }
        model.beginRepair()
        model.selectRepairSource("main/Slot1.json"); model.selectRepairTarget("main/Damaged.json")
        model.previewRepair()
        wait("Fresh recovery preview") { !model.busy && model.repairPlan != nil }
        model.confirmRepair()
        wait("Malformed receipt blocks replays") { !model.busy && model.repairUnconfirmed }
        model.confirmRepair(); model.previewRepair()
        precondition(model.repairReceipt == nil && !model.canPreviewRepair && !model.canApply)
        window.performClose(nil)
        wait("Workspace not released") { model.workspaceID == nil && !session.currentStatus.busy && !window.isVisible }

        // A lost/malformed install receipt belongs to the live save set,
        // not the window which issued the one-use confirmation.
        let omittedDefault = URL(fileURLWithPath: args[2]).deletingLastPathComponent().appendingPathComponent("omit-default")
        try Data().write(to: omittedDefault)
        let reopened = TrainerSaveEditorModel(session: session, repairState: recoveryState)
        let other = windows.open(id: "offline-recovery-reopened", title: "Editor", localization: localization, theme: .standard) {
            reopened.windowContent()
        }
        let otherRoot = other.contentView!
        wait("Reopened recovery review") {
            otherRoot.layoutSubtreeIfNeeded()
            return reopened.workspaceID == "editor" && reopened.selectedSourceID == "main/Slot1.json"
                && !reopened.busy && !reopened.queryLoading && reopened.repairUnconfirmed && !reopened.canPreviewRepair && !reopened.canApply
                && namedNativeControl(otherRoot, role: "AXButton", name: recoveryTitle)?.enabled == true
        }
        let acknowledge = localization.localized("host.saveEditor.recovery.acknowledgeReview")
        func openAcknowledgement() {
            precondition(namedNativeControl(otherRoot, role: "AXButton", name: recoveryTitle)?.press() == true)
            wait("Reopened explicit recovery acknowledgement") {
                guard let sheet = other.attachedSheet?.contentView else { return false }
                sheet.layoutSubtreeIfNeeded()
                return namedNativeControl(sheet, role: "AXButton", name: acknowledge)?.enabled == true
            }
        }
        openAcknowledgement()
        let acknowledgementSheet = other.attachedSheet
        FixtureSheetGesture.parentClick.send(toSheetOf: other)
        RunLoop.current.run(until: Date().addingTimeInterval(0.08))
        precondition(other.attachedSheet === acknowledgementSheet && reopened.repairUnconfirmed && !reopened.canApply)
        FixtureSheetGesture.escape.send(toSheetOf: other)
        wait("Dismissal must not acknowledge an unconfirmed write") {
            other.attachedSheet == nil && reopened.repairUnconfirmed && !reopened.canApply
        }
        openAcknowledgement()
        let review = other.attachedSheet!.contentView!
        let refused = omittedDefault.deletingLastPathComponent().appendingPathComponent("bad-inventory")
        try Data("refused".utf8).write(to: refused)
        precondition(namedNativeControl(review, role: "AXButton", name: acknowledge)?.press() == true)
        wait("Recovery acknowledged") { !reopened.busy && !reopened.repairUnconfirmed }
        precondition(reopened.repairSourceID.isEmpty && reopened.repairTargetID.isEmpty)
        let refresh = localization.localized("host.saveEditor.refreshFiles")
        let busyMessage = localization.localized("host.save.error.busy")
        wait("Recovery offers a retry after rejected inventory") {
            review.layoutSubtreeIfNeeded()
            return reopened.recoveryInventoryFailure?.key == "host.save.error.busy"
                && namedNativeControl(review, role: "AXStaticText", name: busyMessage) != nil
                && namedNativeControl(review, role: "AXButton", name: refresh)?.enabled == true
        }
        reopened.selectRepairSource("main/Slot1.json")
        reopened.selectRepairTarget("main/Damaged.json")
        reopened.previewRepair()
        precondition(!reopened.busy && !reopened.canChooseRepair && !reopened.canPreviewRepair)
        precondition(reopened.recoverySources.isEmpty && reopened.recoveryTargets.isEmpty)
        let retry = namedNativeControl(review, role: "AXButton", name: refresh)!
        try FileManager.default.removeItem(at: refused)
        precondition(retry.press())
        wait("Recovery inventory retry") { !reopened.busy && reopened.canChooseRepair && !reopened.recoveryTargets.isEmpty }
        _ = retry.press()
        precondition(!reopened.busy && reopened.repairSourceID.isEmpty && reopened.repairTargetID.isEmpty)
        wait("Review cancel control") {
            review.layoutSubtreeIfNeeded()
            return namedNativeControl(review, role: "AXButton", name: localization.localized("host.cancel"))?.enabled == true
        }
        precondition(namedNativeControl(review, role: "AXButton", name: localization.localized("host.cancel"))?.press() == true)
        wait("Review sheet closes") { other.attachedSheet == nil }
        // A numeric one on the wire must not turn an unknown outcome into success.
        reopened.beginRepair()
        reopened.selectRepairSource("main/Slot1.json")
        reopened.selectRepairTarget("main/Damaged.json")
        reopened.previewRepair()
        wait("Preview after explicit acknowledgement") { !reopened.busy && reopened.repairPlan != nil }
        reopened.confirmRepair()
        wait("Numeric success flag must block replay") { !reopened.busy && reopened.repairUnconfirmed }
        reopened.confirmRepair()
        reopened.previewRepair()
        precondition(reopened.repairReceipt == nil && !reopened.canPreviewRepair && !reopened.canApply)

        // Clear Status in Manager acknowledges the same review as the
        // Recovery sheet. Both open Editors must refresh their own lists.
        openAcknowledgement()
        let pending = other.attachedSheet!.contentView!
        let backup = TrainerSaveEditorModel(session: session, snapshotID: "source-backup", repairState: recoveryState)
        backup.refreshInventory()
        wait("Second Editor still held for review") { !backup.busy && !backup.recoveryTargets.isEmpty && backup.repairUnconfirmed }
        let status = windows.open(id: "manager-review", title: "Manager", localization: localization, theme: .standard) {
            manager.windowContent()
        }
        let statusRoot = status.contentView!
        let clear = localization.localized("host.clearStatus")
        wait("Manager can acknowledge the shared review") {
            statusRoot.layoutSubtreeIfNeeded()
            return !manager.busy && manager.unconfirmedWrites.count == 1
                && namedNativeControl(statusRoot, role: "AXButton", name: clear)?.enabled == true
        }
        try Data("refused".utf8).write(to: refused)
        precondition(namedNativeControl(statusRoot, role: "AXButton", name: clear)?.press() == true)
        wait("Manager acknowledgment invalidates both inventories") {
            pending.layoutSubtreeIfNeeded()
            return manager.unconfirmedWrites.isEmpty && !reopened.repairUnconfirmed
                && backup.recoveryInventoryFailure?.key == "host.save.error.busy"
                && reopened.recoveryInventoryFailure?.key == "host.save.error.busy"
                && namedNativeControl(pending, role: "AXButton", name: refresh)?.enabled == true
        }
        precondition(!reopened.canChooseRepair && !backup.canChooseRepair)
        backup.close()
        status.performClose(nil)
        FixtureSheetGesture.parentClick.send(toSheetOf: other)
        RunLoop.current.run(until: Date().addingTimeInterval(0.08))
        precondition(other.attachedSheet?.contentView === pending)
        FixtureSheetGesture.escape.send(toSheetOf: other)
        wait("Review dismissed") { other.attachedSheet == nil }
        other.performClose(nil)
        wait("Reopened workspace released") { reopened.workspaceID == nil && !session.currentStatus.busy }

        // With no default source, Recovery is available before a document
        // opens. The mounted controls must still follow the Worker lifetime.
        try FileManager.default.removeItem(at: refused)
        let picker = windows.open(id: "backup", title: "Editor", localization: localization, theme: .standard) {
            backup.windowContent()
        }
        let backupRoot = picker.contentView!
        wait("Recovery without an open document") {
            backupRoot.layoutSubtreeIfNeeded()
            return backup.workspaceID == nil && !backup.busy && !backup.recoveryTargets.isEmpty
                && namedNativeControl(backupRoot, role: "AXButton", name: recoveryTitle)?.enabled == true
        }
        precondition(namedNativeControl(backupRoot, role: "AXButton", name: recoveryTitle)?.press() == true)
        wait("Backup recovery sheet") { picker.attachedSheet?.contentView != nil }
        let selection = picker.attachedSheet!.contentView!
        let previewName = localization.localized("host.saveEditor.recovery.preview")
        backup.selectRepairSource("main/Slot1.json")
        backup.selectRepairTarget("main/Damaged.json")
        wait("Backup Preview enabled") {
            selection.layoutSubtreeIfNeeded()
            return namedNativeControl(selection, role: "AXButton", name: previewName)?.enabled == true
        }
        let oldPreview = namedNativeControl(selection, role: "AXButton", name: previewName)!
        session.stop()
        wait("Worker exit withdraws Preview without a document") {
            selection.layoutSubtreeIfNeeded()
            return !backup.canPreviewRepair && backup.recoveryInventoryFailure?.key == "host.save.error.backendUnavailable"
                && namedNativeControl(selection, role: "AXButton", name: previewName)?.enabled != true
                && namedNativeControl(selection, role: "AXButton", name: refresh)?.enabled == true
        }
        _ = oldPreview.press()
        precondition(!backup.busy && backup.repairPlan == nil)
        FixtureSheetGesture.parentClick.send(toSheetOf: picker)
        RunLoop.current.run(until: Date().addingTimeInterval(0.08))
        precondition(picker.attachedSheet?.contentView === selection && backup.repairPlan == nil)
        FixtureSheetGesture.escape.send(toSheetOf: picker)
        wait("Close backup sheet") { picker.attachedSheet == nil }
        picker.performClose(nil)
    }
}
