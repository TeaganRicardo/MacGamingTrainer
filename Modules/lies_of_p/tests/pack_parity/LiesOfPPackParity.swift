import AppKit
import Foundation
import SwiftUI
import TrainerCore

/// The independently installed LoP Worker owns the actual declared state and
/// Save rules. This mounted journey never starts or attaches the real game.
@MainActor
enum LiesOfPPackParity: MountedPackParityOwner {
    static func prepareDefaults(_ defaults: UserDefaults) {
        defaults.set(1, forKey: "lies_of_p.shortcut.layoutVersion")
        defaults.set(["keyCode": 40, "modifiers": 6144, "keyLabel": "K"], forKey: "lies_of_p.shortcut.keepHealth")
        defaults.set(["keyCode": 38, "modifiers": 6144, "keyLabel": "J"], forKey: "lies_of_p.shortcut.refill")
    }

    static func run(_ journey: MountedPackParity) throws {
        let context = journey.context("lies_of_p"), model = context.model
        let workbench = model.workbench
        func row(_ id: String) -> GamePackWorkbench.Row {
            guard let row = workbench.rows.first(where: { $0.id == id }) else {
                journey.fail("missing Lies of P row " + id)
            }
            return row
        }
        func metric(_ id: String) -> GamePackWorkbench.Metric {
            for section in workbench.sections {
                for group in section.groups {
                    if case .metrics(let metrics, _, _) = group,
                       let metric = metrics.first(where: { $0.id == id }) { return metric }
                }
            }
            journey.fail("missing Lies of P metric " + id)
        }
        func value(_ id: String) -> BackendValue? { model.state?.controls[id]?.value }
        func settled() -> Bool { !context.session.currentStatus.busy }

        journey.require(workbench.sections.map(\.id) == ["values", "common", "combat", "selectedInventory", "progression", "management"],
                        "Lies of P declared section order changed")
        journey.require(!model.connected && context.canOpenSaveManagementFromHost,
                        "stopped Save management depends on the live game")
        let liveMetrics = ["health", "stamina", "fable", "legion", "durability",
                           "ergo", "level", "nextLevelErgo", "humanity", "humanityLevel",
                           "selectedItemCount", "humanityIncreaseAmount", "wheelGrantAmount",
                           "vitality", "vigor", "capacity", "motivity", "technique", "advance"]
        journey.require(liveMetrics.allSatisfy { model.reading($0) == nil },
                        "the detached pack fabricated live player readings")
        for id in ["keepHealth", "keepStamina", "keepFable", "keepLegion", "keepDurability", "preventDamage",
                   "keepConsumables", "keepPulseCells", "visualConcealment", "retainDeathErgo", "oneHitOrdinary", "lightDash",
                   "preventEnvironmentalBuildup", "holdConsumableBuffs", "ordinaryStagger", "keepReinforcementMaterials", "keepSpecialGrindstone"] {
            journey.require(value(id) == .bool(false) && model.state?.controls[id]?.active == false &&
                            model.unavailableReason(row(id)) == nil,
                            "detached durable setting is disabled or fabricated native activity: " + id)
        }
        journey.require(value("gameSpeed")?.number == 1 && model.state?.controls["gameSpeed"]?.readback?.value == nil &&
                        model.unavailableReason(row("gameSpeed")) == nil, "detached speed appeared confirmed or blocked durable intent")
        for id in ["ergoGainMultiplier", "damageMultiplier", "defenseMultiplier",
                   "movementSpeedMultiplier", "attackSpeedMultiplier", "perfectGuardMultiplier", "enemyAnimationMultiplier"] {
            let card = metric(id)
            journey.require(card.style == .percent && card.resetTitle == "liesOfP.stat.resetMultiplier" &&
                            value(id)?.number == 1 && model.state?.controls[id]?.readback?.value == nil &&
                            model.unavailableReason(card) == nil,
                            "the detached desired setting became a confirmed native coefficient: " + id)
        }
        journey.require(model.state?.controls["consumables"] == nil && model.state?.controls["pulseCells"] == nil &&
                        model.state?.controls["specialGrindstoneCharges"] == nil,
                        "a cost policy fabricated a live item quantity or charge gauge")
        journey.require(value("removeWeightPenalty") == .bool(false) && model.state?.controls["removeWeightPenalty"]?.active == nil &&
                        model.state?.controls["removeWeightPenalty"]?.binding == nil && model.unavailableReason(row("removeWeightPenalty")) != nil,
                        "a detached stateful weight policy fabricated an owner or affected row")
        journey.require(model.unavailableReason(row("querySelectedItem")) != nil &&
                        model.state?.controls["querySelectedItem"]?.binding == nil &&
                        model.state?.controls["selectedItemCount"]?.binding == nil,
                        "detached selected inventory fabricated an owner or capture")
        for id in ["queryHumanity","increaseHumanity","queryWheel","grantWheel"] {
            journey.require(model.unavailableReason(row(id)) != nil && model.state?.controls[id]?.binding == nil,
                            "detached acquisition fabricated a capture or confirm binding: " + id)
        }
        for id in ["increaseHumanity","grantWheel"] {
            journey.require(row(id).confirmation != nil && row(id).inputs.isEmpty && !row(id).shortcut,
                            "acquisition bypassed ordinary Core confirmation: " + id)
        }
        let slots: [String?] = ["preventDamage", "keepHealth", "keepStamina", "keepFable", "keepLegion", "keepDurability", "keepPulseCells", "keepConsumables", "retainDeathErgo", "oneHitOrdinary", "ordinaryStagger", "removeWeightPenalty", "lightDash", "visualConcealment", "preventEnvironmentalBuildup", "holdConsumableBuffs", "keepReinforcementMaterials", "keepSpecialGrindstone", "decreaseGameSpeed", "increaseGameSpeed", "disableAll"]
        journey.require(workbench.shortcuts?.storageVersion == 2 && workbench.shortcuts?.slots == slots &&
                        model.shortcuts.entries.map { $0.action.rawValue } == slots.compactMap { $0 },
                        "declared shortcut identity or slot order changed")
        journey.require(workbench.shortcuts?.retired == ["refill"] && !workbench.rows.contains { $0.id == "refill" },
                        "retired Restore All remains exposed")
        journey.require(journey.defaults.integer(forKey: "lies_of_p.shortcut.layoutVersion") == 2 &&
                        journey.defaults.object(forKey: "lies_of_p.shortcut.refill") == nil &&
                        model.shortcuts.store.chord(.init(rawValue: "keepHealth")).keyLabel == "K",
                        "shortcut migration lost a custom binding or retained Restore All")
        let common = workbench.sections.first { $0.id == "common" }!
        if case .rows(let rows) = common.groups[0] {
            journey.require(rows.count == 9 && rows.allSatisfy { $0.kind == .toggle && $0.shortcut },
                            "Common Controls must contain only ordered toggle features")
        } else { journey.fail("Common Controls lost the shared grouped rows") }
        for id in ["setSelectedItemCount", "stageHumanityIncrease", "stageWheelGrant"] {
            journey.require(row(id).inputs.count == 1 && row(id).retainsSelection &&
                            model.unavailableReason(row(id)) != nil,
                            "detached numeric action was not mounted safely: " + id)
        }

        journey.require(metric("health").feature == "keepHealth" && row("keepHealth").action.live.command == "set_feature",
                        "the health card and Common row lost their shared feature")
        journey.require(TrainerHotkeyLayout.sameKeys(model.shortcuts.store.chord(.init(rawValue: "preventDamage")),
                                                    HotkeyChord.controlOptionDigit(1)!),
                        "the first visible Invincibility row is not the fresh first shortcut")
        journey.require(!model.shortcuts.entries.contains {
            TrainerHotkeyLayout.sameKeys(model.shortcuts.store.chord($0.action),
                                        HotkeyChord(keyCode: 38, modifiers: 6144, keyLabel: "J"))
        }, "a retired Restore All override was assigned to another feature")
        journey.press("trainer.lock.keepHealth")
        journey.wait("health card saves the shared life policy") {
            value("keepHealth") == .bool(true) && settled()
        }
        journey.require(model.state?.controls["keepHealth"]?.active == false && model.reading("health") == nil,
                        "the detached health card fabricated a live reading")
        journey.press("trainer.toggle.keepHealth")
        journey.wait("Common row resets the same life policy") { value("keepHealth") == .bool(false) && settled() }

        // The actual installed Worker accepts detached shortcut intent, never
        // claiming a live effect. Stateful and one-shot controls remain blocked.
        var feedback: TrainerHotkeyFeedback?
        model.performShortcut("preventDamage", play: { feedback = $0 })
        journey.wait("first-slot Invincibility shortcut saves intent") {
            value("preventDamage") == .bool(true) && feedback == .deferred && settled()
        }
        journey.require(model.state?.controls["preventDamage"]?.active == false,
                        "detached Invincibility shortcut fabricated a live effect")
        model.performShortcut("preventDamage", play: { feedback = $0 })
        journey.wait("first-slot Invincibility shortcut clears intent") {
            value("preventDamage") == .bool(false) && feedback == .disabled && settled()
        }
        model.performShortcut("keepHealth", play: { feedback = $0 })
        journey.wait("detached Infinite Life shortcut intent") {
            value("keepHealth") == .bool(true) && feedback == .deferred && settled()
        }
        journey.require(model.state?.controls["keepHealth"]?.active == false && model.reading("health") == nil,
                        "detached shortcut fabricated an active health effect")
        model.performShortcut("keepHealth", play: { feedback = $0 })
        journey.wait("restore detached Infinite Life intent") {
            value("keepHealth") == .bool(false) && feedback == .disabled && settled()
        }

        // Exercise the actual mounted bilingual catalog.
        guard let search = context.resolvedWorkbenchSearch(localization: journey.localization) else {
            journey.fail("no Lies of P Workbench catalog")
        }
        let expectedTitles: [(TrainerPresentationLanguage, [(String, String)])] = [
            (.en, [("keepHealth", "Infinite Life"), ("preventDamage", "Invincibility"),
                   ("keepDurability", "Infinite Durability"), ("keepConsumables", "Keep Consumables"),
                   ("keepPulseCells", "Infinite Pulse Cells"), ("ergoGainMultiplier", "Ergo Gain Multiplier"),
                   ("damageMultiplier", "Damage Multiplier"), ("defenseMultiplier", "Defense Multiplier"),
                   ("movementSpeedMultiplier", "Move Speed"), ("attackSpeedMultiplier", "Attack Speed"),
                   ("perfectGuardMultiplier", "Perfect Guard Window"), ("removeWeightPenalty", "Remove Weight Penalty"),
                   ("visualConcealment", "Visual Stealth"), ("retainDeathErgo", "Keep Ergo on Death"),
                   ("oneHitOrdinary", "One-Hit Kill"), ("lightDash", "Light Dodge"),
                   ("preventEnvironmentalBuildup", "Environmental Buildup Protection"), ("holdConsumableBuffs", "Buff Duration Lock"),
                   ("ordinaryStagger", "One-Hit Stagger"), ("enemyAnimationMultiplier", "Enemy Animation Speed"),
                   ("keepReinforcementMaterials","Keep Upgrade Materials"),
                   ("keepSpecialGrindstone","Infinite Grindstone Uses"),
                   ("querySelectedItem", "Selected Item"), ("setSelectedItemCount", "Selected Item Count"),
                   ("stageHumanityIncrease","Humanity Increase"), ("stageWheelGrant","Sawtoothed Wheel Increase"),
                   ("increaseHumanity","Increase Humanity"),("grantWheel","Increase Sawtoothed Wheel Count")]),
            (.zhCN, [("keepHealth", "无限生命"), ("preventDamage", "无敌模式"),
                     ("keepDurability", "无限耐久"), ("keepConsumables", "消耗品不减"), ("keepPulseCells", "无限脉冲电池"),
                     ("ergoGainMultiplier", "自我素获取倍率"), ("damageMultiplier", "伤害倍率"), ("defenseMultiplier", "防御倍率"),
                     ("movementSpeedMultiplier", "移动速度"), ("attackSpeedMultiplier", "攻击速度"),
                     ("perfectGuardMultiplier", "完美格挡窗口"), ("removeWeightPenalty", "消除负重惩罚"),
                     ("visualConcealment", "视觉隐身"), ("retainDeathErgo", "死亡不掉自我素"),
                     ("oneHitOrdinary", "一击必杀"), ("lightDash", "轻负重闪避"),
                     ("preventEnvironmentalBuildup", "环境异常防护"), ("holdConsumableBuffs", "增益时长锁定"),
                     ("ordinaryStagger", "一击破防"), ("enemyAnimationMultiplier", "敌人动画速度"),
                     ("keepReinforcementMaterials","强化材料不减"),
                     ("keepSpecialGrindstone","无限研磨石"),
                     ("querySelectedItem", "选中物品"), ("setSelectedItemCount", "选中物品数量"),
                     ("stageHumanityIncrease","人性增加量"), ("stageWheelGrant","锯齿形车轮增加量"),
                     ("increaseHumanity","增加人性"),("grantWheel","增加锯齿形车轮数量")])
        ]
        for (language, titles) in expectedTitles {
            journey.changeLanguage(language)
            let entries = search.search("", journey.localization)
            for (id, title) in titles {
                let matches = entries.filter { $0.id == "control." + id }
                journey.require(matches.count == 1 && matches[0].title == title && matches[0].canNavigate,
                                "wrong localized mounted action: " + id)
            }
        }
        journey.changeLanguage(.en)
        guard let factor = search.search("", journey.localization).first(where: { $0.id == "control.damageMultiplier" }) else {
            journey.fail("missing multiplier search destination")
        }
        model.expandedSections.remove("values")
        search.reveal(factor, navigate: { _ in })
        journey.require(model.expandedSections.contains("values"), "search did not reveal collapsed values")
        model.expandedSections.remove("values")
        journey.require(!search.search("", journey.localization).contains { $0.id == "control.refill" },
                        "retired Restore All remains searchable")
        try previews(journey, context: context, model: model)

        // One game-specific mounted Save exercise; deeper format, bounds,
        // rollback and lost outcomes belong to the existing Save codec suite.
        try save(journey, context: context, model: model)
    }

