import AppKit
import CryptoKit
import Darwin
import Foundation
import SwiftUI
import TrainerCore

private func require(_ condition: @autoclosure () -> Bool, _ message: String) {
    if !condition() { fatalError(message) }
}
private func pump(_ seconds: TimeInterval = 0.05) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }
private func until(_ message: String, _ condition: () -> Bool) {
    let deadline = Date().addingTimeInterval(8)
    while !condition() && Date() < deadline { pump(0.02) }
    require(condition(), message)
}
private func views<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
    (view as? T).map { [$0] } ?? view.subviews.flatMap { views(type, in: $0) }
}
private func digest(_ url: URL) throws -> String {
    SHA256.hash(data: try Data(contentsOf: url)).map { String(format: "%02x", $0) }.joined()
}

/// Core's own Save Editor, model and window, over the Hades II Worker. No Hades
/// frontend type appears here: everything Core shows came through contract 1.
@MainActor
enum SaveCoreEditorJourney {
    private static let base = URL(fileURLWithPath: ProcessInfo.processInfo.environment["MGT_SAVE_JOURNEY_FIXTURE"]!)
    private static let first = base.appendingPathComponent("saves/Profile1.sav")
    private static let second = base.appendingPathComponent("saves/Profile2.sav")
    private static let gift = "gift:Hecate:GiftPoints"
    private static let negativeZero = #"{"luaType":"number","encoding":"ieee754","value":"0000000000000080"}"#
    private static var localization: TrainerLocalizationStore!

    private static func session() throws -> TrainerBackendSession {
        let manifest = try JSONSerialization.jsonObject(with: Data(contentsOf: base.appendingPathComponent("module.json"))) as! [String: Any]
        let hello = try JSONSerialization.jsonObject(with: Data(contentsOf: base.appendingPathComponent("fixture-hello.json"))) as! [String: Any]
        let target = manifest["targetApplication"] as! [String: Any]
        let descriptor = GameModuleDescriptor(id:manifest["id"] as! String,displayName:manifest["displayName"] as! String,
            targetProcessName:target["processName"] as! String,targetBundleIdentifier:target["bundleIdentifier"] as! String,
            expectedHostProtocolVersion:hello["hostVersion"] as! Int,expectedModuleProtocolVersion:manifest["protocolVersion"] as! Int,
            swiftWorker:true,supportsSaveManagement:true)
        return try SaveJourneysMain.session(descriptor: descriptor)
    }

