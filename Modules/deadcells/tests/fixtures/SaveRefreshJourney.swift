import AppKit

@main struct Main {
    @MainActor static func main() throws {
        let args = CommandLine.arguments
        let home = URL(fileURLWithPath: args[3], isDirectory: true)
        func marker(_ name: String) -> URL { home.appendingPathComponent(name) }
        func mark(_ name: String) throws { try Data().write(to: marker(name)) }
        func waiting(_ name: String) -> Bool { FileManager.default.fileExists(atPath: marker("waiting-" + name).path) }
        func clearWaiting(_ name: String) throws { try FileManager.default.removeItem(at: marker("waiting-" + name)) }
        func wait(_ message: String, _ condition: () -> Bool) {
            let deadline = Date().addingTimeInterval(8)
            while !condition() && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
            precondition(condition(), message)
        }

        let descriptor = GameModuleDescriptor(
            id: "deadcells", displayName: "Dead Cells", targetProcessName: "Dead Cells", targetBundleIdentifier: "",
            expectedHostProtocolVersion: 6, expectedModuleProtocolVersion: Int(args[4])!,
            supportsSaveManagement: true
        )
        let process = BackendProcess(executableURL: URL(fileURLWithPath: args[1]), argumentsPrefix: ["-I", "-S", "-u"])
        let session = TrainerBackendSession(client: BackendClient(process: process))
        defer { session.stop() }
        try session.start(descriptor: descriptor, backendScriptURL: URL(fileURLWithPath: args[2]),
                          applyPayload: { _ in }, resetGameState: {}, log: { print($0) })

        // The declared pack uses this shared production model.
        let model = TrainerSaveEditorModel(session: session)
        let field = "progression.deathCells"
        func shows(_ text: String) -> Bool { model.rows.map(\.id) == [field] && model.rows.first?.displayValue == text }
        model.open(language: .en)
        wait("first slot open") { !model.busy && !model.queryLoading && model.workspaceID == "first" && shows("15") }
        let generation = model.baselineGeneration!
        var staged = false
        model.stage(field, operation: "set", value: 77, workspace: "first", baseline: generation) { staged = $0 }
        wait("77 staged without applying") { staged && !model.queryLoading && model.canApply }
        let draft = model.review
        precondition(draft.count == 1 && draft.actions.first?.after == "77")

        // Gate the next request too, so the assertion is made after delivery of the
        // old reply and before the current reply. No wall-clock sleep orders replies.
        try mark("hold-query")
        model.query()
        wait("first refresh reached the worker") { waiting("query") }
        model.query()
        try mark("hold-next")
        try mark("release-query")
        wait("fresh query followed the released old response") { waiting("next") }
        precondition(shows("15") && model.queryLoading && model.review == draft && model.failures.isEmpty,
                     "late refresh replaced a row, ended the current query, or lost the draft")
        try mark("release-next")
        wait("fresh query finished") { !model.queryLoading && shows("15") }
        precondition(model.review == draft)
        try clearWaiting("query")

        // Switching source retires pending responses as soon as the new read is sent.
        // Keep the old source and draft until the read is confirmed, then replace both.
        try mark("hold-query")
        model.query()
        wait("old source query reached the worker") { waiting("query") }
        model.selectedSourceID = "local/user_1.dat"
        try mark("hold-open")
        model.openSelection()
        try mark("release-query")
        wait("replacement read was sent after the old reply") { waiting("open") }
        precondition(model.source?.id == "local/user_0.dat" && shows("15") && model.review == draft,
                     "retired refresh leaked while replacement source was loading")
        try mark("release-open")
        wait("replacement slot opened") { !model.busy && !model.queryLoading && model.workspaceID == "second" && shows("23") }
        precondition(model.source?.id == "local/user_1.dat" && model.review.count == 0 && !model.canApply)
        precondition(model.baselineGeneration == generation && model.failures.isEmpty)

        var retiredAccepted: Bool?
        model.stage(field, operation: "set", value: 99, workspace: "first", baseline: generation) { retiredAccepted = $0 }
        precondition(retiredAccepted == false && model.review.count == 0 && shows("23"),
                     "a retired field mutation was accepted against the replacement slot")
        model.close()
        wait("both workspaces closed; one stage and no Apply") {
            ["first", "second"].allSatisfy { (try? String(contentsOf: marker("closed-" + $0), encoding: .utf8)) == "1" }
        }
        print("Dead Cells Save refresh: draft preserved, retired page ignored, replacement slot owns the shared field")

        // Invoke the actual declared pack action with the fake peer only. No target monitor
        // or live/game worker is constructed. The shared Save Editor title belongs to Core.
        NSApplication.shared.setActivationPolicy(.accessory)
        enableNativeAccessibility()
        try mark("module-options")
        let localization = TrainerLocalizationStore(defaults: InMemoryDefaults())
        localization.language = .en
        let expectedTitle = localization.localized("host.saveEditor.title")
        precondition(expectedTitle == "Save Editor")
        let module = URL(fileURLWithPath: args[5], isDirectory: true)
        struct LocaleTable: Decodable { let entries: [String: String] }
        let tables = try Dictionary(uniqueKeysWithValues: TrainerPresentationLanguage.allCases.map { language in
            let url = module.appendingPathComponent("data/localization/deadcells." + language.rawValue + ".json")
            let table = try JSONDecoder().decode(LocaleTable.self, from: Data(contentsOf: url))
            return (language, table.entries)
        })
        let strings = TrainerModuleStringTable(tables: tables)
        for language in TrainerPresentationLanguage.allCases {
            let message = strings.string("deadcells.live.valueAdjusted", language: language, arguments: ["173", "100"])
            precondition(message.contains("173") && message.contains("100") && !message.contains("%@"),
                         "Adjusted values must show the request and game readback in \(language)")
            let flag = strings.string("deadcells.live.valueAdjusted", language: language,
                                      arguments: ["deadcells.live.flagOn", "deadcells.live.flagOff"])
            let (on, off) = language == .en ? ("On", "Off") : ("开启", "关闭")
            precondition(flag.contains(on) && flag.contains(off) && !flag.contains("deadcells."),
                         "Adjusted flags must use the current language")
        }
        precondition(localization.registerModulePresentation(prefix: "deadcells.") { key, args, language in
            strings.string(key, language: language, arguments: args)
        })
        let services = TrainerModuleServices(
            descriptor: descriptor, session: session, logSink: TrainerLogSink(url: marker("module.log")),
            targetObservation: TrainerTargetObservation(isRunning: false, launchGeneration: 0)
        )
        let workbench = try JSONDecoder().decode(GamePackWorkbench.self, from: Data(contentsOf: module.appendingPathComponent("workbench.json")))
        let commands = try JSONDecoder().decode([TrainerCommandRule].self, from: Data(contentsOf: module.appendingPathComponent("commands.json")))
        let gameModel = TrainerPackModel(workbench: workbench, commands: try TrainerCommandAdmissionTable(packCommands: commands),
                                         services: services, defaults: InMemoryDefaults())
        let windows = TrainerToolWindowStore()
        defer { windows.closeAll() }
        let actions = windows.actions(localization: localization, theme: .standard)
        wait("the fake Save Editor peer became available") { gameModel.hostActionsEnabled }
        let saveEditor = TrainerPackGame.makeManagementCatalog(model: gameModel, localization: localization,
                                                                   toolWindows: actions)?.saveEditor
        precondition(saveEditor?.id == "saveEditor" && saveEditor?.isEnabled == true)
        saveEditor!.perform()
        wait("Dead Cells management callback opened the module editor with the default native option row") {
            guard let window = NSApp.windows.first(where: { $0.title == expectedTitle }),
                  let content = window.contentView else { return false }
            content.layoutSubtreeIfNeeded()
            let text = nativeAccessibilityControls(content).compactMap(\.text)
            return text.contains(expectedTitle) && text.contains("Show the mod selection menu")
                && FileManager.default.fileExists(atPath: marker("queried-options").path)
        }
        windows.closeAll()
        wait("the native settings document was closed without another write") {
            !session.currentStatus.busy && (try? String(contentsOf: marker("closed-options"), encoding: .utf8)) == "1"
        }
        print("Dead Cells management callback: module Save Editor rendered the default dc_options.json option")
        verifyLoadedWorkshop(gameModel, localization: localization, home: home)

        // The real Dead Cells provider separately verifies all six persisted round trips.
        // Mount the same shared editor with representative provider rows and check native fields,
        // localized validation, exactly one staged factor and undo without writing a save.
        try mark("assist-percent")
        func assistWrites() -> Int {
            (try? String(contentsOf: marker("assist-writes"), encoding: .utf8)).flatMap(Int.init) ?? 0
        }
        for language in [TrainerPresentationLanguage.en, .zhCN] {
            localization.language = language
            let assist = TrainerSaveEditorModel(session: session)
            let window = windows.open(id: "deadcells-assist-percent", title: "Assist", localization: localization, theme: .standard) {
                TrainerToolWindowContent(canClose: { !assist.busy }, onClose: assist.close) {
                    TrainerSaveEditorView(model: assist)
                }
            }
            guard let root = window.contentView else { preconditionFailure("missing native Assist content") }
            wait("Assist editor opened") { assist.workspaceID == "options" && !assist.busy && !assist.queryLoading }
            for (domain, initial) in [("assist", "35%"), ("assistCurrent", "85%")] {
                assist.selectDomain(domain)
                wait("Assist domain changed") { !assist.busy && !assist.queryLoading && assist.rows.count == 3
                    && assist.rows.allSatisfy { $0.domain == domain } }
                for (key, english, chinese) in [("trapDamage", "Trap damage", "陷阱伤害"),
                                                ("enemyHealth", "Enemies’ health", "敌人生命"),
                                                ("enemyDamage", "Enemies’ damage", "敌人伤害")] {
                    let title = language == .en ? english : chinese
                    let id = domain + "." + key
                    let row = assist.rows.first { $0.id == id }!
                    func nativeField(_ node: NSView) -> NSTextField? {
                        if let field = node as? NSTextField, field.identifier?.rawValue == title { return field }
                        return node.subviews.lazy.compactMap(nativeField).first
                    }
                    func enter(_ text: String) {
                        guard let field = nativeField(root), window.makeFirstResponder(field),
                              let editor = field.currentEditor() as? NSTextView else { preconditionFailure("missing Assist text editor") }
                        editor.selectAll(nil)
                        editor.insertText(text, replacementRange: editor.selectedRange())
                        precondition(window.makeFirstResponder(nil), "native Assist field did not commit")
                    }
                    wait("Native Assist field displays percentage value: \(id)") {
                        root.layoutSubtreeIfNeeded()
                        return nativeField(root)?.stringValue == initial
                    }
                    let before = assistWrites()
                    enter("1.5×")
                    let legacyError = localization.string("host.percent.legacyFactor", arguments: ["150"])
                    wait("localized legacy-factor field validation") {
                        assist.hasFailedDraft(row) && nativeField(root)?.toolTip == legacyError
                    }
                    precondition(assistWrites() == before)
                    enter("101%")
                    let rangeError = localization.string("host.percent.range", arguments: ["20", "100"])
                    wait("localized range field validation without staging") {
                        assist.hasFailedDraft(row) && nativeField(root)?.toolTip == rangeError
                    }
                    precondition(assistWrites() == before)
                    enter("75%")
                    wait("a valid Assist edit staged exactly once") {
                        !assist.busy && !assist.queryLoading && assistWrites() == before + 1
                            && assist.review.count == 1 && assist.review.actions.first?.id == id && assist.review.actions.first?.after == "75%"
                            && nativeField(root)?.stringValue == "75%"
                    }
                    assist.unstage(id, baseline: row.baselineGeneration)
                    wait("undo restored original Assist value") {
                        !assist.busy && !assist.queryLoading && assist.review.count == 0 && nativeField(root)?.stringValue == initial
                    }
                }
            }
            windows.closeAll()
            wait("closed native Assist workspace") { !session.currentStatus.busy && assist.workspaceID == nil }
            print("Loaded Assist UI: \(language.rawValue), six native fields, validation, staging and undo")
        }
        precondition(assistWrites() == 12)
    }
}
