import AppKit
import Foundation
import SwiftUI

private func require(_ condition: @autoclosure () -> Bool, _ message: String) {
    if !condition() { fatalError(message) }
}
private func pump(_ seconds: TimeInterval = 0.08) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }
private func until(_ message: String, _ condition: () -> Bool) {
    let deadline = Date().addingTimeInterval(5)
    while !condition() && Date() < deadline { pump(0.02) }
    require(condition(), message)
}
private func fields(_ view: NSView) -> [NSTextField] {
    (view as? NSTextField).map { [$0] } ?? view.subviews.flatMap(fields)
}

enum SaveAdvancedPlayerJourney {
    @MainActor static func run() throws {
        let base = URL(fileURLWithPath: ProcessInfo.processInfo.environment["MGT_SAVE_JOURNEY_FIXTURE"]!)
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited); app.finishLaunching(); enableNativeAccessibility()
        let defaults = InMemoryDefaults()
        defaults.set(TrainerPresentationLanguage.en.rawValue, forKey: TrainerLocalizationStore.userDefaultsKey)
        let localization = TrainerLocalizationStore(defaults: defaults)
        localization.registerModulePresentation(prefix: Hades2GameModule.presentationKeyPrefix) {
            Hades2GameModule.presentationText(key: $0, arguments: $1, language: $2)
        }
        func text(_ key: String) -> String { localization.string(key) }
        let session = TrainerBackendSession(client: BackendClient(process: BackendProcess(
            executableURL: URL(fileURLWithPath: CommandLine.arguments[1]), argumentsPrefix: [])))
        try session.start(descriptor: Hades2GameModule.descriptor,
                          backendScriptURL: URL(fileURLWithPath: CommandLine.arguments[2]),
                          applyPayload: { _ in }, resetGameState: {}, log: { _ in })
        let windows = TrainerToolWindowStore()
        func open(_ model: Hades2SaveEditorModel) -> NSWindow {
            windows.open(id: "advanced-journey", title: "Advanced Save journey", localization: localization, theme: .standard) {
                TrainerToolWindowContent(canClose: { !model.busy }, onClose: model.close) { Hades2SaveEditorView(model: model) }
            }
        }
        let model = Hades2SaveEditorModel(session: session)
        let window = open(model)
        until("Save document did not open") { model.workspaceID != nil && !model.busy && !model.querying && !model.items.isEmpty }
        model.selectTarget("main/Profile2.sav")
        until("target selection did not finish") { !model.busy }
        let root = window.contentView!
        until("Core source/target selectors did not mount for the typed journey") {
            let controls = nativeAccessibilityControls(root)
            return controls.contains { $0.identifier == "hades2.saveEditor.source" && $0.enabled }
                && controls.contains { $0.identifier == "hades2.saveEditor.target" && $0.enabled }
        }
        let original = try Data(contentsOf: base.appendingPathComponent("saves/Profile1.sav"))
        let targetBefore = try Data(contentsOf: base.appendingPathComponent("saves/Profile2.sav"))

        func enter(_ name: String, in model: Hades2SaveEditorModel) {
            guard let row = model.items.first(where: { $0.rawID == name }) else { fatalError("Advanced table missing: \(name)") }
            model.enterAdvanced(row)
            until("Advanced navigation did not finish: \(name)") { !model.querying && !model.items.isEmpty }
        }
        // Picker navigation remains separately user-run. All edits below use
        // the actual mounted controls, completion, Changes and Apply owners.
        model.selectDomain(.advanced)
        until("Advanced root did not open") { !model.querying && model.items.contains { $0.rawID == "GameState" } }
        enter("GameState", in: model); enter("AdvancedFixture", in: model)

