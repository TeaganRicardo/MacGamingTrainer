import AppKit
import Foundation
import SwiftUI
import TrainerCore

/// What the linked `HadesCatalog.swift` throws for a request that this journey never makes.
struct WorkerFailure: Error {
    init(_ code: String, _ presentation: String) {}
}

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
        journey.require(metrics.allSatisfy { $0.id == "godGauge" ? $0.feature == "fullGodGauge" : $0.lock?.id == $0.id + "Lock" },
                        "numeric lock inventory changed")
        let damage = metrics.first { $0.id == "damageMultiplier" }!
        let lock = damage.lock!
        model.set(damage, to: 1.5, generation: model.controlGeneration(damage.id))
        journey.wait("offline 150% damage is a requested effect") {
            settled() && value(damage.id)?.number == 1.5 && value(lock.id) == .bool(true)
                && model.state?.controls[lock.id]?.active == false
        }
        model.toggle(lock, title: damage.title, generation: model.controlGeneration(lock.id))
        journey.wait("release keeps the configured factor") {
            settled() && value(damage.id)?.number == 1.5 && value(lock.id) == .bool(false)
        }
        model.set(damage, to: 1, generation: model.controlGeneration(damage.id))
        journey.wait("restore default") { settled() && value(damage.id)?.number == 1 }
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
        let migratedHealth = journey.defaults.object(forKey: "hades.shortcut.infiniteHealth").flatMap { HotkeyChord(payload: $0) }
        let blockedMoney = journey.defaults.object(forKey: "hades.shortcut.moneyNoDecrease").flatMap { HotkeyChord(payload: $0) }
        journey.require(journey.defaults.integer(forKey: "hades.shortcut.layoutVersion") == 6 &&
                        journey.defaults.object(forKey: "hades.shortcut.fullHealth") == nil && migratedHealth == legacy &&
                        blockedMoney == legacy && journey.defaults.object(forKey: "hades.shortcut.infiniteMoney") == nil &&
                        journey.defaults.object(forKey: "hades.shortcut.heal") == nil,
                        "legacy Hades scope failed to migrate the winner or retain the blocked alias")
        let health = model.shortcuts.store.chord(.init(rawValue: "infiniteHealth"))
        let money = model.shortcuts.store.chord(.init(rawValue: "infiniteMoney"))
        journey.require(TrainerHotkeyLayout.sameKeys(health, legacy) &&
                        TrainerHotkeyLayout.sameKeys(money, HotkeyChord.controlOptionDigit(3)!),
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
        journey.press("trainer.option.forceDuo")
        journey.wait("both quick force clicks") { value("forceLegendary") == .bool(true) && value("forceDuo") == .bool(true) && settled() }
        journey.press("trainer.option.forceDuo")
        journey.wait("force Duo off again") { value("forceDuo") == .bool(false) && settled() }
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
        let search = TrainerPackGame.workbenchSearch(model: model)!
        let picker = "trainer.resource.permanentResources.item"
        let directory = model.resourceCatalog(resources)!
        let keys = directory.items.first { $0.id == "LockKeys" }!
        let gems = directory.items.first { $0.id == "Gems" }!
        let query = keys.names["zh-CN"]!
        search.query.wrappedValue = query
        let keyDestination = search.search(query, journey.localization).first { $0.title == keys.names["en"] }
        journey.require(keyDestination?.canNavigate == true && keyDestination?.isAvailable == false,
                        "individual detached resource missing from opposite-language global search")
        var section: String?
        search.reveal(keyDestination!) { section = $0 }
        journey.wait("global search reveals the actual detached Hades item") {
            journey.options(picker).contains { $0.state == .on && $0.representedObject as? String == keys.id }
                && journey.field("trainer.resource.permanentResources.amount")?.isEnabled == false
        }
        journey.require(section == "resources" && search.query.wrappedValue.isEmpty && settled(),
                        "a resource reveal acted instead of navigating")
        journey.changeLanguage(.zhCN)
        journey.wait("localized real resource catalog") {
            journey.options(picker).contains { $0.title.contains("钥匙") }
        }
        let reverseQuery = gems.names["en"]!
        let gemDestination = search.search(reverseQuery, journey.localization).first { $0.title == gems.names["zh-CN"] }
        journey.require(gemDestination?.canNavigate == true && gemDestination?.isAvailable == false,
                        "individual Hades resource missing in reverse-language search")
        search.reveal(gemDestination!) { section = $0 }
        journey.wait("reverse-language global reveal selects the actual Gems entry") {
            journey.options(picker).contains { $0.state == .on && $0.representedObject as? String == gems.id } && settled()
        }
        journey.changeLanguage(.en)

        nativeShortcutLanes(journey, model: model)
        try inventoryAndRecovery(journey, context: context, model: model)
        try save(journey, context: context, model: model)
        // The closed save workspace is released first; until then the page refuses Disable All.
        journey.wait("released save workspace") { model.disableAllIssue == nil && settled() }
        model.performShortcut("disableAll", play: { _ in })
        journey.wait("detached settings reset") { value("boonRarityEnabled") == .bool(false) && value("forceLegendary") == .bool(false) && settled() }
        try editorLayouts(journey, context: context, model: model)
    }

    /// The compound editors without a game, then for two effects of a run. Nothing here attaches to a game:
    /// the Worker's own projection (`HadesCatalog.swift`, linked beside this file) adds the effects to what the
    /// installed Worker has just reported.
    private static func editorLayouts(_ journey: MountedPackParity, context: TrainerGameContext<TrainerPackGame>, model: TrainerPackModel) throws {
        func check(_ state: String, uses: Bool = false) {
            var effects = [["title", "currentTrait", "search"],
                           ["currentLevel", "setTraitLevel", "currentRarity", "setTraitRarity", "removeTrait"]]
            if uses { effects.append(["currentUses", "setTraitUses", "expireTrait"]) }
            journey.checkEditorLayouts(model, state: state, lines: [
                "currentEffects": effects,
                "chaosAcquisition": [["title", "chaosEncounters", "chaosRarity"], ["chaosBlessing", "chaosCurse", "acquireChaos"]],
                "exactAcquisition": [["title", "exactLevel", "exactRarity", "search"], ["exactSource", "exactTrait", "acquireExact"]]
            ])
        }
        check("detached")
        let detached = try JSONSerialization.jsonObject(with: JSONEncoder().encode(model.state!)) as! [String: Any]
        let pack = journey.home.appendingPathComponent("Library/Application Support/MacGamingTrainer/Modules/hades.pack")
        let projection = try HadesCatalog(directory: pack.appendingPathComponent("data")).packTraits(in: pack)
        // Its level makes the first removal name the boon, the longest button of the row.
        let effects: [[String: Any]] = [
            ["instanceId": "boon", "name": "AphroditeSecondaryTrait", "rarity": "Rare", "level": 3, "canEdit": true, "canRemove": true],
            ["instanceId": "temporary", "name": "TemporaryBlockExplodingChariotsTrait", "rarity": "Common", "level": 1,
             "canEdit": false, "canRemove": true, "canExpire": true, "remainingUses": 2, "canSetUses": true]
        ]
        for (state, effect) in [("effect", "boon"), ("effect-uses", "temporary")] {
            var report = detached
            report["connected"] = true
            projection.add(to: &report, receipt: ["connected": true, "heroReady": true, "target": ["heroId": "fixture"], "traits": effects],
                           selectedTraitID: effect)
            model.applyBackendPayload([WorkbenchState.payloadKey: report])
            journey.require(model.connected && model.state?.controls["currentTrait"]?.selected == .string(effect), "the projected effects were refused")
            check(state, uses: effect == "temporary")
        }
        model.refreshFromHost()
        journey.wait("the installed Worker's own detached report") {
            !context.session.currentStatus.busy && !model.connected && model.state?.choices("currentTrait").isEmpty == true
        }
    }

    private static func nativeShortcutLanes(_ journey: MountedPackParity, model: TrainerPackModel) {
        let viewport = CGFloat(760)
        let expanded = model.expandedSections.contains("values")
        model.expandedSections.insert("values")
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: viewport, height: 3000),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: TrainerPackGame.makeContent(model: model)
            .frame(width: viewport).environmentObject(journey.localization).trainerTheme(.standard))
        window.contentView = host
        let modifiers = HotkeyChord.controlModifier | HotkeyChord.optionModifier
            | HotkeyChord.shiftModifier | HotkeyChord.commandModifier
        let assignments: [(String, HotkeyChord)] = [
            ("spawnOlympian", .init(keyCode: 111, modifiers: modifiers, keyLabel: "F12")),
            ("spawnPickup", .init(keyCode: 65500, modifiers: 0, keyLabel: "")),
            ("moneyMultiplierEnabled", .init(keyCode: 103, modifiers: modifiers, keyLabel: "F11")),
            ("resourceMultiplierEnabled", .init(keyCode: 65501, modifiers: 0, keyLabel: "")),
            ("boonRarityEnabled", .init(keyCode: 109, modifiers: modifiers, keyLabel: "F10"))
        ]
        let ids = assignments.map(\.0) + ["spawnSpecial"]
        let old = ids.map { ($0, model.shortcuts.store.chord(.init(rawValue: $0))) }
        defer {
            for (id, chord) in old { journey.require(model.setShortcut(id, chord: chord) == .applied, "restore shortcut " + id) }
            if !expanded { model.expandedSections.remove("values") }
            window.close()
            journey.changeLanguage(.en)
        }
        for (id, chord) in assignments {
            journey.require(model.setShortcut(id, chord: chord) == .applied, "set native layout chord " + id)
        }
        let rewards = ["rewardOlympian", "rewardPickup", "rewardSpecial"].map { "trainer.input." + $0 }
        let fieldIDs = ["moneyMultiplier", "resourceMultiplier", "trainer.metric.damageMultiplier"]
        func bounds(_ view: NSView) -> NSRect { view.convert(view.bounds, to: nil) }
        func rewardEdges() -> [CGFloat] {
            rewards.compactMap { journey.popup($0, in: host).map { bounds($0).maxX } }
        }
        for language in [TrainerPresentationLanguage.en, .zhCN] {
            journey.changeLanguage(language)
            journey.wait("760pt bilingual native reward and multiplier controls") {
                host.layoutSubtreeIfNeeded()
                return rewardEdges().count == 3 && fieldIDs.allSatisfy { journey.field($0, in: host) != nil }
            }
            let fields = fieldIDs.map { journey.field($0, in: host)! }
            let edges = rewardEdges()
            journey.require(edges.max()! - edges.min()! <= 1.5
                            && abs(bounds(fields[0]).maxX - bounds(fields[1]).maxX) <= 1.5,
                            "reward or multiplier badge lanes are misaligned in " + language.rawValue)
            for field in fields {
                let font = field.font ?? NSFont.systemFont(ofSize: NSFont.systemFontSize)
                let width = ("9999.99" as NSString).size(withAttributes: [.font: font]).width
                journey.require(field.bounds.width >= ceil(width) + 8, "percent digits are clipped in " + language.rawValue)
            }
            let visible = window.convertToScreen(bounds(host)).insetBy(dx: -1, dy: -1)
            let controls = nativeAccessibilityControls(host)
            let damage = model.workbench.sections.flatMap(\.groups).compactMap { group -> [GamePackWorkbench.Metric]? in
                if case .metrics(let values, _, _) = group { return values }
                return nil
            }.flatMap { $0 }.first { $0.id == "damageMultiplier" }!
            let multipliers = ["moneyMultiplierEnabled", "resourceMultiplierEnabled"].map { id in
                model.workbench.rows.first { $0.id == id }!
            }
            let damageResetTitle = journey.localization.string(damage.resetTitle!, arguments: [journey.localization.string(damage.title)])
            journey.require(!controls.contains { $0.identifier == damageResetTitle },
                            "metric card reset action must stay in secondary context menu: " + damageResetTitle)
            let resetTitles = multipliers.map {
                journey.localization.string($0.multiplier!.resetTitle!, arguments: [journey.localization.string($0.title)])
            }
            for id in resetTitles + ["trainer.option.forceLegendary", "trainer.option.forceDuo"] {
                guard let control = controls.first(where: { $0.identifier == id }), !control.frame.isEmpty else {
                    journey.fail("native rarity/reset control missing: " + id)
                }
                journey.require(control.frame.minX >= visible.minX && control.frame.maxX <= visible.maxX,
                                "native rarity/reset control is clipped: " + id)
            }
        }
        let bound = rewardEdges()
        journey.require(model.setShortcut("spawnOlympian", chord: .init(keyCode: 65502, modifiers: 0, keyLabel: "")) == .applied
                        && model.setShortcut("spawnSpecial", chord: .init(keyCode: 65503, modifiers: 0, keyLabel: "")) == .applied,
                        "clear last visible reward badges")
        journey.wait("unbound reward family released its independent reserved lane") {
            host.layoutSubtreeIfNeeded()
            let unbound = rewardEdges()
            return unbound.count == 3 && zip(unbound, bound).allSatisfy { $0 > $1 + 1.5 }
                && unbound.max()! - unbound.min()! <= 1.5
        }
    }

    private static func inventoryAndRecovery(_ journey: MountedPackParity, context: TrainerGameContext<TrainerPackGame>, model: TrainerPackModel) throws {
        let directory = journey.home.appendingPathComponent("Library/Application Support/Supergiant Games/Hades")
        let marker = directory.appendingPathComponent("activeProfile")
        let originalMarker = try Data(contentsOf: marker)
        let validator = directory.appendingPathComponent("Profile1.v.sav")
        let source = directory.appendingPathComponent("Profile1.sav")
        let target = directory.appendingPathComponent("Profile3.sav")
        let sourceDigest = try GamePackValidator.sha256Hex(fileAt: source)
        let targetDigest = try GamePackValidator.sha256Hex(fileAt: target)
        let icons = (model.workbench.management?.saveEditor?.icons ?? [:]).mapValues { TrainerSemanticIcon.declared($0) }
        func open(_ id: String) -> (TrainerSaveEditorModel, NSWindow, NSView) {
            let save = model.makeSaveEditorModel()
            let tool = context.toolWindows.open(id: id, title: journey.localization.string("host.saveEditor.title"),
                                                localization: journey.localization, theme: .standard) {
                save.windowContent(domainIcons: icons)
            }
            return (save, tool, tool.contentView!)
        }
        func close(_ save: TrainerSaveEditorModel, _ tool: NSWindow) {
            // A dismissed recovery reads the saves again, and a busy window does not close.
            journey.wait("the Save workspace is idle") { !save.busy }
            tool.performClose(nil)
            journey.wait("the real Save workspace closes") { save.workspaceID == nil && !context.session.currentStatus.busy && !tool.isVisible }
        }
        func press(_ key: String, in root: NSView) {
            let title = journey.localization.string(key)
            journey.wait("native recovery control " + title) {
                root.layoutSubtreeIfNeeded()
                return namedNativeControl(root, role: "AXButton", name: title)?.enabled == true
            }
            journey.require(namedNativeControl(root, role: "AXButton", name: title)?.press() == true, "could not press " + title)
        }

        // A genuine validation marker selects the current checkpoint, not the
        // first lexical file. Inventory refresh must not replace a loaded document.
        let (checkpoint, checkpointWindow, _) = open("hades-pack-checkpoint")
        journey.wait("authoritative Hades checkpoint opens", timeout: 20) {
            checkpoint.source?.relativePath == "Profile1_Temp.sav" && !checkpoint.busy && !checkpoint.queryLoading
        }
        let workspace = checkpoint.workspaceID
        journey.require(checkpoint.selectedTargetID == "main/Profile1_Temp.sav", "default target did not follow checkpoint")
        checkpoint.selectTarget("main/Profile2.sav", baseline: checkpoint.baselineGeneration)
        journey.wait("checkpoint retargeted separately") { checkpoint.selectedTargetID == "main/Profile2.sav" && !checkpoint.busy }
        try FileManager.default.removeItem(at: validator)
        checkpoint.refreshInventory()
        journey.wait("refreshed inventory settles") { !checkpoint.busy }
        journey.require(checkpoint.workspaceID == workspace && checkpoint.source?.relativePath == "Profile1_Temp.sav"
                        && checkpoint.selectedTargetID == "main/Profile2.sav", "inventory refresh displaced a loaded checkpoint")
        close(checkpoint, checkpointWindow)

        // A nonempty inventory is not authority to select a save.
        try FileManager.default.removeItem(at: marker)
        let (manual, manualWindow, _) = open("hades-pack-manual-source")
        journey.wait("real inventoried manual source") { manual.sources.count == 3 && !manual.busy }
        journey.require(manual.workspaceID == nil && manual.selectedSourceID.isEmpty && !manual.canApply,
                        "the first readable file was implicitly selected without an active marker")
        manual.selectedSourceID = "main/Profile1.sav"
        journey.wait("explicit source selection opens the document") {
            manual.source?.relativePath == "Profile1.sav" && !manual.busy && !manual.queryLoading
        }
        manual.selectDomain("resources")
        journey.wait("actual source A's resource row") {
            !manual.queryLoading && !manual.busy && manual.rows.contains { $0.id == "resource:MetaPoints" }
        }
        let firstRow = manual.rows.first { $0.id == "resource:MetaPoints" }!
        let secondFile = directory.appendingPathComponent("Profile2.sav")
        let secondBytes = try Data(contentsOf: secondFile)
        manual.updateTextDraft("unfinished before refused read", row: firstRow, workspace: manual.workspaceID)
        let loaded = manual.workspaceID
        func approveRead() {
            journey.wait("source change needs explicit discard approval") { manual.confirmingRead }
            journey.answer("host.saveEditor.read", on: manualWindow)
        }
        try Data("deliberately unreadable source".utf8).write(to: secondFile)
        manual.selectedSourceID = "main/Profile2.sav"
        approveRead()
        journey.wait("actual unreadable source refused") { !manual.busy && manual.failures["open"] != nil }
        journey.require(manual.workspaceID == loaded && manual.source?.relativePath == "Profile1.sav"
                        && manual.selectedSourceID == "main/Profile1.sav"
                        && manual.textDraft(firstRow) == "unfinished before refused read",
                        "failed native read lost old source or unstaged draft")
        try secondBytes.write(to: secondFile)
        manual.selectedSourceID = "main/Profile2.sav"
        approveRead()
        journey.wait("explicit retry opens repaired source B") {
            manual.source?.relativePath == "Profile2.sav" && !manual.busy && !manual.queryLoading && !manual.hasUnsavedDrafts
        }
        close(manual, manualWindow)

        // A damaged active file is likewise not permission to open a different
        // healthy file. The actual recovery UI must make source and destination explicit.
        var damagedMarker = originalMarker
        damagedMarker[damagedMarker.count - 1] = 0x33
        try damagedMarker.write(to: marker)
        let (recovery, recoveryWindow, nativeRoot) = open("hades-pack-recovery")
        journey.wait("actual damaged Hades inventory", timeout: 20) {
            !recovery.busy && recovery.recoveryTargets.map(\.id) == ["main/Profile3.sav"]
        }
        journey.require(recovery.workspaceID == nil && recovery.selectedSourceID.isEmpty && recovery.canChooseRepair,
                        "the damaged active save silently selected a different file")
        journey.require(recovery.sourceIssues.contains { $0.id == "main/Profile3.sav" &&
                            $0.presentation.key == "hades.saveEditor.error.checksumMismatch" }, "native damaged-source diagnosis missing")
        press("host.saveEditor.recovery.title", in: nativeRoot)
        journey.wait("native recovery sheet opens") { recoveryWindow.attachedSheet?.contentView != nil }
        let sheet = recoveryWindow.attachedSheet!.contentView!
        journey.require(recovery.repairSourceID.isEmpty && recovery.repairTargetID.isEmpty && !recovery.canPreviewRepair,
                        "recovery chose a source/destination without consent")
        recovery.selectRepairSource("main/Profile1.sav")
        journey.require(!recovery.canPreviewRepair, "recovery admitted a partial selection")
        recovery.selectRepairTarget("main/Profile3.sav")
        press("host.saveEditor.recovery.preview", in: sheet)
        journey.wait("actual native recovery preview", timeout: 35) { !recovery.busy && recovery.repairPlan != nil }
        journey.require(recovery.repairPlan?.sourceSHA256 == sourceDigest && recovery.repairPlan?.targetSHA256 == targetDigest,
                        "the actual recovery receipt did not bind the two files")
        press("host.saveEditor.recovery.confirm", in: sheet)
        journey.wait("verified native recovery", timeout: 35) { !recovery.busy && recovery.repairReceipt != nil }
        let receipt = recovery.repairReceipt!
        let whole = journey.localization.string("host.saveEditor.recovery.wholeSetRestore")
        journey.wait("native recovery receipt explains backup scope") {
            sheet.layoutSubtreeIfNeeded()
            return namedNativeControl(sheet, role: "AXStaticText", name: whole) != nil
        }
        journey.require(receipt.plan.sourceSHA256 == sourceDigest && receipt.plan.targetSHA256 == targetDigest,
                        "recovery receipt changed file identity")
        let installedDigest = try GamePackValidator.sha256Hex(fileAt: target)
        journey.require(installedDigest == sourceDigest, "verified recovery installed different bytes")
        try Data(receipt.previousSnapshotID.utf8).write(to: journey.home.appendingPathComponent("hades-pack-recovery-id"))
        press("host.done", in: sheet)
        journey.wait("recovery receipt dismissed") { recoveryWindow.attachedSheet == nil }
        close(recovery, recoveryWindow)
        try originalMarker.write(to: marker)

        // Application exit adopts an existing close question. Approval in
        // one window cannot discard its draft until every window agrees.
        let (first, firstWindow, _) = open("hades-pack-a-vote")
        journey.wait("first vote document ready") { first.canEditRows && !first.busy && !first.queryLoading }
        let (later, laterWindow, _) = open("hades-pack-z-vote")
        journey.wait("second vote document ready") { later.canEditRows && !later.busy && !later.queryLoading }
        first.selectDomain("resources")
        journey.wait("first vote resource row") {
            !first.busy && !first.queryLoading && first.rows.contains { $0.id == "resource:MetaPoints" }
        }
        later.selectDomain("resources")
        journey.wait("second vote resource row") {
            !later.busy && !later.queryLoading && later.rows.contains { $0.id == "resource:MetaPoints" }
        }
        let a = first.rows.first { $0.id == "resource:MetaPoints" }!
        let b = later.rows.first { $0.id == "resource:MetaPoints" }!
        first.updateTextDraft("first unsent draft", row: a, workspace: first.workspaceID)
        later.updateTextDraft("second unsent draft", row: b, workspace: later.workspaceID)
        func vote(_ key: String, editor: TrainerSaveEditorModel, window: NSWindow) {
            journey.wait("native close vote for " + key) { editor.confirmingClose }
            journey.answer("host.saveEditor.discardPrompt." + key, on: window)
        }
        firstWindow.performClose(nil)
        journey.wait("first existing native close question") { first.confirmingClose }
        var unanimous: Bool?
        context.toolWindows.approveApplicationClose(keeping: [:]) { unanimous = $0 != nil }
        vote("discard", editor: first, window: firstWindow)
        vote("keep", editor: later, window: laterWindow)
        journey.wait("later veto leaves both native windows") { unanimous == false && !first.confirmingClose && !later.confirmingClose }
        journey.require(firstWindow.isVisible && laterWindow.isVisible && first.textDraft(a) == "first unsent draft"
                        && later.textDraft(b) == "second unsent draft",
                        "one approval or later veto discarded an unapproved physical document")
        firstWindow.performClose(nil)
        vote("discard", editor: first, window: firstWindow)
        journey.wait("explicit first close releases workspace") { first.workspaceID == nil && !firstWindow.isVisible && !context.session.currentStatus.busy }
        laterWindow.performClose(nil)
        vote("discard", editor: later, window: laterWindow)
        journey.wait("explicit second close releases workspace") { later.workspaceID == nil && !laterWindow.isVisible && !context.session.currentStatus.busy }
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
        journey.answer("host.saveEditor.discardPrompt.keep", on: sheet)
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
        // The balance shares its name with the amounts gained and spent.
        journey.type("123", in: row.name, root: nativeRoot, showing: "12")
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
