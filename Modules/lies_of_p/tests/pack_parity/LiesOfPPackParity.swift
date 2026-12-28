import AppKit
import CryptoKit
import Foundation
import SwiftUI
import TrainerCore

/// The independently installed LoP Worker owns the actual declared state and
/// Save rules. This mounted journey never starts or attaches the real game.
@MainActor
enum LiesOfPPackParity: MountedPackParityOwner {
    static func prepareDefaults(_ defaults: UserDefaults) {
        let custom = HotkeyChord(keyCode: 7, modifiers: HotkeyChord.commandModifier, keyLabel: "X")
        defaults.set(1, forKey: "lies_of_p.shortcut.layoutVersion")
        defaults.set(custom.payload, forKey: "lies_of_p.shortcut.keepHealth")
        defaults.set(custom.payload, forKey: "lies_of_p.shortcut.refill")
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

        journey.require(workbench.sections.map(\.id) == ["values", "common", "combat", "selectedInventory", "management"],
                        "Lies of P declared section order changed")
        journey.require(!model.connected && context.canOpenSaveManagementFromHost,
                        "stopped Save management depends on the live game")
        let liveMetrics = ["health", "stamina", "fable", "legion", "durability",
                           "ergo", "level", "nextLevelErgo", "humanity", "humanityLevel",
                           "vitality", "vigor", "capacity", "motivity", "technique", "advance"]
        journey.require(liveMetrics.allSatisfy { model.reading($0) == nil },
                        "the detached pack fabricated live player readings")
        for id in ["keepHealth", "keepStamina", "keepFable", "keepLegion", "keepDurability", "preventDamage",
                   "keepConsumables", "keepPulseCells", "visualConcealment", "retainDeathErgo", "oneHitOrdinary", "lightDash",
                   "preventEnvironmentalBuildup", "holdConsumableBuffs", "ordinaryStagger", "keepReinforcementMaterials", "keepSpecialGrindstone", "dropRate100", "flight"] {
            journey.require(value(id) == .bool(false) && model.state?.controls[id]?.active == false &&
                            model.unavailableReason(row(id)) == nil,
                            "detached preference unavailable or reported active: " + id)
        }
        journey.require(value("gameSpeed")?.number == 1 && model.state?.controls["gameSpeed"]?.readback?.value == nil &&
                        model.unavailableReason(row("gameSpeed")) == nil, "detached speed unavailable or falsely confirmed")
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
                        model.state?.controls["setSelectedItemCount"]?.binding == nil,
                        "detached selected inventory fabricated an owner or capture")
        for id in ["queryHumanity", "increaseHumanity"] {
            journey.require(model.unavailableReason(row(id)) != nil && model.state?.controls[id]?.binding == nil,
                            "detached acquisition fabricated a capture or confirm binding: " + id)
        }
        let confirm = row("increaseHumanity")
        journey.require(confirm.confirmation != nil && confirm.inputs.isEmpty && !confirm.shortcut &&
                        row("queryHumanity").inputs.count == 1 && row("setSelectedItemCount").inputs.count == 1,
                        "item quantity and Humanity preview must use Core inputs with a separate confirmed increase")
        let retired = ["refill", "queryWheel", "capturedWheel", "wheelGrantAmount", "grantWheel"]
        journey.require(!workbench.rows.contains { retired.contains($0.id) } &&
                        retired.allSatisfy { model.state?.controls[$0] == nil },
                        "retired prototype controls reappeared")
        journey.require(model.unavailableReason(row("criticalRate")) == nil &&
                        value("criticalRate")?.number == nil, "detached critical chance default was presented as a number")
        let slots: [String?] = ["preventDamage", "keepHealth", "keepStamina", "keepFable", "keepLegion",
                                "keepPulseCells", "keepDurability", "keepConsumables", "oneHitOrdinary", "ordinaryStagger",
                                "decreaseGameSpeed", "increaseGameSpeed", "removeWeightPenalty", "lightDash",
                                "visualConcealment", "preventEnvironmentalBuildup", "flight", "dropRate100",
                                "retainDeathErgo", "holdConsumableBuffs", "keepSpecialGrindstone",
                                "keepReinforcementMaterials", "querySelectedItem", "disableAll"]
        journey.require(workbench.shortcuts?.slots == slots &&
                        model.shortcuts.entries.map { $0.action.rawValue } == slots.compactMap { $0 },
                        "declared shortcut identity or slot order changed")

