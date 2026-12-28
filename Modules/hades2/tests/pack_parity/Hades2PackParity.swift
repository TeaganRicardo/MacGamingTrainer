import AppKit
import Foundation
import TrainerCore

/// Actual standalone Hades II Worker, detached. `Hades2PackLiveJourney` mounts it on a scripted game.
@MainActor
enum Hades2PackParity: MountedPackParityOwner {
    static func prepareDefaults(_ defaults: UserDefaults) {
        defaults.set(6,forKey:"shortcut.layoutVersion")
        defaults.set(HotkeyChord(keyCode:7,modifiers:HotkeyChord.commandModifier,keyLabel:"X").payload,
                     forKey:"shortcut.action.invincibility")
        defaults.set(HotkeyChord(keyCode:8,modifiers:HotkeyChord.commandModifier,keyLabel:"C").payload,
                     forKey:"shortcut.action.disableAll")
        defaults.set("untouched",forKey:"unrelated.fixture.key")
    }

    static func run(_ journey: MountedPackParity) throws {
        let context = journey.context("hades2"), model = context.model
        let workbench = model.workbench
        func row(_ id: String) -> GamePackWorkbench.Row {
            guard let row = workbench.rows.first(where: { $0.id == id }) else { journey.fail("missing Hades II row " + id) }
            return row
        }
        func value(_ id: String) -> BackendValue? { model.state?.controls[id]?.value }
        func settled(_ message: String, _ condition: () -> Bool) {
            journey.wait(message) { !context.session.currentStatus.busy && condition() }
        }
        journey.require(workbench.sections.map(\.id) == ["values","common","boons","resources","rooms","management"],
                        "Hades II native section order changed")
        journey.require(!model.connected && value("health") == nil && value("maxHealth") == nil && value("spellCharge") == nil,
                        "detached Hades II invented a numeric reading")
        journey.require(value("gameSpeed")?.number == 1 && value("invincibility") == .bool(false),
                        "actual durable preference was not reported")
        journey.require(journey.defaults.integer(forKey:"hades2.shortcut.layoutVersion") == 9 &&
                        journey.defaults.object(forKey:"shortcut.layoutVersion") == nil &&
                        journey.defaults.object(forKey:"shortcut.action.invincibility") == nil &&
                        journey.defaults.string(forKey:"unrelated.fixture.key") == "untouched" &&
                        model.shortcuts.store.chord(.init(rawValue:"invincibility")) ==
                            HotkeyChord(keyCode:7,modifiers:HotkeyChord.commandModifier,keyLabel:"X") &&
                        model.shortcuts.store.chord(.init(rawValue:"disableAll")) == TrainerHotkeyLayout.disableAllChord,
                        "trusted startup did not preserve historical local shortcut identity")
        let slots: [String?] = ["invincibility","infiniteHealth","infiniteMana","infiniteMoney","infiniteRerolls","forceEnableRerolls",
            "instantCastCooldown","hexAlwaysReady","infiniteAmmo","autoMiniGames","decreaseGameSpeed","increaseGameSpeed","boonRarityEnabled",
            "openSellTraits",nil,nil,"moneyMultiplierEnabled","resourceMultiplierEnabled","generateFlora","generateMining","generateDigging",
            "generateShades","generateFishing","matureGarden","applyWorldExit","applyNextOccurrence","generateChamberFacility",
            "generateChaosGate","spawnOlympian","spawnPickup","spawnSpecial","disableAll"]
        journey.require(workbench.shortcuts?.slots == slots && workbench.shortcuts?.storageVersion == 9 &&
                        model.shortcuts.entries.map { $0.action.rawValue } == slots.compactMap { $0 },
                        "released Hades II shortcut slots changed")
        journey.wait("live-only lock is unavailable") { journey.control("trainer.lock.healthLock")?.enabled == false }
        journey.press("trainer.toggle.invincibility")
        settled("actual durable invincibility preference") { value("invincibility") == .bool(true) }
        journey.require(model.state?.controls["invincibility"]?.active == false && value("health") == nil,
                        "offline intent became a game effect")
        journey.type("112.5", in: "trainer.speed.gameSpeed.field")
        settled("actual precise desired speed receipt") { value("gameSpeed")?.number == 1.125 }
        journey.require(model.state?.controls["gameSpeed"]?.readback?.kind == .setting,
                        "offline coefficient was presented as observed")
        let rarity = row("boonRarityEnabled"), legendary = row("boonForceLegendary")
        journey.require(rarity.options?.map(\.id) == ["boonForceLegendary","boonForceDuo","boonMinimumRarity"] &&
                        model.unavailableReason(legendary) != nil, "native compact rarity options changed")
        journey.press("trainer.toggle.boonRarityEnabled")
        settled("actual rarity intent") { value("boonRarityEnabled") == .bool(true) }
        journey.press("trainer.option.boonForceLegendary")
        settled("actual force Legendary") { value("boonForceLegendary") == .bool(true) }
        journey.pick("Epic", in:"trainer.select.boonMinimumRarity")
        settled("independent rarity picker") { value("boonMinimumRarity") == .string("Epic") }
        journey.require(value("boonForceLegendary") == .bool(true) && value("boonForceDuo") == .bool(false),
                        "rarity selection overwrote a separate option")
        let chances = ["gatheringFlora","gatheringMining","gatheringDigging","gatheringShades","gatheringFishing","chaosGateProbability"]
        for (offset,id) in chances.enumerated() {
            journey.require(value(id) == .null, "native probability sentinel lost: " + id)
            journey.type(String(offset * 10), in:"trainer.percent." + id + ".field")
            settled("independent probability " + id) { value(id)?.number == Double(offset * 10) }
            journey.require(model.pairedIssue(row(id).pairedAction!) != nil, "detached generation became available")
        }
        journey.type("101", in:"trainer.percent.gatheringFlora.field")
        journey.require(value("gatheringFlora")?.number == 0 && !context.session.currentStatus.busy,
                        "invalid probability reached Worker")
        for id in chances {
            model.resetNative(row(id),generation:model.controlGeneration(id))
            settled("native probability restored: " + id) { value(id) == .null }
        }
        journey.press("trainer.toggle.forceEnableRerolls")
        settled("independent force-enable-rerolls intent") { value("forceEnableRerolls") == .bool(true) }
        journey.require(value("infiniteRerolls") == .bool(false) && model.state?.controls["forceEnableRerolls"]?.active == false,
                        "force rerolls changed infinite rerolls or invented a live effect")
        try numeric(journey,model:model,settled:settled)
        let materials = workbench.resourceEditors.first { $0.id == "materials" }!
        journey.require(model.resourceCatalog(materials) == nil && model.resourceReading(materials,item:"MetaCurrency") == nil,
                        "unobserved material has a fabricated directory or count")
        journey.require(workbench.editors.map(\.id) == ["exactBoons","chaosPair","traitManagement"] &&
                        model.state?.choices("currentRunTrait").isEmpty == true && model.unavailableReason(row("acquireExactBoon")) != nil,
                        "unobserved acquisition or effect became writable")
        journey.changeLanguage(.zhCN)
        journey.wait("localized Hades II rarity selector") {
            journey.picked("trainer.select.boonMinimumRarity")?.contains("史诗") == true
        }
        journey.require(journey.localization.string(row("chaosGateProbability").title) != row("chaosGateProbability").title, "localized Chaos Gate title missing")
        journey.changeLanguage(.en)
        var saved: Bool?
        model.saveProfile("Mounted Hades II") { saved = $0 }
        settled("actual profile persisted") { saved == true && model.management.profiles.contains { $0.name == "Mounted Hades II" } }
        model.disableAll()
        settled("offline reset") { value("invincibility") == .bool(false) && value("gameSpeed")?.number == 1 }
        model.loadProfile("Mounted Hades II")
        settled("actual profile replay") { value("invincibility") == .bool(true) && value("gameSpeed")?.number == 1.125 && value("forceEnableRerolls") == .bool(true) }
        // The profile reply proves the values were committed. Before killing
        // the Worker, drain its actual requests and verify the durable bytes.
        // A no-op restart or an in-flight edit cannot satisfy this witness.
        journey.wait("Worker restart admission after committed profile") {
            context.backendRestartAllowed && context.session.hasNothingPending
        }
        let desired = BackendDataLayout.directory(gameID: "hades2", home: journey.home)
            .appendingPathComponent("desired-state.json")
        let bytes = try Data(contentsOf: desired)
        let stored = try JSONSerialization.jsonObject(with: bytes) as! [String: Any]
        journey.require(stored["invincibility"] as? Bool == true &&
                        stored["gameSpeed"] as? Double == 1.125 &&
                        stored["forceEnableRerolls"] as? Bool == true,
                        "profile readback did not match committed Hades II preferences")
        let generation = model.generation, worker = context.session.lifecycleID
        context.restartBackend()
        journey.require(model.generation != generation, "explicit Worker restart was not admitted")
        journey.wait("old Hades II Worker retired and replacement started") {
            context.session.lifecycleID != worker && context.session.isStarted &&
                context.session.currentStatus.backendAvailable
        }
        // Startup's private hello has its own six-second protocol budget.
        // The following native scan may take up to its declared command
        // timeout. The generic 10s UI wait cannot cover this entire exchange
        // on a host with all four mounted pages and Workers.
        let scanTimeout = model.commands.rule(for: "scan")!.timeoutSeconds
        journey.wait("durable preferences after replacement hello and scan", timeout: 6 + scanTimeout) {
            context.session.hasNothingPending && !context.session.currentStatus.busy &&
                context.session.currentStatus.backendProtocolVersion != nil &&
                context.session.lifecycleID != worker && model.generation != generation &&
                value("invincibility") == .bool(true) && value("gameSpeed")?.number == 1.125 &&
                value("forceEnableRerolls") == .bool(true)
        }
        let replacementBytes = try Data(contentsOf: desired)
        journey.require(replacementBytes == bytes,
                        "replacement Worker rewrote committed Hades II preferences")
        try save(journey, model: model)
        // The closed save workspace is released first; until then the page refuses Disable All.
        settled("released save workspace") { model.disableAllIssue == nil }
        model.disableAll()
        settled("final detached reset") { value("invincibility") == .bool(false) && value("gameSpeed")?.number == 1 }
        Hades2PackLiveJourney.checkEditors(journey, model, state: "detached")
        journey.press("trainer.toggle.invincibility")
        settled("nondefault intent before global quit") { value("invincibility") == .bool(true) }
        try Hades2PackLiveJourney.run(journey, signed: context)
    }

