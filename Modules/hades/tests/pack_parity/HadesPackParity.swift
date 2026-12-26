import AppKit
import Foundation
import TrainerCore

/// The installed Hades Worker is the only source of values in this journey.
/// A disconnected fixture never invents a live Hero or writes the game.
@MainActor
enum HadesPackParity: MountedPackParityOwner {
    private static let legacy = HotkeyChord(keyCode: 17, modifiers: 1 << 8 | 1 << 9, keyLabel: "T")

    static func prepareDefaults(_ defaults: UserDefaults) {
        defaults.set(5, forKey: "hades.shortcut.layoutVersion")
        defaults.set(legacy.payload, forKey: "hades.shortcut.fullHealth")
        defaults.set(legacy.payload, forKey: "hades.shortcut.moneyNoDecrease")
        defaults.set(legacy.payload, forKey: "hades.shortcut.heal")
    }

    static func run(_ journey: MountedPackParity) throws {
        let context = journey.context("hades")
        let model = context.model
        let workbench = model.workbench
        func row(_ id: String) -> GamePackWorkbench.Row {
            guard let row = workbench.rows.first(where: { $0.id == id }) else { journey.fail("missing Hades row " + id) }
            return row
        }
        func value(_ id: String) -> BackendValue? { model.state?.controls[id]?.value }
        func settled() -> Bool { !context.session.currentStatus.busy }
        let metrics = workbench.sections.flatMap(\.groups).flatMap { group -> [GamePackWorkbench.Metric] in
            if case .metrics(let cards, _, _) = group { return cards }
            return []
        }
        journey.require(Set(metrics.map(\.id)) == [
            "health", "money", "rerolls", "godGauge", "damageMultiplier", "incomingDamageMultiplier",
            "moveSpeedMultiplier", "attackSpeedMultiplier", "dashBonus", "dodgeBonus", "dashIntervalMultiplier",
            "criticalBonus", "enemyProjectileSpeedMultiplier", "enemyHealthMultiplier", "attackHitboxMultiplier",
            "specialHitboxMultiplier", "castDurationMultiplier"
        ], "Hades numeric cards changed")
        journey.require(metrics.first { $0.id == "health" }?.maximumEdit?.id == "maxHealth",
                        "the independent maximum health editor is missing")
        journey.require(Set(metrics.compactMap { $0.lock?.id ?? $0.feature }) ==
                        ["healthLock", "moneyLock", "rerollsLock", "fullGodGauge"], "numeric lock inventory changed")
        journey.require(!model.connected && model.reading("health") == nil && model.reading("maxHealth") == nil,
                        "an offline page rendered placeholder Hero data as a reading")

        // Original v6 physical slots, including the two retired actions.
        let slots: [String?] = ["invincibility", "infiniteHealth", "infiniteMoney", "infiniteRerolls", "fullGodGauge", "infiniteAmmo",
            "forceEnableRerolls", "autoFishing", "freezeTightDeadline", nil, nil, "decreaseGameSpeed", "increaseGameSpeed",
            "boonRarityEnabled", "openSellTraits", "moneyMultiplierEnabled", "resourceMultiplierEnabled", "generateFishing",
            "applyWorldExit", "applyWorldOccurrence", "generateChamberObject", "generateChaosGate", "spawnOlympian", "spawnPickup",
            "spawnSpecial", "disableAll"]
        journey.require(workbench.shortcuts?.slots == slots && workbench.shortcuts?.storageVersion == 6 &&
                        model.shortcuts.entries.map { $0.action.rawValue } == slots.compactMap { $0 },
                        "the declared Hades v6 shortcuts lost their original order or holes")
        journey.require(journey.defaults.integer(forKey: "hades.shortcut.layoutVersion") == 6 &&
                        journey.defaults.object(forKey: "hades.shortcut.fullHealth") == nil &&
                        journey.defaults.object(forKey: "hades.shortcut.moneyNoDecrease") == nil &&
                        journey.defaults.object(forKey: "hades.shortcut.heal") == nil,
                        "legacy Hades scoped defaults did not migrate or retire")
        let health = model.shortcuts.store.chord(.init(rawValue: "infiniteHealth"))
        let money = model.shortcuts.store.chord(.init(rawValue: "infiniteMoney"))
        journey.require(TrainerHotkeyLayout.sameKeys(health, legacy) && !TrainerHotkeyLayout.sameKeys(money, legacy),
                        "a legacy conflict consumed a retired slot or replaced the first action")

        // The actual detached Worker persists preference choices. It must not
        // report a live effect, and the compact force controls are only
        // available while the main rarity setting is enabled.
        let rarity = row("boonRarityEnabled"), legendary = row("forceLegendary"), duo = row("forceDuo")
        journey.require(rarity.options?.map(\.id) == ["forceLegendary", "forceDuo", "boonRarityTarget"],
                        "rarity no longer uses one native option row")
        journey.require(value(rarity.id) == .bool(false) && model.unavailableReason(legendary) != nil &&
                        model.unavailableReason(duo) != nil && model.unavailableReason(row("boonRarityTarget")) == nil,
                        "detached rarity option admission changed")
        model.performShortcut(rarity.id, play: { _ in })
        journey.wait("the actual rarity setting is persisted") { value(rarity.id) == .bool(true) && settled() }
        journey.wait("the independent rarity checkbox is enabled") { model.unavailableReason(legendary) == nil }
        journey.press("trainer.option.forceLegendary")
        journey.wait("force Legendary receipt") { value("forceLegendary") == .bool(true) && settled() }
        journey.pick("Epic", in: "trainer.select.boonRarityTarget")
        journey.wait("minimum rarity receipt") { value("boonRarityTarget") == .string("Epic") && settled() }
        journey.require(value("forceLegendary") == .bool(true) && value("forceDuo") == .bool(false),
                        "changing rarity changed independent force intent")

        // The old game-specific sheet is gone; the mounted Core manager
        // still saves, reloads and deletes an actual Hades Worker profile.
        let profileName = "Mounted Hades Profile"
        model.openProfiles()
        journey.wait("the actual Hades profile manager opens") { model.management.profilesPresented && settled() }
        var savedProfile: Bool?
        model.saveProfile(profileName) { savedProfile = $0 }
        journey.wait("the Worker saves its actual settings and shortcuts") {
            savedProfile == true && model.management.profiles.contains { $0.name == profileName } && settled()
        }
        model.management.profilesPresented = false
        journey.wait("the real profile sheet closes") { journey.window.attachedSheet == nil }
        model.performShortcut(rarity.id, play: { _ in })
        journey.wait("a different detached setting") { value(rarity.id) == .bool(false) && settled() }
        model.loadProfile(profileName)
        journey.wait("profile restores the original independent settings") {
            value(rarity.id) == .bool(true) && value("forceLegendary") == .bool(true)
                && value("forceDuo") == .bool(false) && value("boonRarityTarget") == .string("Epic") && settled()
        }
        journey.require(TrainerHotkeyLayout.sameKeys(model.shortcuts.store.chord(.init(rawValue: "infiniteHealth")), health),
                        "a native profile lost the saved shortcut")
        model.deleteProfile(profileName)
        journey.wait("the actual profile deletion settles") {
            !model.management.profiles.contains { $0.name == profileName } && settled()
        }
        model.runDiagnostics()
        journey.wait("actual Hades diagnostics") { !model.management.checks.isEmpty && settled() }
        journey.require(!model.connected, "diagnostic observation attached a game")

        // As in the old row, native and an explicit 0% are different settings.
        journey.require(value("fishingChance") == .null, "native fishing probability was not reported")
        journey.type("0", in: "trainer.percent.fishingChance.field")
        journey.wait("zero probability committed") { value("fishingChance")?.number == 0 && settled() }
        model.resetNative(row("fishingChance"), generation: model.controlGeneration("fishingChance"))
        journey.wait("native probability restored") { value("fishingChance") == .null && settled() }
        journey.require(model.pairedIssue(row("fishingChance").pairedAction!) != nil,
                        "a detached fishing action became available")

        // The catalog is still browseable without a loaded Hero or save.
        let resources = workbench.resourceEditors.first { $0.id == "permanentResources" }!
        journey.require(model.resourceCatalog(resources)?.items.map(\.id) ==
                        ["MetaPoints", "Gems", "LockKeys", "GiftPoints", "SuperGems", "SuperGiftPoints", "SuperLockKeys"],
                        "shipped resource collection/order changed")
        journey.wait("mounted real static catalog") {
            journey.options("trainer.resource.permanentResources.item").count == 7
        }
        journey.require(model.resourceReading(resources, item: "MetaPoints") == nil &&
                        journey.field("trainer.resource.permanentResources.amount")?.isEnabled == false,
                        "a detached resource acquired an editable dummy reading")
        let exact = row("acquireExact")
        journey.require(Set(workbench.rows.filter(\.repeatable).map(\.id)) ==
                        ["acquireExact", "spawnOlympian", "spawnPickup", "spawnSpecial"],
                        "the original repeatable spawn/acquisition lane changed")
        let source = exact.inputs.first { $0.id == "exactSource" }!
        journey.require(model.choices(source, in: exact).count > 5 && model.unavailableReason(exact) != nil,
                        "shipped acquisition is missing or could write without Hero ownership")
        journey.require(model.state?.controls["chaosCurse"]?.list != nil &&
                        model.state?.choices("chaosCurse").count == 13 &&
                        model.state?.choices("currentTrait").isEmpty == true,
                        "detached Chaos/current-effect choices changed")
        journey.changeLanguage(.zhCN)
        journey.wait("localized real resource catalog") {
            journey.options("trainer.resource.permanentResources.item").contains { $0.title.contains("钥匙") }
        }
        journey.changeLanguage(.en)

        try save(journey, context: context, model: model)
        model.performShortcut("disableAll", play: { _ in })
        journey.wait("detached settings reset") { value("boonRarityEnabled") == .bool(false) && value("forceLegendary") == .bool(false) && settled() }
    }

