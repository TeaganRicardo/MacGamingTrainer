import AppKit
import Foundation
import SwiftUI
import TrainerCore

private func fail(_ text: String) -> Never {
    fputs("FAIL: \(text)\n", stderr)
    exit(1)
}

@MainActor
private func wait(_ message: String, _ predicate: () -> Bool) {
    let deadline = Date().addingTimeInterval(20)
    while Date() < deadline {
        if predicate() { return }
        RunLoop.current.run(until: Date().addingTimeInterval(0.01))
    }
    fail("Timed out: " + message)
}

/// A signed, independently built Dead Cells pack, mounted in Core with no
/// built-in module. This journey never attaches to or starts a real game.
@main
struct DeadCellsPackJourney {
    @MainActor
    static func main() throws {
        NSApplication.shared.setActivationPolicy(.accessory)
        enableNativeAccessibility()
        let args = CommandLine.arguments
        let home = URL(fileURLWithPath: args[1]), source = URL(fileURLWithPath: args[2]), destination = URL(fileURLWithPath: args[3])
        let save = home.appendingPathComponent("Library/Application Support/Steam/steamapps/common/Dead Cells/save/user_0.dat")
        let originalSave = try Data(contentsOf: save), originalArchive = try Data(contentsOf: source)
        let defaults = InMemoryDefaults()
        let localization = TrainerLocalizationStore(defaults: defaults, defaultLanguage: .en)
        localization.language = .en
        let application = TrainerApplicationCoordinator(contexts: [], localization: localization)
        var logs: [String] = []
        let library = TrainerPackLibrary(application: application, defaults: defaults) { logs.append($0) }
        library.start()
        guard application.contexts.map(\.id) == ["deadcells"],
              let context = application.context(id: "deadcells")?.typed(as: TrainerPackGame.self) else {
            fail("Production pack did not load: \(logs)")
        }
        let model = context.model
        let host = NSHostingView(rootView: TrainerGamePages(application: application)
            .trainerTheme(.standard).environmentObject(localization))
        let window = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: 1160, height: 860),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderBack(nil)
        func value(_ id: String) -> BackendValue? { model.state?.controls[id]?.value }
        func control(_ id: String) -> NativeAccessibilityControl? {
            nativeAccessibilityControls(host).first { $0.identifier == id }
        }
        func press(_ id: String) {
            wait("the \(id) control") { control(id).map { $0.enabled && $0.press() } == true }
        }
        func text(_ name: String) -> Bool {
            nativeAccessibilityControls(host).contains { $0.role == "AXStaticText" && $0.text == name }
        }
        wait("real Worker's first offline report") { model.state != nil && !context.session.currentStatus.busy }
        guard !model.connected, value("health") == nil, value("gold") == nil,
              value("gameSpeed")?.number == 1, value("infiniteHealth") == .bool(false),
              model.workbench.sections.map(\.id) == ["values", "common", "runActions", "mutations", "equipment", "progression", "management"] else {
            fail("Missing or fabricated baseline readings: \(String(describing: model.state))")
        }
        let shortcuts = Set(model.shortcuts.entries.map { $0.action.rawValue })
        guard shortcuts == Set(["infiniteHealth", "decreaseGameSpeed", "increaseGameSpeed", "disableAll", "freezeTimer",
            "invincibility", "noSkillCooldowns", "noKnockback", "oneHitKills", "invisible", "rapidFire", "infiniteGold",
            "infiniteCells", "infiniteAmmo", "infiniteFlasks", "noMalaise", "unlimitedJumps", "revealHidden", "freeMovement",
            "ignoreDoorConditions", "refillFlasks", "addScroll", "liftCurse", "clearMalaise", "revealMap", "activateTeleporters",
            "refreshShop", "teleportToExit", "restockShop"]) else { fail("Shortcut identities changed: \(shortcuts)") }
        wait("the original Health card") { text("Health") }
        press("trainer.lock.infiniteHealth")
        wait("the acknowledged offline lock") { value("infiniteHealth") == .bool(true) }
        guard model.state?.controls["infiniteHealth"]?.active == false, value("health") == nil else { fail("Requested health became observed gameplay") }
        // The old built-in mutation command is not a second pack admission path.
        var bypass: BackendFailure?
        context.session.send(commandName: "set_desired", connected: false,
                             params: ["feature": "infiniteHealth", "value": false], operation: "legacy bypass",
                             reply: { bypass = $0.failure })
        wait("the raw legacy command refusal") { bypass != nil && !context.session.currentStatus.busy }
        guard bypass?.code == "invalid_command", value("infiniteHealth") == .bool(true) else { fail("The legacy built-in command bypassed pack admission") }
        guard let speed = model.workbench.speed else { fail("No Game Speed") }
        model.set(speed, to: 1.5, generation: model.controlGeneration(speed.id))
        wait("the offline speed receipt") { value("gameSpeed")?.number == 1.5 && !context.session.currentStatus.busy }
        var profileSaved: Bool?
        model.saveProfile("Pack Profile") { profileSaved = $0 }
        wait("the real profile saved") { profileSaved == true && !context.session.currentStatus.busy }
        model.disableAll()
        wait("Disable All resets only desired settings") { value("infiniteHealth") == .bool(false) && value("gameSpeed")?.number == 1 }
        model.loadProfile("Pack Profile")
        wait("the actual profile loaded") { value("infiniteHealth") == .bool(true) && value("gameSpeed")?.number == 1.5 && !context.session.currentStatus.busy }
        let generation = model.generation
        context.restartBackend()
        wait("the new Worker's acknowledged settings restored") {
            model.generation != generation && value("infiniteHealth") == .bool(true) && value("gameSpeed")?.number == 1.5 && !context.session.currentStatus.busy
        }
        guard value("health") == nil, !model.connected else { fail("Offline restoration kept game readings") }
        model.runDiagnostics()
        wait("real diagnostic checks") { model.management.checks.count == 3 && !context.session.currentStatus.busy }
        localization.language = .zhCN
        wait("the bilingual module title") { text(localization.string("deadcells.vital.health")) }
        localization.language = .en

