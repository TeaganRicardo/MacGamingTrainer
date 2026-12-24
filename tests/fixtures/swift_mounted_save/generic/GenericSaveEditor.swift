@testable import TrainerCore

import AppKit
import CryptoKit
import Foundation
import SwiftUI

func fail(_ message: String) -> Never {
    fputs("FAIL: \(message)\n", stderr)
    exit(1)
}

func check(_ condition: @autoclosure () -> Bool, _ message: String) {
    if !condition() { fail(message) }
}

@MainActor
func pump(_ seconds: TimeInterval = 0.03) {
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
        if let event = NSApp.nextEvent(
            matching: .any,
            until: min(deadline, Date().addingTimeInterval(0.01)),
            inMode: .default,
            dequeue: true
        ) {
            NSApp.sendEvent(event)
        }
        NSApp.updateWindows()
    }
}

@MainActor
func wait(_ message: String, timeout: TimeInterval = 6.0, _ condition: () -> Bool) {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        pump(0.015)
        if condition() { return }
    }
    fail("Timeout: \(message)")
}

func fileDigest(_ url: URL) throws -> String {
    SHA256.hash(data: try Data(contentsOf: url)).map { String(format: "%02x", $0) }.joined()
}

func readCommands(at url: URL) -> [[String: Any]] {
    guard let raw = try? String(contentsOf: url, encoding: .utf8) else { return [] }
    return raw.split(separator: "\n").compactMap {
        try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any]
    }
}

