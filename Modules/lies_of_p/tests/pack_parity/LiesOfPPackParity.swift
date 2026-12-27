import AppKit
import Foundation
import SwiftUI
import TrainerCore

/// The independently installed LoP Worker owns the actual declared state and
/// Save rules. This mounted journey never starts or attaches the real game.
@MainActor
enum LiesOfPPackParity: MountedPackParityOwner {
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

        journey.require(workbench.sections.map(\.id) == ["values", "common", "combat", "selectedInventory", "acquisition", "attributes", "management"],
                        "Lies of P declared section order changed")
        journey.require(!model.connected && context.canOpenSaveManagementFromHost,
                        "stopped Save management depends on the live game")
        let liveMetrics = ["health", "stamina", "fable", "legion", "durability",
                           "ergo", "level", "nextLevelErgo", "humanity", "humanityLevel",
                           "selectedItemCount", "capturedHumanity", "humanityIncreaseAmount", "capturedWheel", "wheelGrantAmount",
                           "vitality", "vigor", "capacity", "motivity", "technique", "advance"]
        journey.require(liveMetrics.allSatisfy { model.reading($0) == nil },
                        "the detached pack fabricated live player readings")
        for id in ["keepHealth", "keepStamina", "keepFable", "keepLegion", "keepDurability", "preventDamage",
                   "keepConsumables", "keepPulseCells", "visualConcealment", "retainDeathErgo", "oneHitOrdinary", "lightDash",
                   "preventEnvironmentalBuildup", "holdConsumableBuffs", "ordinaryStagger", "keepReinforcementMaterials", "keepSpecialGrindstone"] {
            journey.require(value(id) == .bool(false) && model.state?.controls[id]?.active == false &&
                            model.unavailableReason(row(id)) != nil,
                            "unqualified native capability became active or available: " + id)
        }
        journey.require(value("gameSpeed")?.number == 1 && model.state?.controls["gameSpeed"]?.readback?.value == nil &&
                        model.unavailableReason(row("gameSpeed")) != nil, "detached speed appeared confirmed")
        for id in ["ergoGainMultiplier", "damageMultiplier", "defenseMultiplier",
                   "movementSpeedMultiplier", "attackSpeedMultiplier", "perfectGuardMultiplier", "enemyAnimationMultiplier"] {
            let card = metric(id)
            journey.require(card.style == .percent && card.resetTitle == "liesOfP.stat.resetMultiplier" &&
                            value(id)?.number == 1 && model.state?.controls[id]?.readback?.value == nil &&
                            model.unavailableReason(card) != nil,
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
        let slots: [String?] = ["keepHealth", "keepStamina", "keepFable", "keepLegion", "keepDurability",
                                "refill", "preventDamage", "decreaseGameSpeed", "increaseGameSpeed", "disableAll",
                                "keepConsumables", "keepPulseCells"]
        journey.require(workbench.shortcuts?.slots == slots &&
                        model.shortcuts.entries.map { $0.action.rawValue } == slots.compactMap { $0 },
                        "declared shortcut identity or slot order changed")

        // Exercise actual mounted bilingual catalog. Health debit and the
        // distinct pre-reaction invulnerability both remain unavailable here; the
        // detached one-shot is refused, as are unqualified event settings.
        guard let search = context.resolvedWorkbenchSearch(localization: journey.localization) else {
            journey.fail("no Lies of P Workbench catalog")
        }
        let expectedTitles: [(TrainerPresentationLanguage, [(String, String)])] = [
            (.en, [("keepHealth", "Keep Health"), ("preventDamage", "Invincibility"), ("refill", "Restore All Now"),
                   ("keepDurability", "Weapon Durability Protection"), ("keepConsumables", "Keep Consumables"),
                   ("keepPulseCells", "Keep Pulse Cells"), ("ergoGainMultiplier", "Ergo Gain Multiplier"),
                   ("damageMultiplier", "Damage Multiplier"), ("defenseMultiplier", "Defense Multiplier"),
                   ("movementSpeedMultiplier", "Move Speed Multiplier"), ("attackSpeedMultiplier", "Attack Speed Multiplier"),
                   ("perfectGuardMultiplier", "Perfect Guard Window Multiplier"), ("removeWeightPenalty", "Remove Weight Penalty"),
                   ("visualConcealment", "Visual Concealment (Unalerted Enemies)"), ("retainDeathErgo", "Retain Ergo on Death"),
                   ("oneHitOrdinary", "One-Hit Defeat (Ordinary Enemies)"), ("lightDash", "Light Dodge"),
                   ("preventEnvironmentalBuildup", "Environmental Buildup Protection"), ("holdConsumableBuffs", "Freeze Certain Consumable Buff Timers"),
                   ("ordinaryStagger", "Increase Stagger Buildup (Ordinary Enemies)"), ("enemyAnimationMultiplier", "Ordinary Enemy Animation Speed"),
                   ("keepReinforcementMaterials","Keep Blade Reinforcement Materials"),
                   ("keepSpecialGrindstone","Keep Special Grindstone Charges"),
                   ("querySelectedItem", "Read Selected Item"), ("selectedItemCount", "Selected Item Count"),
                   ("humanityIncreaseAmount","Humanity Increase"), ("wheelGrantAmount","Sawtoothed Wheel Increase"),
                   ("increaseHumanity","Increase Humanity"),("grantWheel","Increase Sawtoothed Wheel Count")]),
            (.zhCN, [("keepHealth", "生命不减"), ("preventDamage", "无敌模式"), ("refill", "立即恢复全部"),
                     ("keepDurability", "武器耐久保护"), ("keepConsumables", "消耗品不减"), ("keepPulseCells", "脉冲电池不减"),
                     ("ergoGainMultiplier", "自我素获取倍率"), ("damageMultiplier", "伤害倍率"), ("defenseMultiplier", "防御倍率"),
                     ("movementSpeedMultiplier", "移动速度倍率"), ("attackSpeedMultiplier", "攻击速度倍率"),
                     ("perfectGuardMultiplier", "完美格挡判定窗口倍率"), ("removeWeightPenalty", "消除负重惩罚"),
                     ("visualConcealment", "视觉隐蔽（未警觉敌人）"), ("retainDeathErgo", "死亡保留自我素"),
                     ("oneHitOrdinary", "普通敌人一击击败"), ("lightDash", "轻负重闪避"),
                     ("preventEnvironmentalBuildup", "环境异常防护"), ("holdConsumableBuffs", "冻结特定消耗品增益时长"),
                     ("ordinaryStagger", "增强普通敌人失衡累积"), ("enemyAnimationMultiplier", "普通敌人动画速度"),
                     ("keepReinforcementMaterials","刀刃强化材料不减"),
                     ("keepSpecialGrindstone","特殊研磨石使用次数不减"),
                     ("querySelectedItem", "读取选中物品"), ("selectedItemCount", "选中物品数量"),
                     ("humanityIncreaseAmount","人性增加量"), ("wheelGrantAmount","锯齿形车轮增加量"),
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
        guard let refill = search.search("", journey.localization).first(where: { $0.id == "control.refill" }) else {
            journey.fail("missing game-owned refill destination")
        }
        search.reveal(refill, navigate: { _ in })
        journey.wait("actual detached refill control") { journey.control("trainer.action.refill")?.enabled == false }
        journey.require(model.state?.controls["refill"]?.binding == nil && model.unavailableReason(row("refill")) != nil,
                        "detached one-shot owns a player")
        var rejected = false, receipt: Bool?
        model.performShortcut("refill", play: { if case .rejected = $0 { rejected = true } },
                              receipt: { receipt = $0 })
        journey.wait("detached refill refusal, no success sound") { receipt == false && rejected && !context.session.currentStatus.busy }
        journey.require(!model.connected && model.reading("health") == nil,
                        "refusing a one-shot created a live reading")

        // One game-specific mounted Save exercise; deeper format, bounds,
        // rollback and lost outcomes belong to the existing Save codec suite.
        try save(journey, context: context, model: model)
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
