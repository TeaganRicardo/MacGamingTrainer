import AppKit
import Foundation
import SwiftUI
import TrainerCore

/// Mount the same signed independent pack and actual Worker in private HOME.
/// No game is launched, patched, attached or required by this journey.
@MainActor
enum DemonicMahjongPackParity: MountedPackParityOwner {
    static func run(_ journey: MountedPackParity) throws {
        let context = journey.context("demonic_mahjong"), model = context.model
        let workbench = model.workbench
        let identity = context.identity, appearance = identity.presentation()
        journey.require(identity.descriptor.displayName == "Demonic Mahjong" && appearance.sidebarIcon(displayScale: 1) != nil,
                        "declared Demonic Mahjong identity lost its real sidebar icon")
        let theme = TrainerTheme.standard
        func headerHeight(_ width: CGFloat) -> CGFloat {
            let token = TrainerTextToken(key: "host.connectGame")
            let card = TrainerSidebarCard(descriptor: identity.descriptor, presentation: appearance,
                connected: false, busy: false, targetRunning: false, operationToken: token,
                statusToken: token, detailToken: token, selected: false) { EmptyView() }
                .frame(width: width).trainerTheme(theme).environmentObject(journey.localization)
            return NSHostingView(rootView: card).fittingSize.height
        }
        let normalHeader = headerHeight(theme.sidebarWidth - 2 * theme.sidebarPadding)
        let wideHeader = headerHeight(theme.sidebarWidth * 2)
        journey.require(wideHeader > 0 && normalHeader == wideHeader, "sidebar header wraps at product sidebar width")

        func value(_ id: String) -> BackendValue? { model.state?.controls[id]?.value }
        func metric(_ id: String) -> GamePackWorkbench.Metric {
            for section in workbench.sections {
                for group in section.groups {
                    if case .metrics(let cards, _, _) = group,
                       let found = cards.first(where: { $0.id == id }) { return found }
                }
            }
            journey.fail("missing metric " + id)
        }
        func settled(_ label: String, _ result: () -> Bool) {
            journey.wait(label) { !context.session.currentStatus.busy && result() }
        }
        journey.require(workbench.sections.map(\.id) == ["values","common","match","inventory","tiles","progression","management"],
                        "declared section ordering changed")
        let expectedSlots: [String?] = [
            "infiniteHealth", "infiniteSoul", "infiniteGold", "keepOfferings", "opponentNoScore", "freeMetaPurchases",
            "decreaseGameSpeed", "increaseGameSpeed", "clearCorpsePoison", "refreshShop",
            "infiniteAltarRerolls", "forceAltarReroll", "disableAll"
        ]
        journey.require(workbench.shortcuts?.slots == expectedSlots &&
                        model.shortcuts.entries.map { $0.action.rawValue } == expectedSlots.compactMap { $0 },
                        "declared shortcut slot order changed")
        for id in ["coinMultiplier", "scoreMultiplier", "independentMultiplier", "finalScoreMultiplier"] {
            let card = metric(id)
            journey.require(card.style == .percent && card.resetTitle == "demonicMahjong.stat.resetMultiplier" &&
                            value(id)?.number == 1 && model.state?.controls[id]?.readback?.kind == .setting &&
                            model.state?.controls[id]?.readback?.value == nil,
                            "detached multiplier card lost resetTitle or setting readback: " + id)
        }
        journey.require(!model.connected && context.canOpenSaveManagementFromHost,
                        "stopped Save management depends on live gameplay")
        let live = ["health","maxHealth","soul","maxSoul","coins","merit","essence","playerScore",
                    "opponentScore","drawsRemaining","winSlots","spiritSlots","offeringSlots"]
        journey.require(live.allSatisfy { model.reading($0) == nil }, "detached module fabricated gameplay readings")
        let effects = ["infiniteHealth","infiniteSoul","infiniteGold","keepOfferings","freeMetaPurchases",
                       "infiniteAltarRerolls","oneHealthChallenge","opponentNoScore"]
        journey.require(effects.allSatisfy { model.state?.controls[$0]?.active != true && model.state?.controls[$0]?.binding == nil },
                        "detached guard obtained a physical owner")
        let editors = workbench.editors.flatMap(\.inputs).filter { $0.kind == .choice }.map(\.id)
        journey.require(editors.allSatisfy { model.state?.choices($0).isEmpty != false },
                        "detached editor retained review examples rather than actual catalog choices")
        let configurable = Set(effects.filter { $0 != "oneHealthChallenge" } + ["gameSpeed"])
        for row in workbench.rows where !configurable.contains(row.id) {
            journey.require(model.state?.controls[row.id]?.binding == nil && model.unavailableReason(row) != nil,
                            "detached action acquired an owner: " + row.id)
        }
        let retired = ["setSpiritLevel","spiritLevelInput","setDeckTileSpirit","setDeckTileVariant","deckTileSpirit","deckTileVariant"]
        journey.require(retired.allSatisfy { model.state?.controls[$0] == nil }, "retired unproved controls reappeared")
        journey.require(value("gameSpeed")?.number == 1 && model.state?.controls["gameSpeed"]?.readback?.kind == .setting &&
                        model.state?.controls["gameSpeed"]?.readback?.value == nil,
                        "detached speed is not configured-only")

        journey.type("150", in: "trainer.speed.gameSpeed.field")
        settled("actual detached 150% speed target") {
            value("gameSpeed")?.number == 1.5 && model.state?.controls["gameSpeed"]?.readback?.kind == .setting &&
                model.state?.controls["gameSpeed"]?.readback?.value == nil
        }
        journey.require(!model.connected, "offline speed intent connected the game")
        var deferredOn = false
        model.performShortcut("infiniteHealth", play: { if case .deferred = $0 { deferredOn = true } })
        settled("ordinary guard shortcut is deferred when detached ON") {
            deferredOn && value("infiniteHealth") == .bool(true) && model.state?.controls["infiniteHealth"]?.active != true &&
                model.state?.controls["infiniteHealth"]?.binding == nil
        }
        var disabledOff = false
        model.performShortcut("infiniteHealth", play: { if case .disabled = $0 { disabledOff = true } })
        settled("detached toggle OFF reports disabled feedback") {
            disabledOff && value("infiniteHealth") == .bool(false)
        }
        journey.press("trainer.toggle.infiniteHealth")
        settled("ordinary guard is configured only when detached") {
            value("infiniteHealth") == .bool(true) && model.state?.controls["infiniteHealth"]?.active != true &&
                model.state?.controls["infiniteHealth"]?.binding == nil
        }
        var saved = false
        model.saveProfile("Mahjong mounted speed") { saved = $0 }
        settled("actual detached preference saved") { saved }
        model.disableAll()
        settled("Disable All clears detached preferences") { value("gameSpeed")?.number == 1 && value("infiniteHealth") == .bool(false) }
        model.loadProfile("Mahjong mounted speed")
        settled("restored preference remains deferred") {
            value("gameSpeed")?.number == 1.5 && model.state?.controls["gameSpeed"]?.readback?.value == nil &&
                value("infiniteHealth") == .bool(true) && model.state?.controls["infiniteHealth"]?.active != true
        }
        model.disableAll()
        settled("neutral preferences before quit") { value("gameSpeed")?.number == 1 && value("infiniteHealth") == .bool(false) }

        model.runDiagnostics()
        settled("actual Demonic Mahjong diagnostics inventory") { model.management.checks.count == 3 }
        verifySearch(journey, context: context, model: model)

        // Same generic Core compound cards, not a second module-drawn UI.
        journey.checkEditorLayouts(model, state: "detached", lines: [
            // No current physical subject: the conditional growth/charge and
            // hand attachment rows are intentionally absent when detached.
            "spiritEditor": [["title","spiritInstance"], ["spiritReplacement","replaceSpirit","removeSpirit"]],
            "relicEditor": [["title","relicInstance"], ["relicReplacement","replaceRelic","removeRelic"]],
            "offeringEditor": [["title","offeringInstance"], ["offeringReplacement","replaceOffering","removeOffering"]],
            "handTileEditor": [["title","handTileInstance"], ["handTileKind","replaceHandTile","removeHandTile"]],
            "deckTileEditor": [["title","deckTileInstance"], ["deckTileKind","replaceDeckTile","removeDeckTile"]],
            "characterEditor": [["title","characterLevelSubject"],
                                ["characterLevel","setCharacterLevel","activeSkillLevel","setActiveSkillLevel","passiveSkillLevel","setPassiveSkillLevel"]],
            "talentEditor": [["title","talentSubject"], ["talentLevel","setTalentLevel","unlockTalent"]],
            "spiritCollectionEditor": [["title","unlockSpiritCollectionChoice"], ["unlockSpiritCollection","unlockSpiritAvailability"]],
            "relicCollectionEditor": [["title","unlockRelicCollectionChoice"], ["unlockRelicCollection","unlockRelicAvailability"]]
        ])
        try captureIfRequested(journey, model: model)
        try save(journey, context: context, model: model)
    }