    /// The Worker starts a new log each time it starts, so this is one Worker's requests.
    private static func commands() -> [String] {
        let log = (try? String(contentsOf: base.appendingPathComponent("commands.jsonl"), encoding: .utf8)) ?? ""
        return log.split(separator: "\n").compactMap {
            (try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any])?["command"] as? String
        }
    }

    private static func keepCommands(_ name: String) throws {
        try FileManager.default.copyItem(at: base.appendingPathComponent("commands.jsonl"), to: base.appendingPathComponent(name))
    }

    private static func backup(_ receipt: TrainerSaveEditorReceipt, _ file: String) throws -> Data {
        try Data(contentsOf: base.appendingPathComponent("data/saves/snapshots/\(receipt.previousSnapshotId!)/files/main/\(file)"))
    }

    private static func settled(_ model: TrainerSaveEditorModel) -> Bool { !model.busy && !model.queryLoading }

    private static func search(_ model: TrainerSaveEditorModel, _ domain: String, _ text: String) {
        model.selectDomain(domain)
        model.search = text
        model.query()
        until("search did not finish: \(domain) \(text) \(model.failures)") { settled(model) && !model.rows.isEmpty }
    }

    private static func raw(_ model: TrainerSaveEditorModel, _ name: String) -> TrainerSaveEditorRow {
        search(model, "discover", name)
        return model.rows.first { $0.typedText && $0.name == name }!
    }

    private static func stage(_ model: TrainerSaveEditorModel, _ id: String, _ value: Any) {
        model.stage(id, operation: "set", value: value, workspace: model.workspaceID, baseline: model.baselineGeneration!)
        until("\(id) did not stage: \(model.failures)") { settled(model) && model.review.actions.contains { $0.id == id } }
    }

    static func run() throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited); app.finishLaunching(); enableNativeAccessibility()
        let defaults = InMemoryDefaults()
        defaults.set(TrainerPresentationLanguage.en.rawValue, forKey: TrainerLocalizationStore.userDefaultsKey)
        localization = TrainerLocalizationStore(defaults: defaults)
        let manifest = try JSONSerialization.jsonObject(with: Data(contentsOf:base.appendingPathComponent("module.json"))) as! [String:Any]
        let prefix = (manifest["hostCapabilities"] as! [String:Any])["presentationKeyPrefix"] as! String
        let tables = try Dictionary(uniqueKeysWithValues: TrainerPresentationLanguage.allCases.map { language in
            let file = base.appendingPathComponent("hades2." + language.rawValue + ".json")
            guard let entries = TrainerModuleStringTable.decodeTable(try Data(contentsOf:file)) else {
                fatalError("Missing staged Hades II locale table: " + file.path)
            }
            return (language,entries)
        })
        let strings = TrainerModuleStringTable(tables:tables)
        require(localization.registerModulePresentation(prefix:prefix) {
            strings.string($0,language:$2,arguments:$1)
        },"the actual standalone module presentation could not register")
        let session = try session()
        let written = try editAndApply(session)
        try editExactValues(session)
        try editBackupAndRefuseMovedTarget(session, snapshot: written)
        try recoverDamagedSlot(session)
        try loseWorkerWithDraft(session)
        session.stop(); pump()
        try loseWorkerDuringApply()
        print("save_core_editor_journey_ok")
    }

    /// Source and target differ; one linked semantic edit and one typed edit, through the mounted window.
    private static func editAndApply(_ session: TrainerBackendSession) throws -> String {
        let sourceBytes = try Data(contentsOf: first), targetBytes = try Data(contentsOf: second)
        let model = TrainerSaveEditorModel(session: session)
        let windows = TrainerToolWindowStore()
        let window = windows.open(id: "core", title: "Core editor", localization: localization, theme: .standard) { model.windowContent() }
        let root = window.contentView!
        func shows(_ text: String, in view: NSView) -> Bool {
            view.layoutSubtreeIfNeeded()
            return namedNativeControl(view, role: "AXStaticText", name: text) != nil
        }
        func press(_ title: String, in view: NSView) {
            until("button unavailable: \(title)") {
                view.layoutSubtreeIfNeeded()
                return namedNativeControl(view, role: "AXButton", name: title)?.enabled == true
            }
            require(namedNativeControl(view, role: "AXButton", name: title)!.press(), "button did not press: \(title)")
        }
        until("Core did not open the Hades II save: \(model.failures)") { model.workspaceID != nil && settled(model) && !model.rows.isEmpty }
        require(model.domains.first?.title == "All content" && model.selectedTargetID == "main/Profile1.sav",
                "default document is not in Core's shapes")
        model.selectTarget("main/Profile2.sav", baseline: model.baselineGeneration)
        until("target was not selected") { settled(model) && model.selectedTargetID == "main/Profile2.sav" }
        require(model.source?.id == "main/Profile1.sav", "choosing a target replaced the source")

        // An ordinary field through its native control.
        search(model, "relationships", "Nectar")
        until("gift field is not mounted") {
            root.layoutSubtreeIfNeeded()
            return views(NSTextField.self, in: root).contains { $0.isEditable && $0.identifier?.rawValue == "Hecate · Nectar" }
        }
        let field = views(NSTextField.self, in: root).first { $0.isEditable && $0.identifier?.rawValue == "Hecate · Nectar" }!
        require(field.stringValue == "7" && window.makeFirstResponder(field), "gift field did not take focus")
        let editor = field.currentEditor() as! NSTextView
        editor.selectAll(nil); editor.insertText("10", replacementRange: editor.selectedRange())
        window.makeFirstResponder(nil)
        until("gift did not stage") { settled(model) && model.review.actions.map(\.id) == [gift] }
        require(model.review.actions[0].effects.count == 1 && model.review.effectCount == 1, "the linked gift total is missing")

        // A raw value as text Core cannot read.
        let number = raw(model, "Number")
        require(number.displayValue == "4.5" && number.value == nil, "a query row carried its raw text")
        func openSheet() -> (NSView, NSTextView) {
            press(localization.localized("host.saveEditor.editTypedText"), in: root)
            until("typed sheet did not open: \(model.failures)") {
                window.attachedSheet?.contentView.map { !views(NSTextView.self, in: $0).isEmpty } == true
            }
            let sheet = window.attachedSheet!.contentView!
            return (sheet, views(NSTextView.self, in: sheet).first { $0.identifier?.rawValue == "Number" }!)
        }
        func type(_ text: String, into view: NSTextView) {
            require(view.window!.makeFirstResponder(view), "typed text did not take focus")
            view.selectAll(nil); view.insertText(text, replacementRange: view.selectedRange())
        }
        search(model, "discover", "Number")
        model.search = "Number"
        until("typed rows are not mounted") { root.layoutSubtreeIfNeeded(); return shows("4.5", in: root) }
        var (sheet, input) = openSheet()
        require(input.string == #"{"luaType":"number","value":4.5}"#, "sheet does not show the Worker's text: \(input.string)")
        let before = commands().filter { $0 == "save_editor_stage" }.count
        for (index, language) in [TrainerPresentationLanguage.en, .zhCN].enumerated() {
            localization.language = language
            until("language did not settle") { settled(model) && model.language == language }
            let invalid = #"{"luaType":"number","value":9007199254740993}"#
            type(invalid, into: input)
            press(localization.localized("host.done"), in: sheet)
            let reason = localization.string("hades2.saveEditor.error.typedText")
            until("the refusal is not explained in \(language)") { settled(model) && shows(reason, in: sheet) }
            require(reason != "hades2.saveEditor.error.typedText" && input.string == invalid && window.attachedSheet != nil,
                    "a refused draft was closed or rewritten")
            require(commands().filter { $0 == "save_editor_stage" }.count == before + index + 1, "a refused draft was sent twice")
            require(model.review.actions.map(\.id) == [gift] && !model.canApply, "a refused draft reached the review or allowed Apply")
        }
        localization.language = .en
        until("English did not return") { settled(model) && model.language == .en }
        type(negativeZero, into: input)
        press(localization.localized("host.done"), in: sheet)
        until("typed text was not accepted: \(model.failures)") { settled(model) && window.attachedSheet == nil && model.review.count == 2 }
        (sheet, input) = openSheet()
        require(input.string == negativeZero, "reopening shows different text: \(input.string)")
        press(localization.localized("host.cancel"), in: sheet)
        until("Cancel did not close the sheet") { window.attachedSheet == nil }

        let typedAction = model.review.actions.first { $0.id == number.id }!
        require(typedAction.name == "GameState › AdvancedFixture › Number", "raw review name lost its path")
        for line in ["Hecate · Nectar", "7 → 10", "Gift resource total · Nectar: 11 → 14", typedAction.name, "4.5 → -0"] {
            until("review does not show: \(line)") { shows(line, in: root) }
        }
        let untouched = try Data(contentsOf: second)
        require(untouched == targetBytes, "staging wrote the target")
        press(localization.localized("host.saveEditor.applyChanges"), in: root)
        until("Apply did not finish: \(model.failures)") { settled(model) && model.receipt != nil }
        let receipt = model.receipt!, installed = try digest(second), kept = try backup(receipt, "Profile2.sav")
        let source = try Data(contentsOf: first)
        require(receipt.verified && receipt.runtimeReloaded == false && receipt.target.id == "main/Profile2.sav", "wrong receipt")
        require(receipt.installedSHA256 == installed && kept == targetBytes, "receipt or pre-write copy does not match the disk")
        require(source == sourceBytes && model.review.count == 0, "Apply changed the source or kept the edits")
        until("the installed digest is not shown") { shows("SHA-256 · " + installed, in: root) }
        try Data(contentsOf: second).write(to: base.appendingPathComponent("after-core.sav"))
        window.performClose(nil)
        until("the workspace was not released") { model.workspaceID == nil && !session.currentStatus.busy }
        return receipt.previousSnapshotId!
    }

    /// The save header, the extra Lua values and numbers that JSON cannot hold, each through the mounted sheet.
    private static func editExactValues(_ session: TrainerBackendSession) throws {
        let source = try Data(contentsOf: first)
        let model = TrainerSaveEditorModel(session: session)
        let windows = TrainerToolWindowStore()
        let window = windows.open(id: "exact", title: "Exact values", localization: localization, theme: .standard) { model.windowContent() }
        until("live save did not open: \(model.failures)") { model.workspaceID != nil && settled(model) && !model.rows.isEmpty }
        model.selectTarget("main/Profile2.sav", baseline: model.baselineGeneration)
        until("target was not selected") { settled(model) && model.selectedTargetID == "main/Profile2.sav" }
        func open(_ path: [String]) {
            if model.selectedDomainID != "advanced" { model.selectDomain("advanced") }
            else if model.breadcrumbs.count > 1 {
                model.browse(model.breadcrumbs.first!, workspace: model.workspaceID, baseline: model.baselineGeneration)
            }
            until("the save's top level did not open: \(model.failures)") { settled(model) && model.canBrowse && model.breadcrumbs.count == 1 }
            for name in path {
                guard let row = model.rows.first(where: { $0.name == name && $0.navigation != nil }) else {
                    fatalError("no table \(name) in \(model.rows.map(\.name))")
                }
                model.browse(row, workspace: model.workspaceID)
                until("\(name) did not open: \(model.failures)") { settled(model) && model.canBrowse && model.breadcrumbs.last?.title == name }
            }
        }
        func edit(_ name: String, from shown: String? = nil, _ change: (String) -> String) {
            guard let row = model.rows.first(where: { $0.name == name && $0.typedText }) else {
                fatalError("no value \(name) in \(model.rows.map(\.name))")
            }
            model.detail(row.id)
            until("\(name) did not open its sheet: \(model.failures)") {
                window.attachedSheet?.contentView.map { view in views(NSTextView.self, in: view).contains { $0.identifier?.rawValue == name } } == true
            }
            let sheet = window.attachedSheet!.contentView!
            let input = views(NSTextView.self, in: sheet).first { $0.identifier?.rawValue == name }!
            require(shown == nil || input.string == shown, "\(name) shows \(input.string)")
            let text = change(input.string)
            require(text != input.string && input.window!.makeFirstResponder(input), "\(name) cannot be edited")
            input.selectAll(nil); input.insertText(text, replacementRange: input.selectedRange())
            until("Done is not available for \(name)") {
                sheet.layoutSubtreeIfNeeded()
                return namedNativeControl(sheet, role: "AXButton", name: localization.localized("host.done"))?.enabled == true
            }
            require(namedNativeControl(sheet, role: "AXButton", name: localization.localized("host.done"))!.press(), "Done did not press")
            until("\(name) was not accepted: \(model.failures)") {
                settled(model) && window.attachedSheet == nil && model.review.actions.contains { $0.id == row.id }
            }
        }
        func number(_ value: String) -> String { #"{"luaType":"number","value":\#(value)}"# }
        func string(_ value: String) -> String { #"{"luaType":"string","value":"\#(value)"}"# }
        open(["Save container header"])
        edit("Timestamp · uint64 decimal", from: string("18446744073709551615")) { _ in string("18446744073709551614") }
        edit("Completed runs") { _ in number("4294967295") }
        open(["Extra Lua payloads"])
        edit("1", from: number("12.5")) { _ in number("-5.25") }
        edit("3") { _ in #"{"luaType":"number","encoding":"nonfinite","value":"-inf"}"# }
        open(["Extra Lua payloads", "4", "inf"])
        edit("Nested", from: string("original")) { _ in string("infinite edited") }
        open(["GameState", "AdvancedFixture"])
        edit("LargeScalar", from: number("1267650600228229401496703205376")) { _ in number("2535301200456458802993406410752") }
        edit("Binary") { _ in #"{"luaType":"string","encoding":"base64","value":"AP4="}"# }
        edit("Precision") { $0.replacingOccurrences(of: "original", with: "changed") }
        edit("Members") { $0.replacingOccurrences(of: "binary key", with: "binary changed") }
        require(model.review.count == 9 && model.canApply, "exact edits are missing: \(model.review.actions.map(\.name))")
        model.apply(baseline: model.baselineGeneration)
        until("exact values did not apply: \(model.failures)") { settled(model) && model.receipt != nil }
        let unchanged = try Data(contentsOf: first)
        require(model.receipt!.verified && unchanged == source, "exact values changed the source")
        try Data(contentsOf: second).write(to: base.appendingPathComponent("after-exact.sav"))
        window.performClose(nil)
        until("the workspace was not released") { model.workspaceID == nil && !session.currentStatus.busy }
    }

    /// A backup is a read-only source without a default target, and a target that disappears keeps the draft.
    private static func editBackupAndRefuseMovedTarget(_ session: TrainerBackendSession, snapshot: String) throws {
        let copy = base.appendingPathComponent("data/saves/snapshots/\(snapshot)/files/main/Profile2.sav")
        let copied = try Data(contentsOf: copy)
        let model = TrainerSaveEditorModel(session: session, snapshotID: snapshot)
        model.open(language: .en)
        until("backup did not open: \(model.failures)") { !model.sources.isEmpty && settled(model) }
        model.selectedSourceID = "main/Profile2.sav"
        if model.source?.id != "main/Profile2.sav" { model.openSelection() }
        until("backup source did not open: \(model.failures)") { model.source?.id == "main/Profile2.sav" && settled(model) }
        require(model.source?.kind == "managedBackup" && model.selectedTargetID.isEmpty, "a backup chose its own write target")
        let large = raw(model, "LargeScalar")
        stage(model, large.id, #"{"luaType":"number","encoding":"ieee754","value":"020000000000f07f"}"#)
        require(!model.canApply, "Apply is available without a target")

        // Newer content is captured, not refused.
        try Data(contentsOf: base.appendingPathComponent("target-newer.sav")).write(to: second)
        let newer = try Data(contentsOf: second)
        model.selectTarget("main/Profile2.sav", baseline: model.baselineGeneration)
        until("target was not selected") { settled(model) && model.canApply }
        let draft = model.review
        let aside = base.appendingPathComponent("Profile2.aside")
        try FileManager.default.moveItem(at: second, to: aside)
        model.apply(baseline: model.baselineGeneration)
        until("a missing target was not refused: \(model.failures)") { settled(model) && model.failures["apply"] != nil }
        let recreated = FileManager.default.fileExists(atPath: second.path)
        require(model.selectedTargetID.isEmpty && model.review == draft && !model.canApply && !recreated,
                "a moved target lost the draft or was written: \(model.failures)")
        try FileManager.default.moveItem(at: aside, to: second)
        model.selectTarget("main/Profile2.sav", baseline: model.baselineGeneration)
        until("the returned target was not selected") { settled(model) && model.canApply && model.failures["apply"] == nil }
        model.apply(baseline: model.baselineGeneration)
        until("the retained draft did not apply: \(model.failures)") { settled(model) && model.receipt != nil }
        let kept = try backup(model.receipt!, "Profile2.sav"), unchanged = try Data(contentsOf: copy)
        require(kept == newer && unchanged == copied, "the newer target was not captured, or the backup source changed")
        try Data(contentsOf: second).write(to: base.appendingPathComponent("after-backup.sav"))
        model.close()
        until("backup editor did not close") { !session.currentStatus.busy }
    }

    private static func recoverDamagedSlot(_ session: TrainerBackendSession) throws {
        var damaged = try Data(contentsOf: second)
        damaged[damaged.count - 1] ^= 1
        try damaged.write(to: second)
        let model = TrainerSaveEditorModel(session: session)
        model.open(language: .en)
        until("live save did not open: \(model.failures)") { model.workspaceID != nil && settled(model) && !model.rows.isEmpty }
        let reason = model.sourceIssues.first { $0.relativePath == "Profile2.sav" }!.presentation
        require(localization.string(reason) != reason.key && model.recoveryTargets.map(\.id) == ["main/Profile2.sav"],
                "the damaged slot is not explained or not offered for recovery")
        model.beginRepair()
        model.selectRepairSource("main/Profile1.sav"); model.selectRepairTarget("main/Profile2.sav")
        model.previewRepair()
        until("recovery preview: \(String(describing: model.repairFailure))") { !model.busy && model.repairPlan != nil }
        let previewed = try Data(contentsOf: second)
        require(previewed == damaged, "a recovery preview wrote the slot")
        model.confirmRepair()
        until("recovery receipt: \(String(describing: model.repairFailure))") { !model.busy && model.repairReceipt != nil }
        let repaired = try Data(contentsOf: second), source = try Data(contentsOf: first)
        let kept = try Data(contentsOf: base.appendingPathComponent(
            "data/saves/snapshots/\(model.repairReceipt!.previousSnapshotID)/files/main/Profile2.sav"))
        require(repaired == source && kept == damaged, "recovery lost the source bytes or the damaged original")
        model.close()
        until("recovery editor did not close") { !session.currentStatus.busy }
    }

    private static func loseWorkerWithDraft(_ session: TrainerBackendSession) throws {
        let model = TrainerSaveEditorModel(session: session)
        let windows = TrainerToolWindowStore()
        let window = windows.open(id: "lost", title: "Lost worker", localization: localization, theme: .standard) { model.windowContent() }
        until("live save did not open: \(model.failures)") { model.workspaceID != nil && settled(model) && !model.rows.isEmpty }
        stage(model, "resource:MetaCurrency", 77)
        let row = raw(model, "Number")
        model.detail(row.id)
        until("typed sheet did not open") { window.attachedSheet?.contentView.map { !views(NSTextView.self, in: $0).isEmpty } == true }
        let input = views(NSTextView.self, in: window.attachedSheet!.contentView!).first { $0.identifier?.rawValue == "Number" }!
        require(input.window!.makeFirstResponder(input), "typed text did not take focus")
        input.selectAll(nil); input.insertText("unfinished", replacementRange: input.selectedRange())
        let draft = model.review, saves = try [first, second].map { try Data(contentsOf: $0) }
        try keepCommands("commands-before-loss.jsonl")

        var children = [pid_t](repeating: 0, count: 8)
        let count = proc_listchildpids(getpid(), &children, Int32(children.count * MemoryLayout<pid_t>.size))
        require(count == 1 && kill(children[0], SIGKILL) == 0, "expected exactly one Worker to lose: \(children)")
        until("the lost workspace did not expire") { model.failures["workspace"]?.key == "host.save.error.workspaceExpired" }
        until("the Worker did not restart") { session.currentStatus.backendAvailable && !session.currentStatus.busy }
        pump(0.2)
        require(model.review == draft && input.string == "unfinished" && window.attachedSheet != nil, "losing the Worker discarded the draft")
        require(!model.canEditRows && !model.canApply, "an expired workspace still accepts edits")
        model.apply(baseline: model.baselineGeneration)
        model.stage("resource:MetaCurrency", operation: "set", value: 78, workspace: model.workspaceID, baseline: model.baselineGeneration!)
        pump(0.2)
        let after = try [first, second].map { try Data(contentsOf: $0) }
        require(commands().isEmpty && after == saves, "the new Worker received work from the lost one: \(commands())")
        model.dismissDetail()
        model.openSelection()
        until("the save did not reopen: \(model.failures)") { settled(model) && model.canEditRows && model.review.count == 0 }
        model.close(); window.performClose(nil)
        until("reopened editor did not close") { !session.currentStatus.busy }
    }

    /// The Worker exits after the file is replaced and before it can say so.
    private static func loseWorkerDuringApply() throws {
        try Data(contentsOf: first).write(to: base.appendingPathComponent("transaction-original.sav"))
        let mode = base.appendingPathComponent("transaction-mode"), event = base.appendingPathComponent("transaction-event")
        try Data("exit-after-install".utf8).write(to: mode)
        let session = try session()
        let model = TrainerSaveEditorModel(session: session)
        model.open(language: .en)
        until("live save did not open: \(model.failures)") { model.workspaceID != nil && settled(model) && !model.rows.isEmpty }
        let original = try Data(contentsOf: first)
        stage(model, "resource:MetaCurrency", 4321)
        model.apply(baseline: model.baselineGeneration)
        until("the Worker did not stop after installing") { FileManager.default.fileExists(atPath: event.path) }
        try keepCommands("commands-unknown-apply.jsonl")
        try FileManager.default.removeItem(at: mode)
        until("an unanswered Apply is not reported: \(model.failures)") { model.failures["apply"]?.key == "host.save.error.applyUnconfirmed" }
        until("the Worker did not restart") { session.currentStatus.backendAvailable && !session.currentStatus.busy }
        let installed = try Data(contentsOf: first)
        require(installed != original && model.receipt == nil && !model.canApply, "an unknown Apply was presented as an outcome")
        model.apply(baseline: model.baselineGeneration)
        pump(0.3)
        require(commands().isEmpty, "an unknown Apply was sent again: \(commands())")
        model.openSelection()
        until("the save did not reopen: \(model.failures)") { settled(model) && model.canEditRows }
        search(model, "resources", "MetaCurrency")
        require(model.rows.first { $0.id == "resource:MetaCurrency" }?.displayValue == "4321", "reopening does not show the disk")
        require(model.review.count == 0 && model.recoveryUnresolved && model.recoveryPath != nil && !model.canApply,
                "the interrupted write is not held for recovery")
        let unchanged = try Data(contentsOf: first)
        require(unchanged == installed, "reopening wrote the save")
        model.close(); session.stop(); pump()
    }
}