    /// Render the actual shared native page, with the verified installed Pack
    /// and its actual stopped Worker state. Optional output is local QA only.
    private static func previews(_ journey: MountedPackParity, context: TrainerGameContext<TrainerPackGame>, model: TrainerPackModel) throws {
        guard let output = ProcessInfo.processInfo.environment["MGT_LOP_PREVIEW_OUTPUT"] else { return }
        let directory = URL(fileURLWithPath: output)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        _ = model.shortcuts.store.reset() // in-memory fixture only; migration was asserted above
        for language in [TrainerPresentationLanguage.en, .zhCN] {
            journey.changeLanguage(language)
            for width in [704.0, 843.0] {
                model.expandedSections.insert("values")
                let management = TrainerManagementGroupSource(changes: context.objectWillChange) {
                    context.managementGroups(localization: journey.localization)
                }
                let view = TrainerPackView(model: model)
                    .environment(\.trainerManagementGroups, management)
                    .frame(width: width).padding(28).background(TrainerTheme.standard.background)
                    .trainerTheme(.standard).environmentObject(journey.localization)
                let host = NSHostingView(rootView: view)
                host.appearance = NSAppearance(named: .darkAqua)
                host.frame = NSRect(x: 0, y: 0, width: width + 56, height: 5000)
                let window = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.contentView = host
                window.setFrameOrigin(NSPoint(x: -12000, y: -12000))
                window.orderBack(nil)
                for _ in 0..<15 { host.layoutSubtreeIfNeeded(); RunLoop.current.run(until: Date().addingTimeInterval(0.02)) }
                let height = host.fittingSize.height
                journey.require(height > 1000 && height < 5000, "native full-page layout has an invalid height")
                host.setFrameSize(NSSize(width: width + 56, height: height))
                host.layoutSubtreeIfNeeded()
                guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { journey.fail("native preview bitmap missing") }
                host.cacheDisplay(in: host.bounds, to: bitmap)
                guard let png = bitmap.representation(using: .png, properties: [:]) else { journey.fail("native preview encoding failed") }
                try png.write(to: directory.appendingPathComponent("lop-\(language.rawValue)-\(Int(width)).png"))
                window.contentView = nil
                window.close()
            }
        }
        model.expandedSections.remove("values")
        journey.changeLanguage(.en)
    }