        // Open a real typed Dead Cells editor through Core, preserve an offline
        // staged draft, then verify the Worker-produced apply receipt and backup.
        let editor = model.makeSaveEditorModel()
        let tool = context.toolWindows.open(id: "pack-save-editor", title: "Save Editor",
                                            localization: localization, theme: .standard) { editor.windowContent() }
        _ = tool
        wait("the actual Dead Cells save rows") {
            !editor.busy && !editor.queryLoading && editor.rows.contains { $0.id == "progression.deathCells" }
        }
        guard let row = editor.rows.first(where: { $0.id == "progression.deathCells" }), row.value == .int(42) else {
            fail("The actual HXS field did not load")
        }
        _ = editor.commitText(row, text: "300", workspace: editor.workspaceID)
        wait("the staged typed edit") { editor.review.count == 1 && editor.canApply }
        guard try Data(contentsOf: save) == originalSave else { fail("A draft wrote the save") }
        editor.apply(baseline: editor.baselineGeneration)
        wait("the real Save receipt") { editor.receipt != nil && !editor.busy }
        guard try Data(contentsOf: save) != originalSave else { fail("A committed draft did not write") }
        context.toolWindows.closeAll()
        wait("Save workspace closed") { !context.toolWindows.hasOpenWindows && !context.session.currentStatus.busy }
        context.saveManager.refresh()
        wait("the verified pre-edit backup") { !context.saveManager.busy && context.saveManager.snapshots.contains(where: \.valid) }

        // The same bounded native Workshop window works in a Core-only
        // installation. A system source/destination panel supplies these
        // fixture paths; the actual native field and preview button commit.
        guard let fileTool = model.workbench.management?.fileTransform,
              model.fileTransformIssue(fileTool) == nil else { fail("Offline Workshop is missing or inadmissible") }
        let transform = model.makeFileTransform(fileTool)
        let workshopWindow = context.toolWindows.open(id: "file-transform", title: localization.string(fileTool.key("title")),
                                                      localization: localization, theme: .standard) {
            TrainerToolWindowContent(canClose: { !transform.busy }) { TrainerFileTransformWindow(state: transform) }
        }
        func healthField(_ view: NSView) -> NSTextField? {
            if let field = view as? NSTextField, field.accessibilityIdentifier() == "deadcells.workshop.health" { return field }
            return view.subviews.lazy.compactMap { healthField($0) }.first
        }
        func workshopButton(_ role: String) -> NativeAccessibilityControl? {
            workshopWindow.contentView.flatMap { view in
                nativeAccessibilityControls(view).first { $0.identifier == fileTool.key(role) }
            }
        }
        transform.read(source)
        wait("the actual Workshop catalogue and neutral native field") {
            transform.catalog?.sourcePath == source.path && !transform.busy &&
                workshopWindow.contentView.flatMap(healthField)?.stringValue == "100" && workshopButton("export")?.enabled == false
        }
        guard let field = workshopWindow.contentView.flatMap(healthField), workshopWindow.makeFirstResponder(field),
              let textEditor = field.currentEditor() as? NSTextView else { fail("Workshop field was not mounted") }
        textEditor.selectAll(nil)
        textEditor.insertText("200%", replacementRange: textEditor.selectedRange())
        guard workshopWindow.makeFirstResponder(nil) else { fail("Workshop native edit failed") }
        wait("the typed preview button") { field.stringValue == "200" && workshopButton("preview")?.enabled == true }
        guard workshopButton("preview")?.press() == true else { fail("Workshop preview was not sent") }
        wait("actual PAK preview") { !transform.busy && transform.preview?.edits == ["health": .number(2)] }
        guard transform.preview?.report.changed["health"] == 1, try Data(contentsOf: source) == originalArchive else {
            fail("Workshop preview changed the input or had no effect")
        }
        transform.export(source, destination, transform.preview!.edits)
        wait("actual PAK export receipt") { !transform.busy && transform.receipt?.ruleCount == 1 }
        guard let folder = transform.receipt?.folder, folder.deletingLastPathComponent().path == destination.path,
              Set(try FileManager.default.contentsOfDirectory(atPath: folder.path)) == ["res.pak", "settings.json"],
              try Data(contentsOf: source) == originalArchive else { fail("Workshop export was not the expected independent transaction") }
        context.toolWindows.closeAll()
        wait("the offline Workshop window closes") { !context.toolWindows.hasOpenWindows && !context.session.currentStatus.busy }
        var approved: Bool?
        application.prepareForTermination { approved = $0 }
        wait("quit") { approved == true && !context.session.isStarted }
        window.contentView = nil
        window.close()
        print("deadcells_production_pack_journey_ok")
    }
}