    private static func save(_ journey: MountedPackParity, context: TrainerGameContext<TrainerPackGame>, model: TrainerPackModel) throws {
        let root = journey.home.appendingPathComponent("Library/Application Support/Supergiant Games/Hades")
        let sourceURL = root.appendingPathComponent("Profile1.sav"), targetURL = root.appendingPathComponent("Profile2.sav")
        let original = try Data(contentsOf: sourceURL), before = try Data(contentsOf: targetURL)
        let save = model.makeSaveEditorModel()
        let icons = (model.workbench.management?.saveEditor?.icons ?? [:]).mapValues { TrainerSemanticIcon.declared($0) }
        let tool = context.toolWindows.open(id: "hades-pack-save-parity", title: journey.localization.string("host.saveEditor.title"),
                                            localization: journey.localization, theme: .standard) {
            save.windowContent(domainIcons: icons)
        }
        guard let nativeRoot = tool.contentView else { journey.fail("The real Hades Save window was not mounted") }
        func press(_ key: String, in root: NSView, role: String = "AXButton") {
            let title = journey.localization.string(key)
            journey.wait("native Save control " + title) {
                root.layoutSubtreeIfNeeded()
                return namedNativeControl(root, role: role, name: title)?.enabled == true
            }
            journey.require(namedNativeControl(root, role: role, name: title)?.press() == true, "could not press " + title)
        }
        func editor(_ title: String, in view: NSView) -> NSTextView? {
            if let text = view as? NSTextView, text.accessibilityIdentifier() == title { return text }
            return view.subviews.lazy.compactMap { editor(title, in: $0) }.first
        }
        func type(_ text: String, into field: NSTextView, in window: NSWindow) {
            journey.require(window.makeFirstResponder(field), "could not focus actual typed Save editor")
            field.insertText(text, replacementRange: NSRange(location: 0, length: field.string.utf16.count))
        }
        journey.wait("Hades real Save inventory and default workspace", timeout: 20) {
            save.workspaceID != nil && !save.busy && !save.queryLoading && save.canEditRows
        }
        if save.source?.relativePath != "Profile1.sav" {
            save.selectedSourceID = "main/Profile1.sav"
            journey.wait("native source workspace") { save.source?.relativePath == "Profile1.sav" && !save.busy && !save.queryLoading }
        }
        save.selectTarget("main/Profile2.sav", baseline: save.baselineGeneration)
        journey.wait("separate checked destination") { save.selectedTargetID == "main/Profile2.sav" && !save.busy && !save.queryLoading }
        save.selectDomain("advanced")
        journey.wait("real Advanced root pages") { !save.queryLoading && save.rows.contains { $0.navigation != nil } && save.canBrowse }
        let table = save.rows.first { $0.navigation != nil }!
        save.browse(table, workspace: save.workspaceID)
        journey.wait("real physical table and breadcrumb") { !save.queryLoading && save.breadcrumbs.count > 1 && save.canBrowse }
        save.browse(save.breadcrumbs.first!, workspace: save.workspaceID, baseline: save.baselineGeneration)
        journey.wait("return to the physical root") { !save.queryLoading && save.breadcrumbs.count == 1 && save.canBrowse }

        // Actual native JSON sheet, focus, close-refusal, invalid-draft and
        // append-key/value paths on a real physical Hades table.
        let appendable = save.rows.first { $0.operations.contains("append") }!
        save.detail(appendable.id, baseline: appendable.baselineGeneration)
        journey.wait("native Advanced typed editor mounted") { tool.attachedSheet?.contentView != nil && save.editingRow?.id == appendable.id }
        let sheet = tool.attachedSheet!, sheetRoot = sheet.contentView!
        journey.wait("the actual typed text view") { editor(appendable.name, in: sheetRoot) != nil }
        let invalid = editor(appendable.name, in: sheetRoot)!
        type("invalid JSON draft", into: invalid, in: sheet)
        let selection = NSRange(location: 3, length: 4)
        invalid.setSelectedRange(selection)
        journey.wait("native sheet protects its unsent draft") { save.hasUnsavedDrafts }
        var quitApproved: Bool?
        context.toolWindows.approveApplicationClose(keeping: [:]) { quitApproved = $0 != nil }
        journey.wait("close approval requires a typed-draft decision") { save.confirmingClose }
        let keep = journey.localization.string("host.saveEditor.discardPrompt.keep")
        journey.wait("actual explicit keep-draft button") {
            NSApp.windows.contains { window in
                window.contentView.map { namedNativeControl($0, role: "AXButton", name: keep)?.enabled == true } ?? false
            }
        }
        let keepButton = NSApp.windows.compactMap { window in
            window.contentView.flatMap { namedNativeControl($0, role: "AXButton", name: keep) }
        }.first { $0.enabled }
        journey.require(keepButton?.press() == true, "could not keep the real typed draft")
        journey.wait("quit refusal keeps original native typed sheet and draft") {
            quitApproved == false && !save.confirmingClose && tool.attachedSheet === sheet &&
                sheet.firstResponder === invalid && invalid.selectedRange() == selection && invalid.string == "invalid JSON draft"
        }
        press("host.done", in: sheetRoot)
        journey.wait("invalid JSON cannot stage a physical table") {
            save.failures[appendable.id] != nil && tool.attachedSheet === sheet && save.review.count == 0
        }
        press("host.cancel", in: sheetRoot)
        journey.wait("native Cancel discards invalid draft") {
            tool.attachedSheet == nil && !save.hasUnsavedDrafts && !save.busy && save.failures[appendable.id] == nil
        }

        save.detail(appendable.id, baseline: appendable.baselineGeneration)
        journey.wait("reopened the same physical table") { tool.attachedSheet?.contentView != nil && save.editingRow?.id == appendable.id }
        let appendedSheet = tool.attachedSheet!, appendedRoot = appendedSheet.contentView!
        let appendKey = journey.localization.string("host.saveEditor.appendKey")
        if appendable.operations.contains("set") {
            press("host.saveEditor.append", in: appendedRoot, role: "AXCheckBox")
        }
        journey.wait("the native append key and value editors") {
            editor(appendKey, in: appendedRoot) != nil && editor(appendable.name, in: appendedRoot) != nil
        }
        type("\"mountedPackProbe\"", into: editor(appendKey, in: appendedRoot)!, in: appendedSheet)
        type("\"typed-value\"", into: editor(appendable.name, in: appendedRoot)!, in: appendedSheet)
        press("host.done", in: appendedRoot)
        journey.wait("actual typed append review receipt") { tool.attachedSheet == nil && save.review.count == 1 && !save.busy }
        let appended = save.review.actions.first { $0.id == appendable.id }
        if case .object(let pair)? = appended?.value {
            journey.require(pair["key"]?.scalarText == "mountedPackProbe" && pair["value"]?.scalarText == "typed-value",
                            "native append key/value lost typed identity")
        } else { journey.fail("actual append receipt did not preserve both typed fields") }
        press("host.saveEditor.discardPrompt.discard", in: nativeRoot)
        journey.wait("native Review discard removed the real stage") { save.review.count == 0 && !save.hasUnsavedDrafts && !save.busy }

        save.selectDomain("resources")
        journey.wait("actual permanent resource rows") {
            !save.queryLoading && save.rows.contains { $0.id == "resource:MetaPoints" && $0.value?.scalarText == "12" }
        }
        let row = save.rows.first { $0.id == "resource:MetaPoints" }!
        journey.type("123", in: row.name, root: nativeRoot)
        journey.wait("review and valid native draft") { save.review.count == 1 && save.canApply }
        press("host.saveEditor.applyChanges", in: nativeRoot)
        journey.wait("verified separate target receipt", timeout: 20) { save.receipt?.verified == true && !save.applying && !save.busy }
        let sourceAfter = try Data(contentsOf: sourceURL), targetAfter = try Data(contentsOf: targetURL)
        journey.require(sourceAfter == original && targetAfter != before,
                        "native Save apply changed the source or failed to change target")
        tool.performClose(nil)
        journey.wait("the native Save workspace closes") { save.workspaceID == nil && !save.busy && !context.toolWindows.hasOpenWindows }

        let reopened = model.makeSaveEditorModel()
        let destination = context.toolWindows.open(id: "hades-pack-verified-save", title: journey.localization.string("host.saveEditor.title"),
                                                   localization: journey.localization, theme: .standard) {
            reopened.windowContent(domainIcons: icons)
        }
        journey.wait("second real Save workspace") { reopened.workspaceID != nil && !reopened.busy && !reopened.queryLoading }
        if reopened.source?.relativePath != "Profile2.sav" {
            reopened.selectedSourceID = "main/Profile2.sav"
            journey.wait("reopen verified destination") { reopened.source?.relativePath == "Profile2.sav" && !reopened.busy && !reopened.queryLoading }
        }
        reopened.selectDomain("resources")
        journey.wait("reopened target persisted 123") {
            !reopened.queryLoading && reopened.rows.contains { $0.id == "resource:MetaPoints" && $0.value?.scalarText == "123" }
        }
        journey.require(!reopened.hasUnsavedDrafts, "reopening a verified target invented a draft")
        destination.performClose(nil)
        journey.wait("verified destination workspace closes") { reopened.workspaceID == nil && !reopened.busy && !context.toolWindows.hasOpenWindows }
    }
}