        let healthKey = TrainerPackShortcut(rawValue: "keepHealth")
        let custom = HotkeyChord(keyCode: 7, modifiers: HotkeyChord.commandModifier, keyLabel: "X")
        journey.require(journey.defaults.integer(forKey: "lies_of_p.shortcut.layoutVersion") == 2 &&
                        journey.defaults.object(forKey: "lies_of_p.shortcut.refill") == nil &&
                        model.shortcuts.store.chord(healthKey) == custom &&
                        model.shortcuts.store.chord(.init(rawValue: "disableAll")) == TrainerHotkeyLayout.disableAllChord,
                        "v1 custom binding was lost or retained a retired conflict")
        try LiesOfPPackLayout.verify(journey, model: model)

        func settled(_ name: String, _ check: () -> Bool) {
            journey.wait(name) { !context.session.currentStatus.busy && check() }
        }
        journey.press("trainer.lock.keepHealth")
        settled("Health card arms Infinite Health without inventing HP") {
            value("keepHealth") == .bool(true) && model.state?.controls["keepHealth"]?.active == false &&
                value("preventDamage") == .bool(false) && model.reading("health") == nil
        }
        journey.press("trainer.toggle.keepHealth")
        settled("Common Controls clears the same feature") {
            value("keepHealth") == .bool(false) && value("preventDamage") == .bool(false)
        }
        var deferred = false
        model.performShortcut("keepHealth", play: { if case .deferred = $0 { deferred = true } })
        settled("offline shortcut recorded deferred intent") { deferred && value("keepHealth") == .bool(true) }
        journey.require(!model.connected && model.state?.controls["keepHealth"]?.active != true &&
                        model.reading("health") == nil, "offline preset fabricated a live reading")
        model.expandedSections.insert("values")
        journey.type("150", in: "trainer.metric.damageMultiplier")
        settled("detached 150% uses a 1.5 factor, independently of Defense") {
            value("damageMultiplier")?.number == 1.5 && value("defenseMultiplier")?.number == 1 &&
                model.state?.controls["damageMultiplier"]?.readback?.kind == .setting &&
                model.state?.controls["damageMultiplier"]?.readback?.value == nil
        }
        journey.type("100", in: "trainer.metric.damageMultiplier")
        settled("detached damage restored to normal") { value("damageMultiplier")?.number == 1 }
        model.expandedSections.remove("values")
        journey.type("0", in: "trainer.percent.criticalRate.field")
        settled("zero critical chance distinct from native") { value("criticalRate")?.number == 0 }
        var saved = false
        model.saveProfile("V2 offline") { saved = $0 }
        settled("profile includes preferences and migrated shortcut") { saved }
        let replacement = HotkeyChord(keyCode: 8, modifiers: HotkeyChord.commandModifier, keyLabel: "C")
        _ = model.setShortcut("keepHealth", chord: replacement)
        journey.require(model.shortcuts.store.chord(healthKey) == replacement, "shortcut change was not applied")
        model.disableAll()
        settled("Disable All clears detached choices") {
            value("keepHealth") == .bool(false) && value("criticalRate") == .null
        }
        model.loadProfile("V2 offline")
        settled("import restores settings and the old custom shortcut") {
            value("keepHealth") == .bool(true) && value("criticalRate")?.number == 0 &&
                model.shortcuts.store.chord(healthKey) == custom
        }
        // Load the actual v1 on-disk envelope, not another export produced by v2.
        // The v1 shortcut layout used a retired refill key; its conflicting
        // chord must not displace a surviving explicit override.
        let legacyName = "V1 exported"
        let legacyChord = HotkeyChord(keyCode: 6, modifiers: HotkeyChord.commandModifier, keyLabel: "Z")
        let profile: [String: Any] = [
            "schemaVersion": 1, "gameID": "lies_of_p", "name": legacyName, "updatedAt": "2026-12-25T00:00:00Z",
            "shortcuts": ["_layoutVersion": 1, "keepHealth": legacyChord.payload, "refill": legacyChord.payload],
            "settings": [
                "health": true, "stamina": true, "fable": false, "legion": false, "durability": false,
                "invulnerability": false, "speed": 1.75, "ergoGain": 1, "damageFactor": 1, "defenseFactor": 1,
                "movementFactor": 1, "guardFactor": 1, "attackSpeedFactor": 1, "enemyAnimationFactor": 1,
                "weightPenalty": false, "consumables": false, "pulseCells": false, "visualConcealment": false,
                "retainDeathErgo": false, "oneHitOrdinary": false, "lightDash": false, "preventEnvironmentalBuildup": false,
                "holdConsumableBuffs": false, "ordinaryStagger": false, "keepSpecialGrindstone": false,
                "keepReinforcementMaterials": false,
                "attributes": ["vitality": 0, "vigor": 0, "capacity": 0, "motivity": 0, "technique": 0, "advance": 0]
            ]
        ]
        let slug = SHA256.hash(data: Data(legacyName.utf8)).map { String(format: "%02x", $0) }.joined()
        let profileURL = journey.home.appendingPathComponent(
            "Library/Application Support/MacGamingTrainer/lies_of_p/profiles/" + slug + ".json")
        try JSONSerialization.data(withJSONObject: profile).write(to: profileURL)
        model.loadProfile(legacyName)
        settled("v1 profile imports surviving preferences and custom shortcut") {
            value("keepHealth") == .bool(true) && value("keepStamina") == .bool(true) &&
                value("gameSpeed")?.number == 1.75 && value("criticalRate") == .null &&
                model.shortcuts.store.chord(healthKey) == legacyChord
        }
        journey.require(value("flight") == .bool(false) && value("dropRate100") == .bool(false) &&
                        model.shortcuts.store.chord(.init(rawValue: "disableAll")) == TrainerHotkeyLayout.disableAllChord &&
                        journey.defaults.object(forKey: "lies_of_p.shortcut.refill") == nil &&
                        !model.connected && model.reading("health") == nil,
                        "v1 import revived retired shortcuts, added choices or a live reading")
        model.disableAll()
        settled("clear the restored profile") {
            value("keepHealth") == .bool(false) && value("keepStamina") == .bool(false) &&
                value("gameSpeed")?.number == 1 && value("criticalRate") == .null
        }

