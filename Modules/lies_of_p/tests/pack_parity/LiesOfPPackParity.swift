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
        func value(_ id: String) -> BackendValue? { model.state?.controls[id]?.value }

        journey.require(workbench.sections.map(\.id) == ["values", "common", "attributes", "management"],
                        "Lies of P declared section order changed")
        journey.require(!model.connected && context.canOpenSaveManagementFromHost,
                        "stopped Save management depends on the live game")
        let liveMetrics = ["health", "stamina", "fable", "legion", "durability",
                           "ergo", "level", "nextLevelErgo", "humanity", "humanityLevel",
                           "vitality", "vigor", "capacity", "motivity", "technique", "advance"]
        journey.require(liveMetrics.allSatisfy { model.reading($0) == nil },
                        "the detached pack fabricated live player readings")
        for id in ["keepHealth", "keepStamina", "keepFable", "keepLegion", "keepDurability", "preventDamage",
                   "keepConsumables", "keepPulseCells"] {
            journey.require(value(id) == .bool(false) && model.state?.controls[id]?.active == false &&
                            model.unavailableReason(row(id)) != nil,
                            "unqualified native capability became active or available: " + id)
        }
        for id in ["gameSpeed", "ergoGainMultiplier", "damageMultiplier", "defenseMultiplier"] {
            journey.require(value(id)?.number == 1 && model.state?.controls[id]?.readback?.value == nil &&
                            model.unavailableReason(row(id)) != nil,
                            "the detached desired setting became a confirmed native coefficient: " + id)
        }
        journey.require(model.state?.controls["consumables"] == nil && model.state?.controls["pulseCells"] == nil,
                        "a cost policy fabricated a live item quantity or charge gauge")
        let slots: [String?] = ["keepHealth", "keepStamina", "keepFable", "keepLegion", "keepDurability",
                                "refill", "preventDamage", "decreaseGameSpeed", "increaseGameSpeed", "disableAll",
                                "keepConsumables", "keepPulseCells"]
        journey.require(workbench.shortcuts?.slots == slots &&
                        model.shortcuts.entries.map { $0.action.rawValue } == slots.compactMap { $0 },
                        "declared shortcut identity or slot order changed")

        // Exercise actual mounted bilingual catalog. Health debit and the
        // separately unavailable invulnerability have distinct controls; the
        // detached one-shot is refused, as are unqualified event settings.
        guard let search = context.resolvedWorkbenchSearch(localization: journey.localization) else {
            journey.fail("no Lies of P Workbench catalog")
        }
        for (language, health, invulnerable, refill, durability, consumables, pulseCells, ergoGain, damage, defense) in [
            (TrainerPresentationLanguage.en, "Keep Health Full", "Invulnerability", "Restore All Now", "Weapon Durability Protection",
             "Consumables Do Not Decrease", "Pulse Cells Do Not Decrease", "Ergo Gain Multiplier", "Damage Multiplier", "Defense Multiplier"),
            (.zhCN, "保持满血", "无敌模式", "立即恢复全部", "武器耐久保护", "消耗品不减", "脉冲电池不减", "自我素获取倍率", "伤害倍率", "防御倍率")
        ] {
            journey.changeLanguage(language)
            let entries = search.search("", journey.localization)
            for (id, title) in [("keepHealth", health), ("preventDamage", invulnerable), ("refill", refill),
                                ("keepDurability", durability), ("keepConsumables", consumables), ("keepPulseCells", pulseCells),
                                ("ergoGainMultiplier", ergoGain), ("damageMultiplier", damage), ("defenseMultiplier", defense)] {
                let matches = entries.filter { $0.id == "control." + id }
                journey.require(matches.count == 1 && matches[0].title == title && matches[0].canNavigate,
                                "wrong localized mounted action: " + id)
            }
        }
        journey.changeLanguage(.en)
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
