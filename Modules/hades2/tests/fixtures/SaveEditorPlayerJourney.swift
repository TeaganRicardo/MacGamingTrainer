import AppKit
import Foundation
import SwiftUI

private func require(_ condition: @autoclosure () -> Bool, _ message: String) {
    if !condition() { fatalError(message) }
}

private func pump(_ seconds: TimeInterval = 0.10) {
    RunLoop.current.run(until: Date().addingTimeInterval(seconds))
}

private func until(_ message: String, _ condition: () -> Bool) {
    let deadline = Date().addingTimeInterval(5)
    while !condition() && Date() < deadline { pump(0.02) }
    require(condition(), message)
}

@MainActor private func pumpNativeEvent() {
    if let event = NSApp.nextEvent(matching: .any, until: Date().addingTimeInterval(0.02), inMode: .default, dequeue: true) {
        NSApp.sendEvent(event)
    }
    pump(0.01)
}

@MainActor private final class MenuSelection {
    var opened = false
    var pressedReturn = false
}

private func fields(_ view: NSView) -> [NSTextField] {
    (view as? NSTextField).map { [$0] } ?? view.subviews.flatMap(fields)
}

/// Use the real SwiftUI popup. AppKit tracks menus in a nested run loop,
/// so post arrow and Return events there, scoped to this fixture's window.
@MainActor private func choose(
    _ title: String, pickerLabel: String, in window: NSWindow, openWithClick: Bool = false
) {
    let root = window.contentView!
    let bounds = window.convertToScreen(root.convert(root.bounds, to: nil))
    func readyPicker() -> NativeAccessibilityControl? {
        guard let control = namedNativeControl(root, role: "AXPopUpButton", name: pickerLabel),
              control.enabled, !control.frame.isEmpty, bounds.contains(control.frame) else { return nil }
        return control
    }
    until("picker \(pickerLabel) did not become enabled and visible") { readyPicker() != nil }
    pump(0.10)
    let picker = readyPicker()!
    let selection = MenuSelection()
    let observer = NotificationCenter.default.addObserver(
        forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main
    ) { note in
        MainActor.assumeIsolated {
            let menu = note.object as! NSMenu
            guard menu.items.contains(where: { $0.title == title }) else { return }
            selection.opened = true
            let deadline = Date().addingTimeInterval(3)
            let timer = Timer(timeInterval: 0.08, repeats: true) { timer in
                MainActor.assumeIsolated {
                    if Date() >= deadline {
                        timer.invalidate(); menu.cancelTracking()
                        return
                    }
                    let accept = menu.highlightedItem?.title == title
                    let key = accept ? "\r" : String(UnicodeScalar(NSDownArrowFunctionKey)!)
                    let event = NSEvent.keyEvent(
                        with: .keyDown, location: .zero, modifierFlags: accept ? [] : [.numericPad, .function],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                        context: nil, characters: key, charactersIgnoringModifiers: key,
                        isARepeat: false, keyCode: accept ? 36 : 125
                    )!
                    if accept {
                        selection.pressedReturn = true
                        timer.invalidate()
                    }
                    NSApp.postEvent(event, atStart: true)
                }
            }
            RunLoop.current.add(timer, forMode: .eventTracking)
        }
    }
    defer { NotificationCenter.default.removeObserver(observer) }
    require(NSApp.isActive && window.isKeyWindow, "fixture lost the native picker window")
    var axPressed: Bool? = nil
    if openWithClick {
        let frame = picker.frame
        let center = window.convertPoint(fromScreen: NSPoint(x: frame.midX, y: frame.midY))
        // On the hosted runner, the bottom target popup refuses AXPress
        // even in a key window. Its native bezel accepts a fixture-local click.
        for kind in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let click = NSEvent.mouseEvent(with: kind, location: center, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: kind == .leftMouseDown ? 1 : 0)!
            NSApp.postEvent(click, atStart: false)
        }
    } else {
        // Clicks injected into the inspector can stop at its scroll view.
        // Prefer native AXPress (works on macOS 27 without Full Keyboard Access),
        // and fall back to accessibility focus + Down if AXPress does not open the menu.
        let pressed = picker.press()
        axPressed = pressed
        if pressed {
            let pressDeadline = Date().addingTimeInterval(1.5)
            while !selection.opened && Date() < pressDeadline { pumpNativeEvent() }
        }
        if !selection.opened {
            let target = readyPicker() ?? picker
            let setFocus = NSSelectorFromString("setAccessibilityFocused:")
            let isFocused = NSSelectorFromString("isAccessibilityFocused")
            typealias SetFocus = @convention(c) (AnyObject, Selector, Bool) -> Void
            typealias IsFocused = @convention(c) (AnyObject, Selector) -> Bool
            require(target.object.responds(to: setFocus) && target.object.responds(to: isFocused),
                    "picker \(pickerLabel) does not expose accessibility focus")
            unsafeBitCast(target.object.method(for: setFocus), to: SetFocus.self)(target.object, setFocus, true)
            let focused = unsafeBitCast(target.object.method(for: isFocused), to: IsFocused.self)
            let deadline = Date().addingTimeInterval(3)
            while !focused(target.object, isFocused) && Date() < deadline { pumpNativeEvent() }
            require(focused(target.object, isFocused),
                    "picker \(pickerLabel) did not accept focus (axPress=\(pressed) fullKeyboardAccess=\(NSApp.isFullKeyboardAccessEnabled) firstResponder=\(String(describing: window.firstResponder)) frame=\(target.frame))")
            let key = String(UnicodeScalar(NSDownArrowFunctionKey)!)
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.numericPad, .function],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: 125)!
            NSApp.postEvent(event, atStart: true)
        }
    }
    let openDeadline = Date().addingTimeInterval(5)
    while !selection.pressedReturn && Date() < openDeadline { pumpNativeEvent() }
    require(selection.opened, "picker \(pickerLabel) did not begin tracking its native menu (axPress=\(String(describing: axPressed)) fullKeyboardAccess=\(NSApp.isFullKeyboardAccessEnabled))")
    require(selection.pressedReturn, "keyboard did not reach \(title) in picker \(pickerLabel)")
    print("native picker selected: \(pickerLabel) · \(title)")
    pump()
}