        // The catalog navigates detached preferences and unavailable one-shots alike.
        guard let search = context.resolvedWorkbenchSearch(localization: journey.localization) else {
            journey.fail("no Lies of P Workbench catalog")
        }
        let expectedTitles: [(TrainerPresentationLanguage, [(String, String)])] = [
            (.en, [
                ("damageMultiplier", "Damage Multiplier"),
                ("defenseMultiplier", "Defense Multiplier"),
                ("attackSpeedMultiplier", "Attack Speed"),
                ("movementSpeedMultiplier", "Move Speed"),
                ("perfectGuardMultiplier", "Perfect Guard Window"),
                ("enemyAnimationMultiplier", "Enemy Animation Speed"),
                ("ergoGainMultiplier", "Ergo Gain Multiplier"),
                ("preventDamage", "Invincibility"),
                ("keepHealth", "Infinite Health"),
                ("keepStamina", "Infinite Stamina"),
                ("keepFable", "Infinite Fable"),
                ("keepLegion", "Infinite Legion"),
                ("keepPulseCells", "Infinite Pulse Cells"),
                ("keepDurability", "Infinite Weapon Durability"),
                ("keepConsumables", "Infinite Consumables"),
                ("oneHitOrdinary", "One-Hit Kill"),
                ("ordinaryStagger", "Instant Stagger"),
                ("gameSpeed", "Game Speed"),
                ("criticalRate", "Critical Chance"),
                ("removeWeightPenalty", "No Weight Penalty"),
                ("lightDash", "Light Dodge"),
                ("visualConcealment", "Stealth Mode"),
                ("preventEnvironmentalBuildup", "Environmental Immunity"),
                ("flight", "Free Flight"),
                ("dropRate100", "100% Drop Rate"),
                ("retainDeathErgo", "Keep Ergo on Death"),
                ("holdConsumableBuffs", "Infinite Buff Duration"),
                ("keepSpecialGrindstone", "Infinite Special Grindstone"),
                ("keepReinforcementMaterials", "Keep Upgrade Materials"),
                ("querySelectedItem", "Selected Item"),
                ("setSelectedItemCount", "Amount Held"),
                ("queryHumanity", "Humanity Increase"),
                ("increaseHumanity", "Increase Humanity"),
            ]),
            (.zhCN, [
                ("damageMultiplier", "伤害倍率"),
                ("defenseMultiplier", "防御倍率"),
                ("attackSpeedMultiplier", "攻击速度"),
                ("movementSpeedMultiplier", "移动速度"),
                ("perfectGuardMultiplier", "完美防御窗口"),
                ("enemyAnimationMultiplier", "敌人动画速度"),
                ("ergoGainMultiplier", "自我素获取倍率"),
                ("preventDamage", "无敌模式"),
                ("keepHealth", "无限生命"),
                ("keepStamina", "无限精力"),
                ("keepFable", "无限虚构"),
                ("keepLegion", "无限军团"),
                ("keepPulseCells", "无限脉冲电池"),
                ("keepDurability", "无限武器耐久"),
                ("keepConsumables", "无限消耗品"),
                ("oneHitOrdinary", "一击必杀"),
                ("ordinaryStagger", "快速失衡"),
                ("gameSpeed", "游戏速度"),
                ("criticalRate", "暴击率"),
                ("removeWeightPenalty", "无负重惩罚"),
                ("lightDash", "轻量闪避"),
                ("visualConcealment", "隐身模式"),
                ("preventEnvironmentalBuildup", "免疫环境异常"),
                ("flight", "自由飞行"),
                ("dropRate100", "100% 掉落率"),
                ("retainDeathErgo", "死亡保留自我素"),
                ("holdConsumableBuffs", "无限增益时长"),
                ("keepSpecialGrindstone", "无限特殊研磨石"),
                ("keepReinforcementMaterials", "强化材料不减"),
                ("querySelectedItem", "选中物品"),
                ("setSelectedItemCount", "携带数量"),
                ("queryHumanity", "人性增加量"),
                ("increaseHumanity", "增加人性"),
            ]),
        ]
        for (language, titles) in expectedTitles {
            journey.changeLanguage(language)
            let entries = search.search("", journey.localization)
            journey.require(entries.allSatisfy { hit in !retired.contains { hit.id == "control." + $0 } },
                            "retired control still appears in search")
            for (id, title) in titles {
                let matches = entries.filter { $0.id == "control." + id }
                journey.require(matches.count == 1 && matches[0].title == title && matches[0].canNavigate,
                                "wrong localized mounted action: " + id)
            }
            // The same generic reader serves every stack. It stays discoverable
            // under item names in either language without becoming executable.
            for name in ["锯齿形车轮", "Sawtoothed Wheel", "铝热剂", "Thermite"] {
                let hits = search.search(name, journey.localization).filter { $0.id.hasPrefix("control.") }
                journey.require(hits.count == 1 && hits[0].id == "control.querySelectedItem" &&
                                hits[0].canNavigate && !hits[0].isAvailable,
                                "item name did not navigate solely to the disabled generic reader: " + name)
            }
            journey.require(search.search("一击破防", journey.localization).contains {
                $0.id == "control.ordinaryStagger" && $0.isAvailable
            }, "stagger alias did not find the same available switch")
        }
        journey.changeLanguage(.en)
        guard let factor = search.search("", journey.localization).first(where: { $0.id == "control.damageMultiplier" }) else {
            journey.fail("missing multiplier search destination")
        }
        model.expandedSections.remove("values")
        search.reveal(factor, navigate: { _ in })
        journey.require(model.expandedSections.contains("values"), "search did not reveal collapsed values")
        model.expandedSections.remove("values")
        guard let selected = search.search("", journey.localization).first(where: { $0.id == "control.querySelectedItem" }) else {
            journey.fail("missing selected inventory action")
        }
        search.reveal(selected, navigate: { _ in })
        journey.wait("actual detached inventory action") { journey.control("trainer.action.querySelectedItem")?.enabled == false }
        var rejected = false, receipt: Bool?
        model.performShortcut("querySelectedItem", play: { if case .rejected = $0 { rejected = true } },
                              receipt: { receipt = $0 })
        journey.wait("detached inventory refusal without success feedback") {
            receipt == false && rejected && !context.session.currentStatus.busy
        }
        journey.require(!model.connected && model.reading("health") == nil,
                        "refusing an inventory action created a live reading")

        // One game-specific mounted Save exercise; deeper format, bounds,
        // rollback and lost outcomes belong to the existing Save codec suite.
        try save(journey, context: context, model: model)
        try LiesOfPPackLiveJourney.run(journey, signed: context)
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