    private static func numeric(_ journey: MountedPackParity, model: TrainerPackModel,
                                settled: (String, () -> Bool) -> Void) throws {
        let previous = journey.window.contentView!.frame.size
        journey.window.setContentSize(NSSize(width:760,height:previous.height))
        defer { journey.window.setContentSize(previous) }
        for language in [TrainerPresentationLanguage.en,.zhCN] {
            journey.changeLanguage(language)
            let ids = ["hades2.vital.health","hades2.vital.mana","hades2.vital.armor","hades2.vital.runGold"].enumerated().map {
                journey.localization.string($0.element) + ($0.offset < 2 ? ".current" : "")
            }
            journey.wait("four mounted metrics at 760 points") {
                let fields = ids.compactMap { journey.field($0) }
                guard fields.count == 4 else { return false }
                let frames = fields.map { $0.convert($0.bounds,to:journey.host) }
                return zip(frames,frames.dropFirst()).allSatisfy { abs($0.0.midY - $0.1.midY) < 8 && $0.0.maxX < $0.1.maxX }
            }
        }
        journey.changeLanguage(.en)
        func reading(_ id: String) -> Double? { model.state?.controls[id]?.value?.number }
        // Preserve the original expanded four-column metric geometry and long
        // damage-factor draft, with the actual detached durable setting.
        model.expandedSections.insert("values")
        let metricIDs = ["damageMultiplier","crit","attackSpeed","chargeSpeed","attackRange"].map { "trainer.metric." + $0 }
        journey.type("375",in:metricIDs[0])
        settled("precise initial damage factor") {
            reading("damageMultiplier") == 3.75 && model.state?.controls["damageMultiplierLock"]?.value == .bool(true)
                && model.state?.controls["damageMultiplierLock"]?.active == false
        }
        journey.press("trainer.lock.damageMultiplierLock")
        settled("unlocked damage retains the coefficient") {
            reading("damageMultiplier") == 3.75 && model.state?.controls["damageMultiplierLock"]?.value == .bool(false)
        }
        journey.press("trainer.lock.damageMultiplierLock")
        settled("rearm offline") { model.state?.controls["damageMultiplierLock"]?.value == .bool(true) }
        for language in TrainerPresentationLanguage.allCases {
            journey.changeLanguage(language)
            journey.wait("expanded native metric row") { metricIDs.allSatisfy { journey.field($0) != nil } }
            let damage = journey.field(metricIDs[0])!
            damage.scrollToVisible(damage.bounds)
            func frames() -> [NSRect] {
                journey.host.layoutSubtreeIfNeeded()
                return metricIDs.map { id in let field = journey.field(id)!; return field.convert(field.bounds,to:journey.host) }
            }
            let resting = frames()
            journey.require(resting[0].minX >= -1 && resting[3].maxX <= journey.host.bounds.width + 1 &&
                zip(resting.prefix(4),resting.dropFirst().prefix(3)).allSatisfy { $0.0.maxX <= $0.1.minX + 1 },
                "expanded native four-column row overflowed")
            for text in ["9999.99","10000"] {
                journey.require(journey.window.makeFirstResponder(damage), "damage draft could not focus")
                let draft = damage.currentEditor() as! NSTextView
                draft.insertText(text,replacementRange:NSRange(location:0,length:draft.string.utf16.count))
                journey.require(draft.string == text && ceil((text as NSString).size(withAttributes:[.font:draft.font!]).width) <= draft.visibleRect.width,
                                "wide damage draft clipped at minimum width")
                journey.require(zip(resting,frames()).allSatisfy { abs($0.0.minY-$0.1.minY)<=1 && abs($0.0.height-$0.1.height)<=1 },
                                "wide damage draft displaced a neighboring metric")
                draft.doCommand(by:#selector(NSResponder.cancelOperation(_:)))
                journey.wait("wide damage draft cancelled") { damage.stringValue == "375" && reading("damageMultiplier") == 3.75 }
            }
            journey.type("1.5×",in:metricIDs[0])
            journey.require(reading("damageMultiplier") == 3.75 &&
                journey.field(metricIDs[0])?.toolTip == journey.localization.localized("host.percent.legacyFactor",arguments:["150"]),
                "legacy damage factor ignored its localized numeric correction")
            // Escape returns to the text that the edit began with. Correct the refused text for the next language.
            journey.type("375",in:metricIDs[0])
            journey.wait("corrected damage factor") { damage.stringValue == "375" && damage.toolTip == nil }
        }
        journey.changeLanguage(.en)
        journey.type("100",in:metricIDs[0])
        settled("damage factor restored") { reading("damageMultiplier") == 1 && model.state?.controls["damageMultiplierLock"]?.value == .bool(false) }
        model.expandedSections.remove("values")
        for (id, other) in [("moneyMultiplier","resourceMultiplier"),("resourceMultiplier","moneyMultiplier")] {
            journey.wait("gain preset " + id) { journey.field(id)?.placeholderString == "200" }
            let unchanged = reading(other)
            journey.type("100",in:id)
            settled("gain lower bound") { reading(id) == 1 }
            journey.type("10000",in:id)
            settled("gain upper bound") { reading(id) == 100 }
            journey.type("10000.01",in:id)
            journey.require(reading(id) == 100 && reading(other) == unchanged, "invalid gain or neighboring gain changed")
            journey.type("1.5×",in:id)
            journey.require(reading(id) == 100, "legacy multiplier syntax was accepted")
            journey.type("200",in:id)
            settled("gain restored") { reading(id) == 2 }
        }
        journey.type("800",in:"trainer.speed.gameSpeed.field")
        settled("wide desired speed") { reading("gameSpeed") == 8 }
        func slider(_ view: NSView) -> NSView? {
            if view.identifier?.rawValue == "trainer.speed.gameSpeed.slider" { return view }
            return view.subviews.lazy.compactMap(slider).first
        }
        for language in TrainerPresentationLanguage.allCases {
            journey.changeLanguage(language)
            journey.wait("wide speed slider and field") {
                journey.field("trainer.speed.gameSpeed.field")?.stringValue == "800" && slider(journey.host) != nil &&
                journey.control("trainer.toggle.autoMiniGames")?.frame.isEmpty == false
            }
            let speed = journey.field("trainer.speed.gameSpeed.field")!
            speed.scrollToVisible(speed.bounds)
            func frames() -> [NSRect] {
                journey.host.layoutSubtreeIfNeeded()
                let control = slider(journey.host)!
                return [journey.window.convertToScreen(speed.convert(speed.bounds,to:nil)),
                        journey.window.convertToScreen(control.convert(control.bounds,to:nil)),
                        journey.control("trainer.toggle.autoMiniGames")!.frame]
            }
            let resting = frames(), text = "1000%"
            journey.require(journey.window.makeFirstResponder(speed), "native speed did not focus")
            let draft = speed.currentEditor() as! NSTextView
            draft.insertText(text,replacementRange:NSRange(location:0,length:draft.string.utf16.count))
            journey.require(draft.string == text && reading("gameSpeed") == 8 &&
                ceil((text as NSString).size(withAttributes:[.font:draft.font!]).width) <= draft.visibleRect.width,
                "four-digit local speed draft clipped or dispatched")
            let content = journey.window.convertToScreen(journey.host.convert(journey.host.bounds,to:nil))
            journey.require(zip(resting,frames()).allSatisfy { idle, live in
                !idle.isEmpty && !live.isEmpty && idle.minX >= content.minX - 1 && idle.maxX <= content.maxX + 1 &&
                abs(idle.minX-live.minX)<=1 && abs(idle.minY-live.minY)<=1 && abs(idle.width-live.width)<=1 && abs(idle.height-live.height)<=1
            },"wide speed editing displaced its slider or neighboring feature")
            draft.doCommand(by:#selector(NSResponder.cancelOperation(_:)))
            journey.wait("wide speed draft cancelled") { speed.stringValue == "800" && reading("gameSpeed") == 8 }
        }
        journey.changeLanguage(.en)
        for (text,factor) in [("0",0.0),("1000",10.0)] {
            journey.type(text,in:"trainer.speed.gameSpeed.field")
            settled("exact desired speed endpoint " + text) { reading("gameSpeed") == factor }
        }
        journey.type("２３６％",in:"trainer.speed.gameSpeed.field")
        settled("full-width precise speed") { reading("gameSpeed") == 2.36 }
        journey.type("112.5",in:"trainer.speed.gameSpeed.field")
        settled("precise speed restored") { reading("gameSpeed") == 1.125 }
    }

    private static func save(_ journey: MountedPackParity, model: TrainerPackModel) throws {
        let root = journey.home.appendingPathComponent("Library/Application Support/Supergiant Games/Hades II")
        let source = root.appendingPathComponent("Profile1.sav"), target = root.appendingPathComponent("Profile2.sav")
        let original = try Data(contentsOf:source), before = try Data(contentsOf:target)
        let editor = model.makeSaveEditorModel()
        editor.open(language:.en)
        journey.wait("standalone Hades II save workspace", timeout:20) {
            editor.workspaceID != nil && !editor.busy && !editor.queryLoading && editor.canEditRows
        }
        if editor.source?.relativePath != "Profile1.sav" {
            editor.selectedSourceID = "main/Profile1.sav"
            editor.openSelection()
            journey.wait("actual source") { editor.source?.relativePath == "Profile1.sav" && !editor.busy && !editor.queryLoading }
        }
        editor.selectTarget("main/Profile2.sav",baseline:editor.baselineGeneration)
        journey.wait("actual separate destination") { editor.selectedTargetID == "main/Profile2.sav" && !editor.busy && !editor.queryLoading }
        editor.selectDomain("advanced")
        journey.wait("physical typed table navigation") { !editor.queryLoading && editor.rows.contains { $0.navigation != nil } && editor.canBrowse }
        for name in ["GameState","AdvancedFixture"] {
            journey.wait("physical table " + name) { !editor.queryLoading && editor.rows.contains { $0.name == name && $0.navigation != nil } }
            editor.browse(editor.rows.first { $0.name == name && $0.navigation != nil }!,workspace:editor.workspaceID)
            journey.wait("actual nested breadcrumb " + name) { !editor.queryLoading && editor.breadcrumbs.last?.title == name }
        }
        let members = editor.rows.first { $0.name == "Members" }!
        journey.require(members.value == nil,"query leaked raw typed text")
        editor.detail(members.id,baseline:members.baselineGeneration)
        journey.wait("actual typed table detail") { editor.editingRow?.id == members.id && editor.editingRow?.operations.contains("append") == true }
        let append: [String:Any] = ["key":["luaType":"string","value":"mounted-append"],"value":["luaType":"number","value":7] as [String:Any]]
        editor.stage(members.id,operation:"append",value:append,
                     workspace:editor.workspaceID,baseline:members.baselineGeneration)
        // Apply waits until the detail of a row is closed, as the page closes it.
        journey.wait("accepted append") { !editor.busy && editor.review.count == 1 }
        editor.dismissDetail()
        journey.wait("actual mixed-key append draft") { !editor.busy && editor.review.count == 1 && editor.canApply }
        for language in [TrainerPresentationLanguage.zhCN,.en] {
            editor.setLanguage(language)
            journey.wait("bilingual draft survived") { !editor.busy && !editor.queryLoading && editor.language == language && editor.review.count == 1 }
        }
        editor.browse(editor.breadcrumbs.first!,workspace:editor.workspaceID,baseline:editor.baselineGeneration)
        journey.wait("root breadcrumb restored") { !editor.queryLoading && editor.breadcrumbs.count == 1 }
        editor.selectDomain("resources")
        journey.wait("native resource count") {
            !editor.queryLoading && editor.rows.contains { $0.id == "resource:MetaCurrency" && $0.value?.scalarText == "12" }
        }
        let row = editor.rows.first { $0.id == "resource:MetaCurrency" }!
        editor.stage(row.id,operation:"set",value:123,workspace:editor.workspaceID,baseline:row.baselineGeneration)
        journey.wait("actual validated native draft") { editor.review.count == 2 && editor.canApply }
        editor.apply(baseline:editor.baselineGeneration)
        journey.wait("native verified separate destination",timeout:20) { editor.receipt?.verified == true && !editor.applying && !editor.busy }
        let afterSource = try Data(contentsOf:source), afterTarget = try Data(contentsOf:target)
        journey.require(afterSource == original && afterTarget != before,
                        "native Save apply changed the source or did not change its destination")
        editor.close()
        journey.wait("native workspace closed") { editor.workspaceID == nil && !editor.busy }
    }
}