    /// Optional screenshots of the same real Core page during this mounted
    /// journey. Never create a second fixture run or use review examples.
    private static func captureIfRequested(_ journey: MountedPackParity, model: TrainerPackModel) throws {
        guard let path = ProcessInfo.processInfo.environment["MGT_MAHJONG_CAPTURE_DIR"] else { return }
        let root = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let previous = model.expandedSections
        model.expandedSections.formUnion(model.workbench.sections.map(\.id))
        defer { model.expandedSections = previous; journey.changeLanguage(.en) }
        for (language, name) in [(TrainerPresentationLanguage.en, "en"), (.zhCN, "zh-CN")] {
            journey.changeLanguage(language)
            let width: CGFloat = 843
            let host = NSHostingView(rootView: TrainerPackView(model: model).frame(width: width)
                .environmentObject(journey.localization).trainerTheme(.standard))
            host.sizingOptions = []
            let window = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: width, height: 4000),
                                  styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: .darkAqua)
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            let height = ceil(host.fittingSize.height)
            window.setContentSize(NSSize(width: width, height: height))
            host.layoutSubtreeIfNeeded()
            guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
                window.contentView = nil; window.close(); continue
            }
            host.cacheDisplay(in: host.bounds, to: bitmap)
            if let png = bitmap.representation(using: .png, properties: [:]) {
                try png.write(to: root.appendingPathComponent("DemonicMahjong-\(name).png"))
            }
            window.contentView = nil; window.close()
        }
    }

    private static func save(_ journey: MountedPackParity, context: TrainerPackContext,
                             model: TrainerPackModel) throws {
        let root = journey.home.appendingPathComponent("Library/Application Support/Steam/userdata")
        let first = "10001/3444020/remote/Slot0.json", sibling = "10001/3444020/remote/Slot1.json"
        let source = root.appendingPathComponent(first), other = root.appendingPathComponent(sibling)
        let original = try Data(contentsOf: source), siblingOriginal = try Data(contentsOf: other)
        let editor = model.makeSaveEditorModel()
        editor.open(language: .en)
        journey.wait("actual independent Save inventory", timeout: 20) { !editor.busy && editor.sources.count == 2 }
        journey.require(Set(editor.sources.map(\.relativePath)) == [first,sibling] && editor.workspaceID == nil && editor.selectedSourceID.isEmpty,
                        "one rotating physical save was guessed before user selection")
        let member = "steam/" + first
        editor.selectedSourceID = member
        editor.openSelection() // Offscreen fixture drives the same action as the native picker onChange.
        journey.wait("chosen current physical member opens", timeout: 20) {
            editor.source?.relativePath == first && editor.workspaceID != nil && !editor.busy && !editor.queryLoading
        }
        editor.selectTarget(member, baseline: editor.baselineGeneration)
        journey.wait("same physical target selected") { editor.selectedTargetID == member && !editor.busy }
        editor.selectDomain("progression")
        journey.wait("actual Merit and Essence readback") {
            !editor.queryLoading && editor.rows.contains { $0.id == "merit" && $0.name == "Merit" && $0.displayValue == "25" && $0.editable }
        }
        journey.changeLanguage(.zhCN)
        editor.setLanguage(.zhCN)
        journey.wait("same bilingual Merit row") {
            !editor.queryLoading && editor.rows.contains { $0.id == "merit" && $0.name == "修为" && $0.displayValue == "25" }
        }
        guard let row = editor.rows.first(where: { $0.id == "merit" }) else { journey.fail("actual Merit row missing") }
        var staged: Bool?
        editor.stage(row.id, operation: "set", value: 503, workspace: editor.workspaceID,
                     baseline: row.baselineGeneration, accepted: { staged = $0 })
        journey.wait("stopped physical Save preview") { staged == true && editor.review.count == 1 && editor.canApply }
        let preview = try Data(contentsOf: source)
        journey.require(preview == original, "Save preview wrote disk")
        editor.apply(baseline: editor.baselineGeneration)
        journey.wait("verified exact stopped Save receipt", timeout: 20) {
            editor.receipt?.verified == true && !editor.busy && !editor.queryLoading
        }
        journey.require(editor.receipt?.hot == false && editor.receipt?.runtimeReloaded == false &&
                        editor.receipt?.target.id == member && editor.receipt?.previousSnapshotId != nil,
                        "disk receipt claimed live reload or omitted prior snapshot")
        let siblingAfter = try Data(contentsOf: other)
        journey.require(siblingAfter == siblingOriginal, "editing one Save changed sibling")
        journey.wait("same physical Merit readback") {
            editor.rows.contains { $0.id == "merit" && $0.displayValue == "503" && $0.editable }
        }
        editor.close()
        journey.wait("actual Save workspace retired") { editor.workspaceID == nil && !context.session.currentStatus.busy }
        journey.changeLanguage(.en)
    }

    private static func verifySearch(_ journey: MountedPackParity, context: TrainerPackContext,
                                     model: TrainerPackModel) {
        guard let search = context.resolvedWorkbenchSearch(localization: journey.localization) else {
            journey.fail("no Demonic Mahjong Workbench catalog")
        }
        let localization = journey.localization
        for language in TrainerPresentationLanguage.allCases {
            journey.changeLanguage(language)
            let alternate: TrainerPresentationLanguage = language == .en ? .zhCN : .en
            let entries = search.search("", localization)
            let ids = entries.map(\.id)
            journey.require(Set(ids).count == ids.count && entries.allSatisfy(\.canNavigate),
                            "duplicate or non-navigable workbench search destination")
            journey.require(search.search("speedhack", localization).contains { $0.id == "control.gameSpeed" },
                            "speedhack alias missing from search")
            journey.require(search.search("随机事件", localization).contains { $0.id == "control.nextEvent" },
                            "nextEvent Chinese alias missing from search")
            MountedPackParity.checkManagementSearch(search, context: context, localization: localization,
                alternate: alternate, expected: ["refreshStatus", "saveEditor", "saveManagement", "disableAll",
                                                "profiles", "shortcuts", "log", "diagnostics", "logHistory",
                                                "clearLogs", "maintenance.prepare", "maintenance.restore"])
        }
        journey.changeLanguage(.en)
        guard let multiplier = search.search("", localization).first(where: { $0.id == "control.coinMultiplier" }) else {
            journey.fail("missing collapsed coinMultiplier search destination")
        }
        model.expandedSections.remove("values")
        search.reveal(multiplier, navigate: { _ in })
        journey.require(model.expandedSections.contains("values"), "search did not expand collapsed values")
        model.expandedSections.remove("values")
    }
}