@MainActor
@main struct CoreGenericSaveEditorMacOSMain {
    static func main() throws {
        let args = CommandLine.arguments
        guard args.count == 3 else { fail("expected Swift worker and manifest") }
        let workerURL = URL(fileURLWithPath: args[1])
        let manifestURL = URL(fileURLWithPath: args[2])
        let fixtureDir = manifestURL.deletingLastPathComponent()
        let commandLog = fixtureDir.appendingPathComponent("commands.jsonl")
        let savesDir = fixtureDir.appendingPathComponent("saves")
        let rollbackFlag = fixtureDir.appendingPathComponent("fail-rollback")
        let emptyRecoveryRollbackFlag = fixtureDir.appendingPathComponent("fail-rollback-empty")
        let runningFlag = fixtureDir.appendingPathComponent("target-running")
        let failOpenFlag = fixtureDir.appendingPathComponent("fail-open")
        let stageGate = fixtureDir.appendingPathComponent("hold-stage")

        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        app.finishLaunching()
        enableNativeAccessibility()

        let defaults = InMemoryDefaults()
        defaults.set(TrainerPresentationLanguage.en.rawValue, forKey: TrainerLocalizationStore.userDefaultsKey)
        let localization = TrainerLocalizationStore(defaults: defaults)
        localization.registerModulePresentation(prefix: "sampleJson.") { key, arguments, language in
            if key == "sampleJson.saveEditor.title" {
                return language == .zhCN ? "示例存档编辑器" : "Custom Sample Editor"
            }
            if key == "sampleJson.saveEditor.invalidGold", let value = arguments.first {
                return language == .zhCN ? "金币不能为 \(value)" : "Gold cannot be \(value)"
            }
            return key
        }

        let descriptor = GameModuleDescriptor(
            id: "reference_fixture",
            displayName: "Sample JSON Game",
            targetProcessName: "SampleJson",
            targetBundleIdentifier: "",
            expectedHostProtocolVersion: 6,
            expectedModuleProtocolVersion: 1,
            supportsSaveManagement: true
        )

        func makeSession() throws -> TrainerBackendSession {
            let process = BackendProcess(executableURL: workerURL, argumentsPrefix: [], forceKillDelay: 0.1)
            let session = TrainerBackendSession(client: BackendClient(process: process))
            try session.start(
                descriptor: descriptor,
                backendScriptURL: manifestURL,
                applyPayload: { _ in },
                resetGameState: {},
                log: { _ in }
            )
            return session
        }

        // Part 1: Full generic Core Save Editor UI & end-to-end backend round-trip.
        let session = try makeSession()
        let model = TrainerSaveEditorModel(session: session)
        model.pageSize = 1
        let windows = TrainerToolWindowStore()
        let window = windows.open(id: "core-generic-save-editor", title: "Save Editor", localization: localization, theme: .standard) {
            TrainerToolWindowContent(canClose: { !model.busy }, onClose: model.close) {
                TrainerSaveEditorView(model: model)
            }
        }
        wait("initial inventory & open & query completed") {
            model.workspaceID != nil && !model.busy && !model.queryLoading && !model.rows.isEmpty
        }
        let root = window.contentView!
        root.layoutSubtreeIfNeeded(); pump()

        func sharedDocumentCopyVisible() -> Bool {
            let source = localization.localized("host.saveEditor.readSourcePicker")
            let target = localization.localized("host.saveEditor.target")
            let refresh = localization.localized("host.saveEditor.refreshFiles")
            return namedNativeControl(root, role: "AXStaticText", name: source) != nil
                && namedNativeControl(root, role: "AXStaticText", name: target) != nil
                && nativeAccessibilityControls(root).contains { $0.identifier == refresh && $0.enabled }
        }
        check(sharedDocumentCopyVisible(), "shared English Save document labels missing")

        // Owner-complete paging: limit=1 returns whole owner.player (2 rows), total=3, nextOffset=2.
        check(model.rows.map(\.id) == ["player.heroName", "player.hardcore"],
              "expected owner-complete first page: \(model.rows.map(\.id))")
        check(model.total == 3 && model.nextOffset == 2 && model.canNextPage && !model.canPreviousPage,
              "unexpected pagination metrics")

        // Bilingual toggle updates domain titles & field labels without mutating target.
        let targetBeforeLang = readCommands(at: commandLog).filter { $0["command"] as? String == "save_editor_target" }.count
        localization.language = .zhCN
        wait("Chinese language updated domain & row labels") {
            model.domains.first?.title == "常规" && model.rows.first?.name == "角色名称"
        }
        wait("shared Chinese Save document labels visible") { sharedDocumentCopyVisible() }
        check(readCommands(at: commandLog).filter { $0["command"] as? String == "save_editor_target" }.count == targetBeforeLang,
              "language switch unexpectedly called save_editor_target")
        localization.language = .en
        wait("English language restored") {
            model.domains.first?.title == "General" && model.rows.first?.name == "Hero Name"
        }

        // Owner-complete Next & Previous page via Accessibility buttons.
        let nextTitle = localization.localized("host.saveEditor.next")
        let prevTitle = localization.localized("host.saveEditor.previous")
        guard let nextBtn = namedNativeControl(root, role: "AXButton", name: nextTitle),
              nextBtn.enabled, nextBtn.press() else { fail("next page button missing/disabled") }
        wait("second page loaded player.difficulty") {
            !model.queryLoading && model.offset == 2 && model.rows.map(\.id) == ["player.difficulty"]
        }
        check(model.canPreviousPage && !model.canNextPage, "unexpected second-page flags")
        guard let prevBtn = namedNativeControl(root, role: "AXButton", name: prevTitle),
              prevBtn.enabled, prevBtn.press() else { fail("previous page button missing/disabled") }
        wait("previous page returned to offset 0") {
            !model.queryLoading && model.offset == 0 && model.rows.count == 2
        }

        // Toggle boolean AXCheckBox ("Hardcore Mode").
        guard let hardcoreToggle = namedNativeControl(root, role: "AXCheckBox", name: "Hardcore Mode"),
              hardcoreToggle.press() else { fail("Hardcore Mode switch missing") }
        wait("Hardcore Mode staged") { !model.busy && model.review.count == 1 }

        // Restore standard page size before switching to Inventory & Advanced categories.
        model.pageSize = TrainerSaveEditorModel.pageSize

        // Select Inventory category, test bounds rejection, then valid integer commitText.
        model.selectDomain("inventory")
        wait("inventory domain loaded") {
            !model.queryLoading && model.selectedDomainID == "inventory" && model.rows.contains { $0.id == "inventory.gold" }
        }
        let speed = model.rows.first { $0.id == "inventory.speed" }!
        check(speed.editorText(speed.value) == "125%", "reference speed must retain its encoded 1.25 value")
        let stageCount = { readCommands(at: commandLog).filter { $0["command"] as? String == "save_editor_stage" }.count }
        let beforePercent = stageCount()
        _ = model.commitText(speed, text: "1.5×", workspace: model.workspaceID)
        check(model.hasFailedDraft(speed) && stageCount() == beforePercent
              && model.failures[speed.id] == TrainerTextToken(key: "host.percent.legacyFactor", arguments: ["150"]),
              "factor notation must suggest 150% without sending a stage request")
        check(model.commitText(speed, text: "１５０％", workspace: model.workspaceID) == "150%",
              "structured percent did not canonicalize")
        wait("percent staged once") {
            !model.busy && stageCount() == beforePercent + 1 &&
                model.review.actions.contains { $0.id == speed.id && $0.before == "125%" && $0.after == "150%" }
        }
        model.unstage(speed.id, baseline: speed.baselineGeneration)
        wait("percent unstaged") { !model.busy && model.review.count == 1 }
        let goldRow = model.rows.first { $0.id == "inventory.gold" }!
        let rejectedOut = model.commitText(goldRow, text: "1500", workspace: model.workspaceID)
        check(rejectedOut == "1500" && model.hasFailedDraft(goldRow) && model.failures["inventory.gold"] != nil,
              "out-of-bounds integer was not rejected")
        _ = model.commitText(goldRow, text: "650", workspace: model.workspaceID)
        wait("Gold staged cleanly") {
            !model.busy && model.review.count == 2 && !model.hasFailedDraft(goldRow)
        }

        // Unset boolean & scalar inline controls: unset optional fields render toggle and text field cleanly.
        root.layoutSubtreeIfNeeded(); pump()
        guard let bonusFlagToggle = namedNativeControl(root, role: "AXCheckBox", name: "Bonus Flag"),
              bonusFlagToggle.enabled else { fail("unset boolean Bonus Flag toggle missing") }
        let bonusPointsRow = model.rows.first { $0.id == "inventory.bonusPoints" }!
        check(bonusPointsRow.value == nil && bonusPointsRow.displayValue == "∅",
              "expected Bonus Points to start unset")
        _ = model.commitText(bonusPointsRow, text: "999", workspace: model.workspaceID)
        check(model.hasFailedDraft(bonusPointsRow), "out-of-bounds unset scalar was not rejected")
        _ = model.commitText(bonusPointsRow, text: "42", workspace: model.workspaceID)
        wait("unset scalar staged cleanly") {
            !model.busy && model.review.count == 3 && !model.hasFailedDraft(bonusPointsRow)
        }
        check(bonusFlagToggle.press(), "failed to press unset Bonus Flag toggle")
        wait("unset boolean staged cleanly") { !model.busy && model.review.count == 4 }
        let bonusFlagRow = model.rows.first { $0.id == "inventory.bonusFlag" }!
        model.unstage(bonusFlagRow.id, baseline: bonusFlagRow.baselineGeneration)
        wait("bonusFlag unstaged cleanly") { !model.busy && model.review.count == 3 }
        model.unstage(bonusPointsRow.id, baseline: bonusPointsRow.baselineGeneration)
        wait("bonusPoints unstaged back to baseline count") { !model.busy && model.review.count == 2 }

        // Switch to Advanced category: verify unknown discovered field has unknown-impact warning and is editable!
        model.selectDomain("advanced")
        wait("advanced domain loaded") {
            !model.queryLoading && model.rows.contains { $0.id == "discovered:customStats/luckyCharm" }
        }
        root.layoutSubtreeIfNeeded(); pump()
        let luckyRow = model.rows.first { $0.id == "discovered:customStats/luckyCharm" }!
        check(luckyRow.editable && (luckyRow.warning?.lowercased().contains("unknown") == true),
              "unknown discovered field missing editable flag or warning")
        check(nativeAccessibilityControls(root).contains {
            $0.role == "AXStaticText" && ($0.text?.lowercased().contains("unknown") == true)
        }, "unknown-impact warning must be visible before editing, without hover")
        guard let charmToggle = namedNativeControl(root, role: "AXCheckBox", name: "luckyCharm"),
              charmToggle.help?.lowercased().contains("unknown") == true,
              charmToggle.press() else { fail("unknown boolean field switch missing or missing AXHelp") }
        wait("unknown field staged") { !model.busy && model.review.count == 3 }

        // Verify overflow unset button on discovered:ephemeral.
        check(nativeAccessibilityControls(root).contains {
            $0.identifier == "trainer.more"
                && ($0.role == "AXMenuButton" || $0.role == "AXPopUpButton")
        }, "overflow unset menu missing")
        let ephemeralRow = model.rows.first { $0.id == "discovered:ephemeral" }!
        model.stage(ephemeralRow.id, operation: "unset", workspace: model.workspaceID, baseline: ephemeralRow.baselineGeneration)
        wait("ephemeral unset staged") { !model.busy && model.review.count == 4 }

        // Remove one staged action via review drawer trash button (saveEditor.remove.<id>).
        root.layoutSubtreeIfNeeded(); pump()
        guard let removeBtn = nativeAccessibilityControls(root).first(where: {
            $0.identifier == "saveEditor.remove.player.hardcore" && $0.role == "AXButton"
        }), removeBtn.enabled, removeBtn.press() else { fail("review remove button missing") }
        wait("unstage via review drawer") { !model.busy && model.review.count == 3 }

        // Switch physical write target to Slot2.json and Apply.
        let initialBaseline = model.baselineGeneration!
        model.selectTarget("main/Slot2.json", baseline: initialBaseline)
        wait("target switched to Slot2.json") { !model.busy && model.selectedTargetID == "main/Slot2.json" }
        let reviewTitle = localization.localized("host.saveEditor.review") + " (3)"
        check(namedNativeControl(root, role: "AXStaticText", name: reviewTitle) != nil,
              "shared review heading missing")
        check(namedNativeControl(root, role: "AXButton", name: localization.localized("host.saveEditor.discardPrompt.discard"))?.enabled == true,
              "shared Discard Changes button missing or disabled")
        guard let applyBtn = namedNativeControl(root, role: "AXButton", name: localization.localized("host.saveEditor.applyChanges")),
              applyBtn.enabled, applyBtn.press() else { fail("Apply button missing or disabled") }
        wait("Apply completed") { !model.busy && model.receipt != nil }
        root.layoutSubtreeIfNeeded(); pump()
        check(model.receipt?.verified == true && model.receipt?.target.id == "main/Slot2.json", "unexpected Apply receipt")
        check(model.baselineGeneration != initialBaseline && model.review.count == 0, "baseline did not rotate")
        check(namedNativeControl(root, role: "AXStaticText", name: localization.localized("host.saveEditor.applied")) != nil,
              "applied receipt banner missing")

        // Verify Slot2.json on disk & Slot1.json untouched.
        let slot1Disk = try JSONSerialization.jsonObject(with: Data(contentsOf: savesDir.appendingPathComponent("Slot1.json"))) as! [String: Any]
        let slot2Disk = try JSONSerialization.jsonObject(with: Data(contentsOf: savesDir.appendingPathComponent("Slot2.json"))) as! [String: Any]
        check((slot1Disk["inventory"] as? [String: Any])?["gold"] as? Int == 50, "Slot1 unexpectedly modified")
        check((slot2Disk["inventory"] as? [String: Any])?["gold"] as? Int == 650, "Gold edit missing on disk")
        check((slot2Disk["customStats"] as? [String: Any])?["luckyCharm"] as? Bool == false, "unknown edit missing on disk")
        check(slot2Disk["ephemeral"] == nil, "unset field still present on disk")
        let untouchedSource = try fileDigest(savesDir.appendingPathComponent("Slot1.json"))
        check(model.sourceSHA256 == untouchedSource, "Apply to another file changed the source digest")
        model.selectTarget("main/Slot2.json", baseline: model.baselineGeneration)
        wait("same target selected again") { !model.busy && model.receipt == nil }
        check(model.sourceSHA256 == untouchedSource, "target reply replaced the untouched source digest")
        check(((slot2Disk["opaqueNested"] as? [String: Any])?["keep"] as? [Any])?.count == 3, "untouched sibling structure lost")

        // Re-open Slot2.json from disk and verify persisted values read back accurately.
        model.selectedSourceID = "main/Slot2.json"
        wait("reopened Slot2.json from disk") {
            !model.busy && !model.queryLoading && model.source?.relativePath == "Slot2.json"
        }
        // Failed openSelection() reverts selectedSourceID back to the active loaded source.
        FileManager.default.createFile(atPath: failOpenFlag.path, contents: Data())
        model.selectedSourceID = "main/Slot1.json"
        wait("failed openSelection reverted selectedSourceID to Slot2.json") {
            !model.busy && model.failures["open"] != nil && model.selectedSourceID == "main/Slot2.json"
                && model.source?.relativePath == "Slot2.json"
        }
        try? FileManager.default.removeItem(at: failOpenFlag)
        model.selectDomain("inventory")
        wait("reopened inventory domain loaded Gold=650") {
            !model.queryLoading && model.rows.first(where: { $0.id == "inventory.gold" })?.displayValue == "650"
        }
        model.selectDomain("advanced")
        wait("reopened advanced domain loaded luckyCharm=false") {
            !model.queryLoading && model.rows.first(where: { $0.id == "discovered:customStats/luckyCharm" })?.displayValue == "false"
        }
        check(!model.rows.contains { $0.id == "discovered:ephemeral" }, "unset field unexpectedly reappeared on re-read")

        // Part 2: Client safety invariants on the live workspace (per-entry vs workspace lock, rollback_failed lock, lifecycle expiry).
        // Per-entry lock allows sibling edit eligibility; workspace lock blocks all.
        model.selectDomain("general")
        wait("general domain reloaded") { !model.queryLoading && model.rows.contains { $0.id == "player.heroName" } }
        let gen2 = model.baselineGeneration!
        FileManager.default.createFile(atPath: stageGate.path, contents: Data())
        model.stage("player.heroName", operation: "set", value: "Melinoe", workspace: model.workspaceID, baseline: gen2)
        wait("per-entry lock held") { model.busy }
        check(model.canEditEntry("player.hardcore", baseline: gen2), "entry lock blocked sibling field")
        check(!model.canEditEntry("player.heroName", baseline: gen2), "entry lock allowed same field")
        check(model.hasWorkspaceLock == false, "stage erroneously acquired full workspace lock")
        try? FileManager.default.removeItem(at: stageGate)
        wait("held stage completed") { !model.busy && model.review.count == 1 }

        // Lose the displaced inode after the real install: Core retains the original bytes and blocks replay.
        let failedTarget = savesDir.appendingPathComponent("Slot2.json")
        let beforeFailedApply = try Data(contentsOf: failedTarget)
        FileManager.default.createFile(atPath: rollbackFlag.path, contents: Data())
        let applyBeforeFail = readCommands(at: commandLog).filter { $0["command"] as? String == "save_editor_apply" }.count
        model.apply(baseline: model.baselineGeneration)
        wait("rollback failure surfaced") { !model.busy && model.recoveryPath != nil }
        try FileManager.default.removeItem(at: rollbackFlag)
        let rollbackFolder = URL(fileURLWithPath: model.recoveryPath!)
        let retainedOriginal = try Data(contentsOf: rollbackFolder.appendingPathComponent("files/main/Slot2.json"))
        let marker = try JSONSerialization.jsonObject(with: Data(contentsOf: rollbackFolder.appendingPathComponent(
            "unresolved-targets.json"))) as! [String: Any]
        let target = (marker["targets"] as! [[String: Any]]).first!
        check(retainedOriginal == beforeFailedApply && target["relativePath"] as? String == "Slot2.json"
              && target["resolved"] as? Bool == false, "rollback did not retain the pinned original and unresolved target")
        root.layoutSubtreeIfNeeded(); pump()
        check(model.canEditRows && !model.canApply && model.recoveryUnresolved,
              "recovery failure did not keep drafting available while locking Apply")
        check(namedNativeControl(root, role: "AXStaticText", name: localization.localized("host.saveEditor.recovery")) != nil,
              "recovery banner missing in SwiftUI hierarchy")
        model.apply(baseline: model.baselineGeneration)
        pump(0.05)
        check(readCommands(at: commandLog).filter { $0["command"] as? String == "save_editor_apply" }.count == applyBeforeFail + 1,
              "unresolved recovery state replayed Apply")
        let hardcore = model.rows.first { $0.id == "player.hardcore" }!.displayValue == "true"
        let unresolvedTarget = savesDir.appendingPathComponent("Slot2.json")
        let beforeDraft = try Data(contentsOf: unresolvedTarget)
        model.stage("player.hardcore", operation: "set", value: !hardcore, workspace: model.workspaceID, baseline: gen2)
        wait("draft staged while recovery was unresolved") { !model.busy && model.review.count == 2 }
        model.unstage("player.hardcore", baseline: gen2)
        wait("draft unstaged while recovery was unresolved") { !model.busy && model.review.count == 1 }
        let afterDraft = try Data(contentsOf: unresolvedTarget)
        check(beforeDraft == afterDraft, "drafting during recovery touched the target file")

        // Recovery belongs to the write target. Permit selecting a different
        // one in this workspace without losing the staged edit or the source.
        check(model.canSelectTarget, "target recovery disabled the target picker")
        let recoverySource = model.source
        let recoveryBaseline = model.baselineGeneration
        let alternativeTarget = model.targets.first { $0.id != model.selectedTargetID }!
        model.selectTarget(alternativeTarget.id, baseline: recoveryBaseline)
        wait("unrelated target released the recovery lock") {
            !model.busy && model.selectedTargetID == alternativeTarget.id
                && !model.recoveryUnresolved && model.recoveryPath == nil && model.failures["apply"] == nil
        }
        check(model.source == recoverySource && model.baselineGeneration == recoveryBaseline && model.review.count == 1,
              "choosing an unrelated target changed the source or staged edit")

        // Backend restart expires workspace cleanly.
        let wsBeforeRestart = model.workspaceID!
        session.restart()
        wait("lifecycle expiry surfaced workspaceExpired") {
            model.failures["workspace"]?.key == "host.save.error.workspaceExpired"
        }
        check(wsBeforeRestart == model.workspaceID && !model.canEditRows, "expired workspace remained editable")

        // Close window cleanly.
        model.close()
        session.stop(); pump()

        // Part 3: Dedicated TrainerStructuredSaveEditorClient abandoned superseded open + window close verification.
        let closeSession = try makeSession()
        let dedicatedClient = TrainerStructuredSaveEditorClient(session: closeSession)
        var acceptedFirst = false
        var acceptedSecond = false
        // Issue two back-to-back open calls: first is immediately superseded by second beginNewDocumentRead().
        dedicatedClient.send(
            "save_editor_open",
            params: ["source": ["rootId": "main", "relativePath": "Slot1.json"], "language": "en"],
            operation: "host.saveEditor.title",
            timeout: 35.0,
            bindsWorkspace: false,
            lock: .workspace,
            isOpenCommand: true,
            onReply: { reply in
                acceptedFirst = reply.success
            }
        )
        dedicatedClient.send(
            "save_editor_open",
            params: ["source": ["rootId": "main", "relativePath": "Slot1.json"], "language": "en"],
            operation: "host.saveEditor.title",
            timeout: 35.0,
            bindsWorkspace: false,
            lock: .workspace,
            isOpenCommand: true,
            onReply: { reply in
                if reply.success,
                   let ws = reply.result?["workspaceId"] as? String,
                   let gen = reply.result?["baselineGeneration"] as? String {
                    dedicatedClient.bind(workspaceID: ws, baselineGeneration: gen)
                    acceptedSecond = true
                }
            }
        )
        let closeCountBefore = readCommands(at: commandLog).filter { $0["command"] as? String == "save_editor_close" }.count
        wait("second open succeeded and abandoned first open was closed") {
            acceptedSecond && !dedicatedClient.busy && readCommands(at: commandLog).filter {
                $0["command"] as? String == "save_editor_close"
            }.count >= closeCountBefore + 1
        }
        check(!acceptedFirst, "superseded first save_editor_open reply was accepted")
        let finalWS = dedicatedClient.workspaceID!
        dedicatedClient.retireAndClose()
        wait("retireAndClose sent save_editor_close for active workspace") {
            readCommands(at: commandLog).contains {
                ($0["command"] as? String == "save_editor_close")
                    && (($0["params"] as? [String: Any])?["workspaceId"] as? String == finalWS)
            }
        }
        window.performClose(nil); pump()
        closeSession.stop(); pump()

        // Part 4: Module-owned titleKey (makeWindow), direct hot Apply,
        // empty-recoveryPath unresolved banner, and close() full reset.
        let sessionTitle = try makeSession()
        let makeWindowContent = TrainerSaveEditorModel.makeWindow(
            session: sessionTitle,
            titleKey: "sampleJson.saveEditor.title"
        )
        let titleOnlyWindow = windows.open(id: "core-save-title-probe", title: "Sample", localization: localization, theme: .standard) {
            makeWindowContent
        }
        pump(0.15)
        titleOnlyWindow.contentView?.layoutSubtreeIfNeeded(); pump()
        check(namedNativeControl(titleOnlyWindow.contentView!, role: "AXStaticText", name: "Custom Sample Editor") != nil,
              "module-owned titleKey was not rendered by TrainerSaveEditorModel.makeWindow")
        titleOnlyWindow.performClose(nil); pump()
        sessionTitle.stop(); pump()

        let session4 = try makeSession()

        let model4 = TrainerSaveEditorModel(session: session4)
        let window4 = windows.open(id: "core-generic-save-editor-4", title: "Save Editor 4", localization: localization, theme: .standard) {
            TrainerToolWindowContent(canClose: { !model4.busy }, onClose: model4.close) {
                TrainerSaveEditorView(model: model4, titleKey: "sampleJson.saveEditor.title")
            }
        }
        wait("part 4 workspace ready") {
            model4.workspaceID != nil && !model4.busy && !model4.queryLoading && !model4.rows.isEmpty
        }
        let root4 = window4.contentView!
        root4.layoutSubtreeIfNeeded(); pump()
        check(namedNativeControl(root4, role: "AXStaticText", name: "Custom Sample Editor") != nil,
              "module-owned titleKey was not rendered in TrainerSaveEditorView")

        model4.selectDomain("inventory")
        wait("part 4 inventory domain loaded") {
            !model4.queryLoading && model4.rows.contains { $0.id == "inventory.gold" }
        }
        let gold4 = model4.rows.first { $0.id == "inventory.gold" }!
        _ = model4.commitText(gold4, text: "666", workspace: model4.workspaceID)
        wait("invalid candidate stays staged for correction") {
            !model4.busy && model4.review.count == 1 && model4.review.validationError != nil
        }
        check(!model4.canApply && model4.canEdit(gold4), "invalid candidate did not block only Apply")
        root4.layoutSubtreeIfNeeded(); pump()
        check(namedNativeControl(root4, role: "AXStaticText", name: "Gold cannot be 666") != nil,
              "localized candidate validation did not appear in review")
        _ = model4.commitText(gold4, text: "888", workspace: model4.workspaceID)
        wait("part 4 staged Gold=888") { !model4.busy && model4.canApply && model4.review.count == 1 }

        // A running target applies once, just like a stopped target.
        FileManager.default.createFile(atPath: runningFlag.path, contents: Data())
        let baselineBeforeHotApply = model4.baselineGeneration
        let applyCount = readCommands(at: commandLog).filter { $0["command"] as? String == "save_editor_apply" }.count
        model4.apply(baseline: baselineBeforeHotApply)
        wait("direct hot Apply completed") {
            !model4.busy && model4.receipt?.hot == true && model4.receipt?.verified == true
                && model4.baselineGeneration != baselineBeforeHotApply
        }
        check(readCommands(at: commandLog).filter { $0["command"] as? String == "save_editor_apply" }.count
            == applyCount + 1, "hot Apply sent more than one request")
        check(model4.receipt?.maintenanceWarning == "staging_cleanup_failed",
              "fixture did not deliver the maintenance warning")
        wait("hot Apply caveat and maintenance warning visible without hover") {
            root4.layoutSubtreeIfNeeded()
            return namedNativeControl(
                root4, role: "AXStaticText", name: localization.localized("host.saveEditor.hot")
            ) != nil && namedNativeControl(
                root4, role: "AXStaticText", name: localization.localized("host.save.warning.maintenance")
            ) != nil
        }
        try? FileManager.default.removeItem(at: runningFlag)

        // Rollback failure without a recoveryPath still sets recoveryUnresolved & shows warning notice.
        wait("part 4 reloaded after hot apply") {
            !model4.queryLoading && model4.rows.contains { $0.id == "inventory.gold" }
        }
        // The header describes the source file as it is now, including after the receipt is gone.
        check(model4.source?.id == model4.selectedTargetID, "part 4 did not write back to its source")
        let installed = try fileDigest(savesDir.appendingPathComponent(model4.source!.relativePath))
        check(model4.sourceSHA256 == installed, "header kept the digest from before Apply")
        model4.selectTarget(model4.selectedTargetID, baseline: model4.baselineGeneration)
        wait("part 4 target selected again") { !model4.busy && model4.receipt == nil }
        check(model4.sourceSHA256 == installed, "target reply restored the digest from before Apply")
        root4.layoutSubtreeIfNeeded(); pump()
        check(namedNativeControl(root4, role: "AXStaticText", name: "SHA-256 · " + installed) != nil,
              "header does not show the installed digest")
        let gold4After = model4.rows.first { $0.id == "inventory.gold" }!
        _ = model4.commitText(gold4After, text: "777", workspace: model4.workspaceID)
        wait("part 4 staged Gold=777") { !model4.busy && model4.review.count == 1 }
        FileManager.default.createFile(atPath: emptyRecoveryRollbackFlag.path, contents: Data())
        model4.apply(baseline: model4.baselineGeneration)
        wait("empty-recoveryPath rollback surfaced recoveryUnresolved") {
            !model4.busy && model4.recoveryUnresolved && (model4.recoveryPath ?? "").isEmpty
        }
        try? FileManager.default.removeItem(at: emptyRecoveryRollbackFlag)
        root4.layoutSubtreeIfNeeded(); pump()
        check(model4.canEditRows && !model4.canApply, "recoveryUnresolved without path did not lock only Apply")
        check(namedNativeControl(root4, role: "AXStaticText", name: localization.localized("host.save.error.recoveryUnresolved")) != nil,
              "recoveryUnresolved notice missing when recoveryPath is empty")

        // close() resets all workspace/source/target/domain/row/receipt/recovery state.
        model4.close()
        check(model4.source == nil
              && model4.selectedSourceID.isEmpty
              && model4.selectedTargetID.isEmpty
              && model4.domains.isEmpty
              && model4.rows.isEmpty
              && model4.failures.isEmpty
              && model4.receipt == nil
              && !model4.recoveryUnresolved,
              "model4.close() left stale state behind")
        window4.performClose(nil); pump()
        session4.stop(); pump()
        print("core_generic_save_editor_macos_ok")
    }
}