    private static func save(_ journey: MountedPackParity, context: TrainerGameContext<TrainerPackGame>,
                             model: TrainerPackModel) throws {
        let root = journey.home.appendingPathComponent("Library/Application Support/Neowiz/LiesofP/Saved/SaveGames/10001")
        let sourceURL = root.appendingPathComponent("SaveData-1_Character_1.sav")
        let siblingURL = root.appendingPathComponent("SaveData-1_Character_2.sav")
        let original = try Data(contentsOf: sourceURL), sibling = try Data(contentsOf: siblingURL)
        let editor = model.makeSaveEditorModel()
        let icons = (model.workbench.management?.saveEditor?.icons ?? [:]).mapValues { TrainerSemanticIcon.declared($0) }
        let window = context.toolWindows.open(id: "lies-of-p-pack-save", title: journey.localization.string("host.saveEditor.title"),
                                              localization: journey.localization, theme: .standard) {
            editor.windowContent(domainIcons: icons)
        }
        journey.require(window.contentView != nil, "mounted production Save window is missing")
        journey.wait("actual independent Save inventory", timeout: 20) {
            !editor.busy && editor.sources.count == 2
        }
        let paths = ["10001/SaveData-1_Character_1.sav", "10001/SaveData-1_Character_2.sav"]
        journey.require(Set(editor.sources.map(\.relativePath)) == Set(paths) && editor.workspaceID == nil &&
                        editor.selectedSourceID.isEmpty, "rotation/account file was silently selected or admitted")
        let member = "local/" + paths[0]
        editor.selectedSourceID = member
        journey.wait("chosen physical member opens", timeout: 20) {
            editor.source?.relativePath == paths[0] && editor.workspaceID != nil && !editor.busy && !editor.queryLoading
        }
        journey.require(editor.domains.map(\.id) == ["progression", "inventory", "weapons"],
                        "known stock Save domains not declared by Worker")
        editor.selectTarget(member, baseline: editor.baselineGeneration)
        journey.wait("exact same physical target selected") { editor.selectedTargetID == member && !editor.busy }
        editor.selectDomain("inventory")
        journey.wait("actual stock bilingual singleton admission") {
            editor.selectedDomainID == "inventory" && !editor.queryLoading &&
                editor.rows.contains { $0.id.hasPrefix("item:0:") && $0.name == "Sawtoothed Wheel" &&
                    $0.displayValue == "1" && $0.editable }
        }
        journey.changeLanguage(.zhCN)
        editor.setLanguage(.zhCN)
        journey.wait("same item Chinese display") {
            !editor.queryLoading && editor.rows.contains { $0.id.hasPrefix("item:0:") &&
                $0.name == "锯齿形车轮" && $0.englishName == "Sawtoothed Wheel" }
        }
        guard let stack = editor.rows.first(where: { $0.id.hasPrefix("item:0:") }) else {
            journey.fail("exact stock stack row absent")
        }
        journey.require(stack.constraints?.min == 1 && stack.constraints?.max == 30,
                        "mounted quantity bounds differ from stock item role")
        var staged: Bool?
        editor.stage(stack.id, operation: "set", value: 2, workspace: editor.workspaceID,
                     baseline: stack.baselineGeneration, accepted: { staged = $0 })
        journey.wait("actual stopped singleton preview") { staged == true && editor.review.count == 1 && editor.canApply }
        let previewBytes = try Data(contentsOf: sourceURL)
        journey.require(previewBytes == original, "mounted preview touched the physical save")
        editor.apply(baseline: editor.baselineGeneration)
        journey.wait("actual verified stopped-only physical edit", timeout: 20) {
            editor.receipt?.verified == true && !editor.busy && !editor.queryLoading
        }
        journey.require(editor.receipt?.hot == false && editor.receipt?.runtimeReloaded == false &&
                        editor.receipt?.target.id == member && editor.receipt?.previousSnapshotId != nil,
                        "Save receipt overstated live reload or omitted the whole-group checkpoint")
        let siblingAfter = try Data(contentsOf: siblingURL)
        journey.require(siblingAfter == sibling, "the other rotating physical member changed")
        journey.wait("confirmed quantity after independent Worker reopen") {
            editor.rows.contains { $0.id == stack.id && $0.displayValue == "2" && $0.editable }
        }
        journey.wait("Save workspace idle") { !editor.busy }
        window.performClose(nil)
        journey.wait("real Save workspace retired") {
            editor.workspaceID == nil && !window.isVisible && !context.session.currentStatus.busy
        }
        journey.changeLanguage(.en)
    }
}
