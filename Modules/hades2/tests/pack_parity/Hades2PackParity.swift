import AppKit
import Foundation
import TrainerCore

/// Actual standalone Hades II Worker; no live game is invented.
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
        journey.require(value("gatheringFlora") == .null, "native gathering sentinel was lost")
        journey.type("0", in:"trainer.percent.gatheringFlora.field")
        settled("explicit zero probability") { value("gatheringFlora")?.number == 0 }
        model.resetNative(row("gatheringFlora"),generation:model.controlGeneration("gatheringFlora"))
        settled("native probability restored") { value("gatheringFlora") == .null }
        journey.require(model.pairedIssue(row("gatheringFlora").pairedAction!) != nil, "gathering generated without a scope")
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
        journey.changeLanguage(.en)
        var saved: Bool?
        model.saveProfile("Mounted Hades II") { saved = $0 }
        settled("actual profile persisted") { saved == true && model.management.profiles.contains { $0.name == "Mounted Hades II" } }
        model.disableAll()
        settled("offline reset") { value("invincibility") == .bool(false) && value("gameSpeed")?.number == 1 }
        model.loadProfile("Mounted Hades II")
        settled("actual profile replay") { value("invincibility") == .bool(true) && value("gameSpeed")?.number == 1.125 }
        let generation = model.generation
        context.restartBackend()
        settled("durable preferences after Worker replacement") {
            model.generation != generation && value("invincibility") == .bool(true) && value("gameSpeed")?.number == 1.125
        }
        try save(journey, model: model)
        model.disableAll()
        settled("final detached reset") { value("invincibility") == .bool(false) && value("gameSpeed")?.number == 1 }
        journey.press("trainer.toggle.invincibility")
        settled("nondefault intent before global quit") { value("invincibility") == .bool(true) }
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
        editor.browse(editor.rows.first { $0.navigation != nil }!,workspace:editor.workspaceID)
        journey.wait("actual nested table breadcrumb") { !editor.queryLoading && editor.breadcrumbs.count > 1 }
        editor.browse(editor.breadcrumbs.first!,workspace:editor.workspaceID,baseline:editor.baselineGeneration)
        journey.wait("root breadcrumb restored") { !editor.queryLoading && editor.breadcrumbs.count == 1 }
        editor.selectDomain("resources")
        journey.wait("native resource count") {
            !editor.queryLoading && editor.rows.contains { $0.id == "resource:MetaCurrency" && $0.value?.scalarText == "12" }
        }
        let row = editor.rows.first { $0.id == "resource:MetaCurrency" }!
        editor.stage(row.id,operation:"set",value:123,workspace:editor.workspaceID,baseline:row.baselineGeneration)
        journey.wait("actual validated native draft") { editor.review.count == 1 && editor.canApply }
        editor.apply(baseline:editor.baselineGeneration)
        journey.wait("native verified separate destination",timeout:20) { editor.receipt?.verified == true && !editor.applying && !editor.busy }
        let afterSource = try Data(contentsOf:source), afterTarget = try Data(contentsOf:target)
        journey.require(afterSource == original && afterTarget != before,
                        "native Save apply changed the source or did not change its destination")
        editor.close()
        journey.wait("native workspace closed") { editor.workspaceID == nil && !editor.busy }
    }
}