enum SaveEditorPlayerJourney {
    @MainActor static func run() throws {
        let executable = URL(fileURLWithPath: CommandLine.arguments[1])
        let manifest = URL(fileURLWithPath: CommandLine.arguments[2])
        let base = URL(fileURLWithPath: ProcessInfo.processInfo.environment["MGT_SAVE_JOURNEY_FIXTURE"]!)
        let app = NSApplication.shared
        app.setActivationPolicy(.regular); app.finishLaunching(); enableNativeAccessibility()
        let defaults = InMemoryDefaults()
        defaults.set(TrainerPresentationLanguage.en.rawValue, forKey: TrainerLocalizationStore.userDefaultsKey)
        let localization = TrainerLocalizationStore(defaults: defaults)
        localization.registerModulePresentation(prefix: Hades2GameModule.presentationKeyPrefix) {
            Hades2GameModule.presentationText(key: $0, arguments: $1, language: $2)
        }
        func text(_ key: String, _ arguments: [String] = []) -> String {
            localization.string(key, arguments: arguments)
        }
        let session = TrainerBackendSession(client: BackendClient(process:
            BackendProcess(executableURL: executable, argumentsPrefix: [])))
        try session.start(descriptor: Hades2GameModule.descriptor, backendScriptURL: manifest,
                          applyPayload: { _ in }, resetGameState: {}, log: { _ in })
        let model = Hades2SaveEditorModel(session: session)
        let windows = TrainerToolWindowStore()
        func open(_ model: Hades2SaveEditorModel) -> NSWindow {
            windows.open(id: "player-journey", title: "Save player journey", localization: localization, theme: .standard) {
                TrainerToolWindowContent(canClose: { !model.busy }, onClose: model.close) {
                    Hades2SaveEditorView(model: model)
                }
            }
        }
        let window = open(model)
        window.setContentSize(NSSize(width: 980, height: 700))
        // Drain AppKit's event queue until this fixture owns its native window.
        app.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        let activationDeadline = Date().addingTimeInterval(5)
        while (!app.isActive || !window.isKeyWindow) && Date() < activationDeadline {
            pumpNativeEvent()
        }
        require(app.isActive && window.isKeyWindow, "fixture did not own its native window")
        until("real Save source did not open") { model.workspaceID != nil && !model.busy && !model.querying && !model.items.isEmpty }
        let root = window.contentView!
        let originalSHA = model.sourceSHA256
        let originalBytes = try Data(contentsOf: base.appendingPathComponent("saves/Profile1.sav"))
        pump()
        require(root.bounds.size == NSSize(width: 980, height: 700), "unexpected content size: \(root.bounds)")
        choose("Profile2.sav", pickerLabel: "hades2.saveEditor.target", in: window, openWithClick: true)
        until("explicit physical write target was not selected") { !model.busy && model.selectedTargetID == "main/Profile2.sav" }
        require(model.sourceRelativePath == "Profile1.sav" && model.sourceSHA256 == originalSHA,
                "choosing a write target replaced the originally read source")

        func edit(_ field: NSTextField, _ value: String, submit: Bool = false, finish: Bool = true) {
            field.scrollToVisible(field.bounds)
            require(window.makeFirstResponder(field), "could not focus native Save input")
            guard let editor = field.currentEditor() as? NSTextView else { fatalError("native Save field editor missing") }
            editor.selectAll(nil); editor.insertText(value, replacementRange: editor.selectedRange())
            if submit { editor.doCommand(by: #selector(NSResponder.insertNewline(_:))) }
            if finish { window.makeFirstResponder(nil) }
            pump()
        }
        func search(_ query: String) {
            guard let field = fields(root).first(where: { $0.placeholderString == text("host.saveEditor.searchContent") })
            else { fatalError("native Save search input missing") }
            edit(field, query, submit: true)
            until("native search did not complete: \(query)") { model.search == query && !model.querying && !model.items.isEmpty }
        }
        func entry(_ id: String) -> Hades2SaveEditorEntry {
            guard let entry = model.items.first(where: { $0.id == id }) else { fatalError("searched entity field missing: \(id)") }
            return entry
        }
        func numericInput(_ id: String, basket: Bool = false) -> NSTextField {
            let name = basket ? model.pendingActions.first(where: { $0.entryID == id })!.name : entry(id).displayName
            guard let field = fields(root).first(where: { $0.isEditable && $0.accessibilityIdentifier() == "hades2.saveEditor.field." + id }) else {
                fatalError("native numeric Save control missing: \(name)")
            }
            return field
        }
        func number(_ id: String, _ value: String, basket: Bool = false) {
            edit(numericInput(id, basket: basket), value)
            until("completed numeric edit did not stage: \(id)") {
                !model.busy && model.pendingActions.contains { $0.entryID == id && String(describing: $0.after!.base) == value }
            }
        }
        func press(_ key: String, _ arguments: [String] = []) {
            guard let control = namedNativeControl(root, role: "AXButton", name: text(key, arguments)),
                  control.enabled, control.press() else { fatalError("native Save action unavailable: \(key)") }
            pump()
        }
        func remove(_ id: String, remaining: Int) {
            let identifier = "hades2.saveEditor.remove." + id
            guard let control = nativeAccessibilityControls(root).first(where: { $0.identifier == identifier }),
                  control.enabled, control.press() else { fatalError("native per-action remove missing: \(id)") }
            until("native action removal did not finish: \(id)") {
                !model.busy && model.pendingCount == remaining && !model.pendingActions.contains { $0.entryID == id }
            }
        }
        func toggleChanges(review: Bool) {
            guard let control = nativeAccessibilityControls(root).first(where: { $0.identifier == "hades2.saveEditor.reviewToggle" }),
                  control.enabled, control.press() else { fatalError("review toggle missing or disabled") }
            until("review did not switch views") {
                let id = review ? "hades2.saveEditor.remove." + model.pendingActions.first!.entryID : "hades2.saveEditor.scope.all"
                return nativeAccessibilityControls(root).contains { $0.identifier == id }
            }
        }
        func applyFrame() -> NSRect {
            guard let apply = namedNativeControl(root, role: "AXButton", name: text("host.saveEditor.applyChanges")),
                  let picker = namedNativeControl(root, role: "AXPopUpButton", name: "hades2.saveEditor.target") else {
                fatalError("missing sticky Apply or picker")
            }
            let visible = window.convertToScreen(root.convert(root.bounds, to: nil))
            require(visible.contains(apply.frame) && visible.contains(picker.frame)
                    && picker.frame.maxX <= apply.frame.minX && abs(picker.frame.midY - apply.frame.midY) < 8,
                    "write target and Apply no longer fit together at 980×700")
            return apply.frame
        }

        func control(_ identifier: String) -> NativeAccessibilityControl {
            nativeAccessibilityControls(root).first { $0.identifier == identifier }!
        }
        func searchNativeInput() -> NSTextField {
            fields(root).first { $0.placeholderString == text("host.saveEditor.searchContent") }!
        }
        func hold(_ command: String, inspect: () -> Void) throws {
            let gate = base.appendingPathComponent(".hold-" + command)
            try Data().write(to: gate)
            inspect()
            try FileManager.default.removeItem(at: gate)
        }
        func navigationDuringStage() {
            require(model.busy && searchNativeInput().isEnabled && control("hades2.saveEditor.scope.all").enabled,
                    "an entry-local request disabled unrelated navigation")
            require(!control("hades2.saveEditor.source").enabled && !control("hades2.saveEditor.target").enabled,
                    "an entry-local request failed to keep read-source and write-target changes locked")
        }
        let idleSearchFrame = searchNativeInput().frame
        try hold("save_editor_query") {
            require(control("hades2.saveEditor.scope.resources").press(), "could not switch to resource scope")
            until("scope query did not start") { model.querying }
            pump()
            require(searchNativeInput().frame == idleSearchFrame,
                    "query indicator moved the search field while switching scope")
        }
        until("resource scope query did not finish") { !model.querying && model.selectedScope == "resources" }
        require(control("hades2.saveEditor.scope.all").press(), "could not return to all content")
        until("all content query did not finish") { !model.querying && model.selectedScope == "all" }

        // Typeahead must complete while the native field editor keeps focus.
        // A combined owner/action query also works across the other locale.
        let searchInput = fields(root).first { $0.placeholderString == text("host.saveEditor.searchContent") }!
        edit(searchInput, "Hecate Salute", finish: false)
        until("owner/action typeahead did not find Hecate") {
            !model.querying && model.search == "Hecate Salute" && model.entityResults.contains { $0.id == "person:Hecate" }
        }
        require(searchInput.currentEditor() != nil, "typeahead stole the active search draft")
        pump()
        require(nativeAccessibilityControls(root).contains {
            $0.role == "AXStaticText" && $0.text == text("hades2.saveEditor.group.characters")
                && !$0.frame.isEmpty
        }, "results have no visible character section heading")
        let controls = nativeAccessibilityControls(root)
        for scope in ["all", "story", "growth", "resources", "records", "advanced"] {
            require(controls.contains { $0.identifier == "hades2.saveEditor.scope." + scope && $0.enabled },
                    "missing or unavailable scope: \(scope)")
        }
        require(!nativeAccessibilityControls(root).contains {
            $0.role == "AXDisclosureTriangle" || $0.label == text("hades2.saveEditor.investigate.details")
                || $0.label == text("hades2.saveEditor.workbench.technical")
        }, "ordinary Save information still requires an expansion control")
        edit(searchInput, "赫卡忒 致意", finish: false)
        until("cross-language owner/action search failed") {
            !model.querying && model.entityResults.contains { $0.id == "person:Hecate" }
        }
        edit(searchInput, "no-matching-save-field", finish: false)
        until("unmatched typeahead kept stale results") { !model.querying && model.items.isEmpty }
        guard let clear = nativeAccessibilityControls(root).first(where: { $0.identifier == "trainer.search.clear" }), clear.press()
        else { fatalError("native search clear did not dispatch") }
        until("clearing search did not restore browse results") { model.search.isEmpty && !model.querying && !model.items.isEmpty }

        // A simple resource journey crosses the actual search/inline/Changes/
        // Apply controls and the real codec/filesystem transaction exactly once.
        let initialTarget = try Data(contentsOf: base.appendingPathComponent("saves/Profile2.sav"))
        search("Ashes")
        let initialApplyFrame = applyFrame()
        let edited = numericInput("resource:MetaCurrency")
        let editedFrame = edited.convert(edited.bounds, to: nil)
        func assertEditedValue() {
            let field = numericInput("resource:MetaCurrency")
            require(field === edited && field.window === window && field.stringValue == "20",
                    "edited row remounted, blanked, or showed the stale value")
            require(field.convert(field.bounds, to: nil) == editedFrame, "edited row moved during stage acknowledgement")
        }
        try hold("save_editor_stage") {
            edit(edited, "20")
            navigationDuringStage()
            assertEditedValue()
            require(control("hades2.saveEditor.scope.resources").press(), "could not navigate during held edit")
            until("scope navigation did not dispatch before the stage acknowledged") {
                model.busy && model.querying && model.selectedScope == "resources"
            }
            assertEditedValue()
        }
        until("held edit did not stage") {
            assertEditedValue()
            return !model.busy && model.pendingActions.contains { $0.entryID == "resource:MetaCurrency" && $0.after == AnyHashable(20) }
        }
        until("resources scope query did not complete after the edit acknowledged") {
            assertEditedValue()
            return !model.querying && model.selectedScope == "resources"
                && model.items.contains { $0.id == "resource:MetaCurrency" }
        }
        for _ in 0..<12 {
            pump(1.0 / 120)
            assertEditedValue()
        }
        require(control("hades2.saveEditor.scope.all").press(), "could not return to the original scope")
        until("returning to all content lost the staged resource") {
            !model.querying && model.items.contains { $0.id == "resource:MetaCurrency" } && model.pendingCount == 1
        }
        require(applyFrame() == initialApplyFrame && searchInput.window === window,
                "staging unexpectedly displaced the action bar or switched to review")
        let stagedTarget = try Data(contentsOf: base.appendingPathComponent("saves/Profile2.sav"))
        require(stagedTarget == initialTarget,
                "inline staging wrote the target before explicit Apply")
        toggleChanges(review: true)
        require(applyFrame() == initialApplyFrame, "review displaced Apply")
        toggleChanges(review: false)
        require(model.search == "Ashes" && model.pendingCount == 1, "returning from review lost editor context")
        press("host.saveEditor.applyChanges")
        until("simple real Save Apply did not complete") { !model.busy && !model.querying && model.pendingCount == 0 && model.lastApplyReceipt != nil }
        let firstReceipt = model.lastApplyReceipt!
        require(firstReceipt.source == "main/Profile1.sav" && firstReceipt.target == "main/Profile2.sav" && !firstReceipt.runtimeReloaded,
                "simple Save receipt misrepresented source, target or runtime reload")
        try Data(contentsOf: base.appendingPathComponent("saves/Profile2.sav"))
            .write(to: base.appendingPathComponent("after-simple.sav"))

        // An inline enum uses the same native keyboard path as the target.
        search("QuestHelpDora")
        let selector = entry("quest:QuestHelpDora")
        choose(selector.choiceNames["Complete"] ?? text("hades2.saveEditor.quest.complete"),
               pickerLabel: "hades2.saveEditor.choice." + selector.id, in: window)
        until("enum selection did not stage") { !model.busy && model.pendingActions.first?.entryID == selector.id }
        require(model.pendingActions.first?.after == AnyHashable("Complete"), "enum choice lost its semantic value")
        toggleChanges(review: true); remove(selector.id, remaining: 0)

        // Three independent actions, middle removal and revision through the
        // actual Changes field. The Arcana action carries physical effects.
        search("Sorceress")
        let unlock = entry("card:ChanneledCast:Unlocked")
        try hold("save_editor_stage") {
            require(namedNativeControl(root, role: "AXCheckBox", name: "trainer.toggle." + unlock.displayName)?.press() == true,
                    "native inline boolean did not dispatch")
            pump()
            navigationDuringStage()
        }
        until("inline boolean did not stage linked effects") { !model.busy && model.pendingCount == 1 && model.pendingEffectCount == 7 }
        search("Hecate"); number("interaction:NPC_Hecate_01", "4")
        search("Ashes"); number("resource:MetaCurrency", "50")
        require(model.pendingActions.map(\.entryID) == [unlock.id, "interaction:NPC_Hecate_01", "resource:MetaCurrency"],
                "requested actions lost insertion order or independent ownership")
        toggleChanges(review: true); remove("interaction:NPC_Hecate_01", remaining: 2)
        number("resource:MetaCurrency", "75", basket: true)

        // A requested level and the unlock action's linked reset share one
        // physical field. Removing the direct action restores its linked owner.
        toggleChanges(review: false)
        search("Sorceress"); number("card:ChanneledCast:Level", "1")
        require(model.pendingCount == 3 && model.pendingEffectCount == 6,
                "overlapping direct intent duplicated a linked physical effect")
        toggleChanges(review: true)
        remove("card:ChanneledCast:Level", remaining: 2)
        require(model.pendingEffectCount == 7 && model.pendingPhysicalChangeCount == 9,
                "removing direct intent did not recompute the surviving linked projection")
        for effect in model.pendingActions.first!.effects {
            guard let name = effect.name, !name.isEmpty else { fatalError("linked effect has no presentation name") }
            require(nativeAccessibilityControls(root).contains { $0.text == name },
                    "linked physical effect was not directly visible")
        }

        // Expanding a structured change exposes its full text for native selection and copy.
        let layout = model.pendingActions.first!.effects.first { $0.rawID == "MetaUpgradeCardLayout" }!
        let fullLayout = layout.afterDisplay!
        let disclosureID = "hades2.saveEditor.deltaDisclosure." + layout.entryID
        let disclosures = nativeAccessibilityControls(root).filter {
            $0.identifier?.hasPrefix("hades2.saveEditor.deltaDisclosure.") == true
        }
        require(disclosures.map(\.identifier) == [disclosureID], "expected one card layout disclosure")
        func layoutTextNodes() -> [NativeAccessibilityControl] {
            nativeAccessibilityControls(root).filter {
                $0.valueText == fullLayout || $0.text == fullLayout
            }
        }
        func exposesFullLayout() -> Bool { !layoutTextNodes().isEmpty }
        func selectableLayout(in view: NSView) -> NSTextView? {
            if let field = view as? NSTextView, field.string == fullLayout, field.isSelectable {
                return field
            }
            return view.subviews.lazy.compactMap(selectableLayout).first
        }
        let closedDisclosureSize = control(disclosureID).frame.size
        let closedApplyFrame = applyFrame()
        require(!exposesFullLayout() && disclosures[0].press(), "structured layout not initially collapsed")
        until("structured layout did not expand") {
            control(disclosureID).label == text("host.disclosure.collapse")
        }
        until("expanded layout did not expose the complete text") { exposesFullLayout() }
        until("expanded layout did not mount a native selectable text view") { selectableLayout(in: root) != nil }
        let details = selectableLayout(in: root)!
        require(details.enclosingScrollView?.enclosingScrollView == nil, "structured details introduced a nested scroller")
        require(applyFrame() == closedApplyFrame, "structured text moved the sticky Apply action")
        require(!details.isEditable && window.makeFirstResponder(details),
                "structured layout must support native focus without being editable")
        details.selectAll(nil)
        require(details.selectedRange() == NSRange(location: 0, length: fullLayout.utf16.count),
                "native selection did not span the complete card layout")
        let board = NSPasteboard(name: .init("mgt.save.review." + UUID().uuidString))
        let copyTypes = details.writablePasteboardTypes
        require(details.writeSelection(to: board, types: copyTypes)
                && copyTypes.contains { board.string(forType: $0) == fullLayout },
                "native copy did not preserve the complete card layout")
        board.releaseGlobally()
        print("native structured layout copied: \(fullLayout.utf16.count) UTF-16 code units")
        require(control(disclosureID).press(), "could not collapse the layout")
        until("collapsed layout still exposed the entire value") {
            control(disclosureID).label == text("host.disclosure.expand") && !exposesFullLayout()
                && selectableLayout(in: root) == nil
        }
        until("collapse did not restore the previous review geometry") {
            control(disclosureID).frame.size == closedDisclosureSize && applyFrame() == closedApplyFrame
        }

        // Updating the chosen slot and active profile leaves the source and destination selected.
        try Data(contentsOf: base.appendingPathComponent("target-newer.sav"))
            .write(to: base.appendingPathComponent("saves/Profile2.sav"), options: .atomic)
        var active = Data("SGB1".utf8)
        active.append(contentsOf: [8, 0, 0, 0]); active.append(Data("Profile2".utf8))
        try active.write(to: base.appendingPathComponent("saves/activeProfile"))
        require(model.sourceSHA256 == originalSHA && model.sourceRelativePath == "Profile1.sav"
                && model.selectedTargetID == "main/Profile2.sav", "external target changes rebased source/target intent")
        press("host.saveEditor.applyChanges")
        until("multi-owner Save Apply did not finish") { !model.busy && !model.querying && model.pendingCount == 0 && model.lastApplyReceipt != nil }
        require(model.selectedTargetID == "main/Profile2.sav" && model.sourceSHA256 == originalSHA,
                "cross-slot Apply changed the source or destination selection")
        let lastReceipt = model.lastApplyReceipt!
        require(!lastReceipt.runtimeReloaded && !lastReceipt.hot && lastReceipt.previousSnapshotID != firstReceipt.previousSnapshotID,
                "multi-owner Apply lost its distinct recoverable disk receipt")
        let sourceAfterApply = try Data(contentsOf: base.appendingPathComponent("saves/Profile1.sav"))
        require(sourceAfterApply == originalBytes,
                "explicit-target Apply overwrote its fixed source")
        let originalWorkspace = model.workspaceID!
        window.performClose(nil)
        until("closing the native document did not release its workspace") { model.workspaceID == nil }
        let reopened = Hades2SaveEditorModel(session: session)
        let reopenedWindow = open(reopened)
        until("closed document did not reopen on the current selected source") {
            !reopened.busy && !reopened.querying && reopened.workspaceID != nil
                && reopened.sourceRelativePath == "Profile2.sav" && !reopened.items.isEmpty
        }
        require(reopenedWindow !== window && reopened.workspaceID != originalWorkspace && reopened.pendingCount == 0,
                "reopening retained the closed document's window, workspace or draft batch")
        require(reopened.items.first(where: { $0.id == "resource:MetaCurrency" })?.value == AnyHashable(75),
                "reopened source did not observe installed bytes")
        let report: [String: Any] = [
            "sourceSHA256": originalSHA, "firstSnapshot": firstReceipt.previousSnapshotID,
            "lastSnapshot": lastReceipt.previousSnapshotID, "source": lastReceipt.source,
            "target": lastReceipt.target, "runtimeReloaded": lastReceipt.runtimeReloaded,
            "swiftUIPopupSelectionTested": true,
        ]
        try JSONSerialization.data(withJSONObject: report).write(to: base.appendingPathComponent("journey.json"))
        reopenedWindow.performClose(nil); pump()
        session.stop(); pump()
        print("save_editor_player_journey_native_ok")
    }
}