        func typeDraft(_ field: NSTextField, _ value: String) {
            guard let owner = field.window else { fatalError("native input has no window") }
            field.scrollToVisible(field.bounds)
            require(owner.makeFirstResponder(field), "native input could not focus")
            guard let editor = field.currentEditor() as? NSTextView else { fatalError("native field editor missing") }
            editor.selectAll(nil); editor.insertText(value, replacementRange: editor.selectedRange())
        }
        func edit(_ field: NSTextField, _ value: String) {
            typeDraft(field, value)
            field.window?.makeFirstResponder(nil); pump()
        }
        func sendReturn(to sheet: NSWindow) {
            let event = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: sheet.windowNumber,
                context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
                isARepeat: false, keyCode: 36
            )!
            app.sendEvent(event)
            pump()
        }
        func clickSheetParent() {
            let event = NSEvent.mouseEvent(
                with: .leftMouseDown, location: CGPoint(x: 12, y: 12), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1
            )!
            app.sendEvent(event)
            pump()
        }
        func clickButton(_ key: String, in sheet: NSWindow) {
            guard let content = sheet.contentView,
                  let control = namedNativeControl(content, role: "AXButton", name: text(key)),
                  control.enabled && !control.frame.isEmpty else { fatalError("native button missing: \(key)") }
            let point = sheet.convertPoint(fromScreen: CGPoint(x: control.frame.midX, y: control.frame.midY))
            let now = ProcessInfo.processInfo.systemUptime
            func event(_ type: NSEvent.EventType) -> NSEvent {
                NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: now,
                                windowNumber: sheet.windowNumber, context: nil,
                                eventNumber: 2, clickCount: 1, pressure: 1)!
            }
            // This is confined to the synthetic fixture process, including
            // the up event if AppKit tracks the button synchronously.
            app.postEvent(event(.leftMouseUp), atStart: true)
            app.sendEvent(event(.leftMouseDown))
            if let up = app.nextEvent(matching: .leftMouseUp, until: Date(), inMode: .default, dequeue: true) {
                app.sendEvent(up)
            }
            pump()
        }
        func mutationCommands() throws -> [String] {
            let log = try String(contentsOf: base.appendingPathComponent("commands.jsonl"), encoding: .utf8)
            return try log.split(separator: "\n").compactMap { line in
                let request = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]
                let command = request?["command"] as? String
                return command == "save_editor_stage" || command == "save_editor_apply" ? command : nil
            }
        }
        func search(_ value: String) -> Hades2SaveEditorEntry {
            guard let input = fields(root).first(where: { $0.placeholderString == text("host.saveEditor.searchContent") })
            else { fatalError("native search field missing") }
            edit(input, value)
            until("Advanced search did not complete") { !model.querying && model.items.contains { $0.rawID == value } }
            return model.items.first { $0.rawID == value }!
        }
        func press(_ owner: NSView, _ key: String) {
            guard let button = namedNativeControl(owner, role: "AXButton", name: text(key)), button.enabled, button.press()
            else { fatalError("actual Save button missing: \(key)") }
            pump()
        }
        func scalarInput(_ row: Hades2SaveEditorEntry) -> NSTextField {
            guard let input = fields(root).first(where: { $0.isEditable && $0.accessibilityIdentifier() == "hades2.saveEditor.field." + row.id })
            else { fatalError("editable Advanced scalar has no actual inline control: \(row.rawID)") }
            return input
        }
        func numericOrText(_ name: String, _ value: String) {
            let row = search(name)
            edit(scalarInput(row), value)
            until("Advanced completed scalar did not stage") { !model.busy && model.pendingActions.contains { $0.entryID == row.id } }
        }
        func openValue(_ row: Hades2SaveEditorEntry) -> NSView {
            let identifier = "hades2.saveEditor.editValue." + row.id
            guard let button = nativeAccessibilityControls(root).first(where: { $0.identifier == identifier }),
                  button.enabled, button.press() else { fatalError("Advanced type/structure editor missing: \(row.rawID)") }
            until("Advanced structure sheet did not open") { window.attachedSheet != nil }
            let sheet = window.attachedSheet!.contentView!
            until("Advanced typed value did not load") {
                fields(sheet).contains { $0.isEditable && $0.accessibilityIdentifier() == "hades2.saveEditor.advanced.typedValue" }
            }
            return sheet
        }
        func typed(_ row: Hades2SaveEditorEntry, _ value: String, probeLanguage: Bool = false, probeBackend: Bool = false) throws {
            var sheet = openValue(row)
            var sheetWindow = window.attachedSheet!
            func typedInput(_ owner: NSView) -> NSTextField {
                fields(owner).first { $0.isEditable && $0.accessibilityIdentifier() == "hades2.saveEditor.advanced.typedValue" }!
            }
            var input = typedInput(sheet)
            if probeLanguage {
                typeDraft(input, "unfinished draft")
                localization.language = .zhCN; pump(0.30)
                require(input.stringValue == "unfinished draft", "Advanced language/detail refresh replaced focused draft")
                localization.language = .en; pump(0.30)
                require(input.stringValue == "unfinished draft", "Advanced bilingual refresh discarded unfinished text")
                let before = try mutationCommands()
                let malformed = ["{", "[", "{-"]
                for (index, invalid) in malformed.enumerated() {
                    typeDraft(input, invalid)
                    switch index {
                    case 0: sendReturn(to: sheetWindow)
                    case 1: clickSheetParent()
                    default: press(sheet, "host.done")
                    }
                    require(window.attachedSheet === sheetWindow,
                            "rejected typed Done dismissed the Advanced sheet")
                    require(input.stringValue == invalid && model.typedDrafts[row.id] == invalid,
                            "rejected typed Done did not retain the exact draft")
                    let nativeInput = input as? TrainerTextField.Field
                    require(nativeInput?.presentation == .invalid
                            && nativeInput?.validationMessage == text("hades2.saveEditor.invalidDraft")
                            && model.editFailures[row.id] != nil,
                            "invalid typed Done lost the native or model correction")
                    let after = try mutationCommands()
                    require(after == before, "locally rejected typed Done staged or applied an invalid value")
                }
                press(sheet, "host.done")
                require(window.attachedSheet === sheetWindow && input.stringValue == malformed.last,
                        "footer Done discarded a retained rejected draft")
                let esc = NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: sheetWindow.windowNumber,
                    context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
                    isARepeat: false, keyCode: 53
                )!
                app.sendEvent(esc)
                pump()
                require(window.attachedSheet === sheetWindow && input.stringValue == malformed.last,
                        "Escape no longer follows Done on a rejected typed draft")
                typeDraft(input, value)
                guard let retiredBinding = (input.delegate as? TrainerTextField.Coordinator)?.edit?.text else {
                    fatalError("Advanced field did not own its editing binding before Cancel")
                }
                clickButton("host.cancel", in: sheetWindow)
                until("Cancel did not close the Advanced sheet") { window.attachedSheet == nil }
                let cancelled = try mutationCommands()
                require(cancelled == before && model.typedDrafts[row.id] == nil && model.editFailures[row.id] == nil,
                        "Cancel staged, applied, or retained a discarded typed edit: mutationDelta=\(Array(cancelled.dropFirst(before.count))) draft=\(String(describing: model.typedDrafts[row.id])) correction=\(String(describing: model.editFailures[row.id]?.key)) busy=\(model.busy)")
                // Native field retirement and delegate callbacks need not settle
                // in the same order as the Cancel button's action.
                retiredBinding.wrappedValue = value
                require(model.typedDrafts[row.id] == nil,
                        "The retired Advanced field republished its cancelled draft")
                sheet = openValue(row)
                sheetWindow = window.attachedSheet!
                input = typedInput(sheet)
                require(input.stringValue != value, "reopening picked up input that Cancel discarded")
                retiredBinding.wrappedValue = value
                require(model.typedDrafts[row.id] == nil,
                        "The retired Advanced field published into a new sheet")
            }
            if probeBackend {
                // Structurally tagged JSON reaches the real backend, where
                // the codec owner rejects inconsistent allocation hints.
                let rejected = "{\"luaType\":\"table\",\"arraySize\":1,\"hashSize\":0,\"entries\":[]}"
                let count = model.pendingCount
                let before = try mutationCommands()
                typeDraft(input, rejected)
                sendReturn(to: sheetWindow)
                until("backend refusal did not retain its field correction") { !model.busy && model.editFailures[row.id] != nil }
                require(window.attachedSheet === sheetWindow && input.stringValue == rejected
                        && model.typedDrafts[row.id] == rejected,
                        "backend-refused Done dismissed or cleared the Advanced sheet")
                require(model.pendingCount == count && !model.pendingActions.contains { $0.entryID == row.id },
                        "refused typed value joined the acknowledged Changes batch")
                let after = try mutationCommands()
                require(after == before + ["save_editor_stage"], "backend-refused Done retried or wrote the save")
                clickButton("host.cancel", in: sheetWindow)
                until("Cancel did not close the codec-refused draft") { window.attachedSheet == nil }
                let cancelled = try mutationCommands()
                require(cancelled == after && model.typedDrafts[row.id] == nil
                        && model.editFailures[row.id] == nil && model.pendingCount == count,
                        "Cancel did not discard only the codec-refused typed draft")
                sheet = openValue(row)
                sheetWindow = window.attachedSheet!
                input = typedInput(sheet)
                require(input.stringValue != rejected, "reopening picked up text the user cancelled")
            }
            let before = try mutationCommands()
            typeDraft(input, value)
            if probeLanguage {
                // Unlike an AX action, a pointer action requires the reopened
                // sheet's native presentation animation to have finished.
                pump(0.35)
                clickButton("host.done", in: sheetWindow)
            }
            else if probeBackend { clickSheetParent() }
            else { sendReturn(to: sheetWindow) }
            until("Advanced typed Done did not stage and close after acceptance") {
                !model.busy && model.pendingActions.contains { $0.entryID == row.id } && window.attachedSheet == nil
            }
            let after = try mutationCommands()
            require(after == before + ["save_editor_stage"], "accepted typed Done must stage once without applying")
            require(model.editFailures[row.id] == nil && model.typedDrafts[row.id] == nil,
                    "acknowledged typed correction retained its rejected draft or error")
        }
        func membership(_ operation: String, key: String, value: String? = nil) {
            let row = search("Members")
            let sheet = openValue(row)
            require(namedNativeControl(sheet, role: "AXStaticText", name: text("hades2.saveEditor.advanced.keyType")) == nil,
                    "membership keyType picker exposed a redundant inline label")
            guard let keyInput = fields(sheet).first(where: { $0.placeholderString == text("hades2.saveEditor.advanced.key") })
            else { fatalError("native membership key input missing") }
            edit(keyInput, key)
            if let value {
                let input = fields(sheet).first { $0.placeholderString == text("hades2.saveEditor.advanced.memberValue") }!
                edit(input, value)
            }
            press(sheet, operation)
            until("membership completion did not finish") { !model.busy }
            press(sheet, "host.done")
            until("membership sheet did not close") { window.attachedSheet == nil }
        }
        func apply(_ expected: Int) {
            require(model.pendingCount == expected, "unexpected independently removable Advanced action count")
            press(root, "host.saveEditor.applyChanges")
            until("Advanced Apply did not verify and refresh") { !model.busy && !model.querying && model.pendingCount == 0 && model.lastApplyReceipt != nil }
            require(model.lastApplyReceipt!.source == "main/Profile1.sav" && model.lastApplyReceipt!.target == "main/Profile2.sav"
                    && !model.lastApplyReceipt!.runtimeReloaded, "Advanced receipt lost source/target or promised runtime reload")
        }

        numericOrText("Number", "-0.0")
        require(model.pendingActions.first?.typedAfter?.object["encoding"] as? String == "ieee754",
                "scalar negative zero was lost through the actual backend wire")
        numericOrText("Number", "8.25")
        for (name, expected) in [("NumericZero", "0"), ("NumericOne", "1")] {
            let row = search(name)
            let input = scalarInput(row)
            require(row.valueType == "number" && input.stringValue == expected,
                    "numeric zero/one was rendered as a Boolean scalar")
            let count = model.pendingCount
            edit(input, input.stringValue + ".0")
            until("unchanged zero/one input did not finish") { !model.busy }
            require(model.pendingCount == count && model.editFailures[row.id] == nil,
                    "unchanged zero/one input did not round-trip as a number")
        }
        let largeScalar = search("LargeScalar")
        require(scalarInput(largeScalar).stringValue == "1267650600228229401496703205376",
                "actual large scalar prefill used an inexact mathematical integer")
        numericOrText("LargeScalar", "2535301200456458802993406410752")
        model.query()
        until("large scalar did not refresh") { !model.querying }
        require(scalarInput(model.items.first { $0.rawID == "LargeScalar" }!).stringValue
                    == "2535301200456458802993406410752",
                "large staged scalar prefill changed across observation refresh")
        let boolean = search("Boolean")
        require(namedNativeControl(root, role: "AXCheckBox", name: "trainer.toggle." + boolean.displayName)?.press() == true, "Advanced boolean is not a native inline control")
        until("Advanced boolean did not stage") { !model.busy && model.pendingActions.contains { $0.entryID == boolean.id } }
        numericOrText("Text", "  exact  "); numericOrText("Empty", "")
        try typed(search("Binary"), "{\"luaType\":\"string\",\"encoding\":\"base64\",\"value\":\"AP4=\"}", probeLanguage: true)
        try typed(search("Nil"), "{\"luaType\":\"number\",\"value\":3}", probeBackend: true)
        try typed(search("Members"), "{\"luaType\":\"table\",\"entries\":[{\"key\":{\"luaType\":\"boolean\",\"value\":true},\"value\":{\"luaType\":\"string\",\"value\":\"boolean changed\"}},{\"key\":{\"luaType\":\"number\",\"value\":1},\"value\":{\"luaType\":\"string\",\"value\":\"number changed\"}},{\"key\":{\"luaType\":\"string\",\"value\":\"1\"},\"value\":{\"luaType\":\"string\",\"value\":\"string changed\"}},{\"key\":{\"luaType\":\"string\",\"encoding\":\"base64\",\"value\":\"/w==\"},\"value\":{\"luaType\":\"string\",\"value\":\"binary changed\"}}]}")
        let precision = search("Precision")
        let precisionSheet = openValue(precision)
        let precisionInput = fields(precisionSheet).first {
            $0.isEditable && $0.accessibilityIdentifier() == "hades2.saveEditor.advanced.typedValue"
        }!
        let precisionPrefill = precisionInput.stringValue
        require(precisionPrefill.contains("1267650600228229401496703205376")
                && Hades2SaveTypedValue(text: precisionPrefill) != nil,
                "the actual typed table prefill refused its unchanged exact large number")
        let nanBits = ["010000000000f8ff", "020000000000f07f"]
        require(nanBits.allSatisfy { precisionPrefill.contains($0) },
                "the typed table prefill lost the original NaN sign or payload")
        var precisionDraft = TrainerJSONNumericInput.jsonObject(from: precisionPrefill) as! [String: Any]
        var precisionEntries = precisionDraft["entries"] as! [[String: Any]]
        for index in precisionEntries.indices {
            let key = precisionEntries[index]["key"] as! [String: Any]
            switch key["value"] as? String {
            case "Sibling": precisionEntries[index]["value"] = ["luaType": "string", "value": "changed"]
            case "Large":
                var value = precisionEntries[index]["value"] as! [String: Any]
                value["encoding"] = NSNull()
                precisionEntries[index]["value"] = value
            case "Zero":
                precisionEntries[index]["value"] = ["luaType": "number", "encoding": NSNull(),
                                                      "value": "raw negative zero fixture literal"]
            default: break
            }
        }
        precisionDraft["entries"] = precisionEntries
        // Enter the raw user token through the real control, before typed-value
        // construction can turn negative zero into its IEEE wire tag.
        let siblingEdit = TrainerJSONNumericInput.jsonText(from: precisionDraft)
            .replacingOccurrences(of: "\"raw negative zero fixture literal\"", with: "-0.0")
        edit(precisionInput, siblingEdit)
        until("sibling-only typed edit did not stage with unchanged large numbers") {
            !model.busy && model.pendingActions.contains { $0.entryID == precision.id }
        }
        require(model.editFailures[precision.id] == nil, "valid exact-number prefill retained an edit failure")
        let precisionReview = model.pendingActions.first { $0.entryID == precision.id }!
        require(nanBits.allSatisfy { bits in
            precisionReview.typedBefore?.json.contains(bits) == true
                && precisionReview.typedAfter?.json.contains(bits) == true
        }, "the typed review lost NaN bits during a sibling-only edit")
        press(precisionSheet, "host.done")
        until("precision structure sheet did not close") { window.attachedSheet == nil }
        let removed = search("Removed")
        guard let remove = nativeAccessibilityControls(root).first(where: { $0.identifier == "hades2.saveEditor.unset." + removed.id })
        else { fatalError("Advanced field removal control missing") }
        require(remove.press(), "Advanced field removal did not dispatch")
        until("Advanced unset did not stage") { !model.busy && model.pendingActions.contains { $0.entryID == removed.id } }
        let untouched = try Data(contentsOf: base.appendingPathComponent("saves/Profile2.sav"))
        require(untouched == targetBefore, "Advanced staging wrote before explicit Apply")
        apply(10)
        try Data(contentsOf: base.appendingPathComponent("saves/Profile2.sav")).write(to: base.appendingPathComponent("after-advanced-first.sav"))

        let membershipRow = search("Members")
        var membershipSheet = openValue(membershipRow)
        edit(fields(membershipSheet).first { $0.placeholderString == text("hades2.saveEditor.advanced.key") }!, "  unfinished key  ")
        edit(fields(membershipSheet).first { $0.placeholderString == text("hades2.saveEditor.advanced.memberValue") }!, "invalid member value")
        press(membershipSheet, "hades2.saveEditor.advanced.addMember")
        require(namedNativeControl(membershipSheet, role: "AXStaticText", name: text("hades2.saveEditor.invalidDraft")) != nil,
                "invalid membership did not expose its correction")
        press(membershipSheet, "host.done")
        until("invalid membership editor did not dismiss") { window.attachedSheet == nil }
        membershipSheet = openValue(membershipRow)
        require(fields(membershipSheet).first { $0.placeholderString == text("hades2.saveEditor.advanced.key") }?.stringValue == "  unfinished key  ",
                "reopening the table lost its unfinished membership key")
        require(fields(membershipSheet).first { $0.placeholderString == text("hades2.saveEditor.advanced.memberValue") }?.stringValue == "invalid member value",
                "reopening the table lost its unfinished membership value")
        require(namedNativeControl(membershipSheet, role: "AXStaticText", name: text("hades2.saveEditor.invalidDraft")) != nil,
                "reopening the table lost its membership correction")
        press(membershipSheet, "host.done")
        until("membership draft editor did not dismiss") { window.attachedSheet == nil }
        // Reopen, edit TrainerTextField so firstResponder moves to SheetPresentationWindow, then press Esc.
        membershipSheet = openValue(membershipRow)
        edit(fields(membershipSheet).first { $0.placeholderString == text("hades2.saveEditor.advanced.key") }!, "  escaped draft  ")
        let attachedSheet = window.attachedSheet!
        let escEvent = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: attachedSheet.windowNumber,
            context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
            isARepeat: false, keyCode: 53
        )!
        app.sendEvent(escEvent)
        until("Esc did not dismiss Hades2SaveAdvancedValueView after TrainerTextField ended editing") {
            window.attachedSheet == nil
        }

        membership("hades2.saveEditor.advanced.addMember", key: "Added", value: "{\"luaType\":\"number\",\"value\":42}")
        func toggleReview() {
            guard let button = nativeAccessibilityControls(root).first(where: {
                $0.identifier == "hades2.saveEditor.reviewToggle"
            }), button.enabled, button.press() else { fatalError("Advanced review did not dispatch") }
            pump()
        }
        toggleReview()
        let initialAdded = model.pendingActions.first!
        guard let removeAdded = nativeAccessibilityControls(root).first(where: { $0.identifier == "hades2.saveEditor.remove." + initialAdded.entryID }),
              removeAdded.press() else { fatalError("new member action has no native per-action removal") }
        until("new member action removal did not finish") { !model.busy && model.pendingCount == 0 }
        membership("hades2.saveEditor.advanced.addMember", key: "Added", value: "{\"luaType\":\"number\",\"value\":42}")
        let added = model.pendingActions.first!
        toggleReview()
        try typed(added.editorEntry, "{\"luaType\":\"boolean\",\"value\":false}")
        toggleReview()
        membership("hades2.saveEditor.advanced.removeMember", key: "1")
        try typed(search("Nil"), "{\"luaType\":\"nil\",\"value\":null}")
        apply(3)
        let installedSource = try Data(contentsOf: base.appendingPathComponent("saves/Profile1.sav"))
        require(installedSource == original, "Advanced explicit-target Apply overwrote its fixed source")
        var active = Data("SGB1".utf8); active.append(contentsOf: [8, 0, 0, 0]); active.append(Data("Profile2".utf8))
        try active.write(to: base.appendingPathComponent("saves/activeProfile"))
        window.performClose(nil)
        until("Advanced document did not close") { model.workspaceID == nil }
        let reopened = Hades2SaveEditorModel(session: session)
        let reopenedWindow = open(reopened)
        until("Advanced installed target did not reopen") { !reopened.busy && !reopened.querying && reopened.sourceRelativePath == "Profile2.sav" && !reopened.items.isEmpty }
        reopened.selectDomain(.advanced)
        until("reopened Advanced root missing") { !reopened.querying && !reopened.items.isEmpty }
        enter("GameState", in: reopened); enter("AdvancedFixture", in: reopened)
        require(reopened.items.first { $0.rawID == "Number" }?.value == AnyHashable(8.25), "reopened numeric value disagrees with acknowledged Apply")
        require(reopened.items.first { $0.rawID == "LargeScalar" }?.value
                    == AnyHashable(Double(sign: .plus, exponent: 101, significand: 1)),
                "large scalar changed through native input, Apply or reopening")
        require(reopened.items.first { $0.rawID == "Text" }?.value == AnyHashable("  exact  "), "Advanced text whitespace was normalized away")
        require(reopened.items.first { $0.rawID == "Empty" }?.value == AnyHashable(""), "Advanced empty string was refused")
        require(!reopened.items.contains { $0.rawID == "Removed" } && reopened.items.contains { $0.rawID == "Nil" }, "nil and field absence were conflated")
        enter("Precision", in: reopened)
        require(reopened.items.first { $0.rawID == "Sibling" }?.value == AnyHashable("changed"),
                "sibling-only typed edit did not survive reopening")
        require(reopened.items.first { $0.rawID == "Large" }?.value == AnyHashable(Double(sign: .plus, exponent: 100, significand: 1))
                && reopened.items.first { $0.rawID == "Huge" }?.value == AnyHashable(Double(sign: .plus, exponent: 1023, significand: 1)),
                "sibling-only typed edit changed a large IEEE value")
        reopened.leaveAdvanced()
        until("precision parent did not reload") { !reopened.querying && reopened.items.contains { $0.rawID == "Members" } }
        enter("Members", in: reopened)
        require(reopened.items.contains { $0.rawID == "base64:/w==" } && reopened.items.contains { $0.rawID == "Added" && $0.value == AnyHashable(false) },
                "binary key navigation or new member revision did not survive reopening")
        reopenedWindow.performClose(nil); pump(); session.stop(); pump()
        print("save_advanced_native_player_journey_ok")
    }
}
