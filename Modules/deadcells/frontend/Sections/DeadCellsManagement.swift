import Foundation
import Observation
import TrainerCore

@MainActor
@Observable
final class DeadCellsManagement {
    let saveRecovery = TrainerSaveRecoveryState()
    private(set) var diagnostics: [TrainerDiagnosticCheck] = []
    var shortcutRegistrationFailure: TrainerHotkeyRegistrationFailure?
    var shortcutSettingsPresented = false
    var diagnosticsPresented = false

    func clearDiagnostics() { diagnostics = [] }

    func apply(_ summary: BackendDiagnosticSummary, desired: [String: Any]?) {
        install(summary.checks.compactMap(TrainerDiagnosticCheck.init(wire:)), desired: desired)
    }

    func apply(_ report: Any?, desired: [String: Any]?) {
        guard let report = report as? [String: Any], let checks = report["checks"] as? [[String: Any]] else { return }
        install(checks.compactMap(TrainerDiagnosticCheck.decode), desired: desired)
    }

    private func install(_ checks: [TrainerDiagnosticCheck], desired: [String: Any]?) {
        let factor = TrainerPercentField.wholeGameSpeed.receiptFactor(desired?["gameSpeed"])
        let multiplierTargets = DeadCellsWorkbenchMultiplier.allCases.compactMap { spec in
            spec.field.receiptFactor(desired?[spec.rawValue]).map(spec.field.display)
        }
        diagnostics = checks.map { check in
            let detail: TrainerTextToken
            switch check.id {
            case "game_connection" where check.detail.arguments.isEmpty:
                guard let factor else { return check }
                detail = .init(key: "deadcells.diagnostics.connection.speedTarget",
                               arguments: [check.detail.key, TrainerPercentField.wholeGameSpeed.display(factor)])
            case "profile_store" where check.detail.key == "deadcells.diagnostics.profileStore.detail":
                guard check.ok, check.detail.arguments.count == 1,
                      multiplierTargets.count == DeadCellsWorkbenchMultiplier.allCases.count else { return check }
                detail = .init(key: "deadcells.diagnostics.profileStore.multiplierTargets",
                               arguments: check.detail.arguments + multiplierTargets)
            default:
                return check
            }
            return .init(id: check.id, name: check.name, ok: check.ok, detail: detail, status: check.status)
        }
    }
}

extension DeadCellsModel {
    func makeSettingsEditor(snapshotID: String? = nil) -> TrainerToolWindowContent {
        TrainerSaveEditorModel.makeWindow(
            session: backendSession, snapshotID: snapshotID, repairState: management.saveRecovery, titleKey: "deadcells.saveEditor.title",
            domainIcons: [
                "progression": .unlock, "checkpoint": .flag,
                "assist": .medicalShield, "assistCurrent": .heart,
                "options": .settings, "custom": .controls,
            ]
        )
    }

    // MARK: Profiles and diagnostics

    func listProfiles() {
        send(.listProfiles, operation: "deadcells.manage.profiles", announceSuccess: false)
    }

    func saveProfile(_ name: String, completion: ((Bool) -> Void)? = nil) {
        profileSection.clearWarning()
        send(
            .saveProfile(name: name, shortcuts: shortcuts.payload()),
            operation: "deadcells.profile.saveCurrent",
            completion: completion
        )
    }

    func loadProfile(_ name: String) {
        guard unavailableReason(.loadProfile) == nil else { return }
        profileSection.clearWarning()
        send(.loadProfile(name: name), operation: "deadcells.profile.load", completion: { [weak self] success in
            guard success, let self else { return }
            self.profileGeneration &+= 1
            if self.liveReady { self.refreshFromHost() }
        })
    }

    func deleteProfile(_ name: String) {
        send(.deleteProfile(name: name), operation: "host.delete")
    }

    func runDiagnostics() {
        send(.diagnostics, operation: "deadcells.manage.diagnostics", announceSuccess: false)
    }

    func openDiagnostics() {
        guard hostActionsEnabled else { return }
        management.diagnosticsPresented = true
        runDiagnostics()
    }

    func exportDiagnostics(saveHandler: TrainerDiagnosticsService.ExportSaveHandler? = nil) {
        send(
            .diagnostics,
            operation: "deadcells.diagnostics.export",
            announceSuccess: false,
            reply: { [weak self] reply in
                self?.services.exportDiagnosticReply(reply, report: { $0["diagnostics"] as? [String: Any] },
                                                     saveHandler: saveHandler)
            }
        )
    }

    // MARK: Shortcuts

    func shortcutText(_ action: DeadCellsShortcutAction) -> String {
        shortcuts.chord(action).displayText
    }

    func runShortcutText(_ id: String) -> String? {
        DeadCellsShortcutAction(rawValue: id).map { shortcutText($0) }
    }

    @discardableResult
    func setShortcut(_ action: DeadCellsShortcutAction, chord: HotkeyChord) -> TrainerShortcutAssignmentResult {
        switch shortcuts.set(action, chord: chord) {
        case .applied:
            installShortcuts()
            return .applied
        case .conflict(let conflict):
            return .conflict(actionID: conflict.rawValue)
        case .storageUnavailable:
            return .rejected(messageKey: "host.hotkeys.layoutUnavailable")
        }
    }

    func resetShortcuts() {
        guard shortcuts.reset() else { return }
        installShortcuts()
    }

    var shortcutEditingUnavailableKey: String? {
        shortcuts.canEdit ? nil : "host.hotkeys.layoutUnavailable"
    }

    func installShortcuts() {
        hotkeys.register(
            DeadCellsShortcutStore.orderedActions.map {
                HotkeyBinding(actionID: $0.rawValue, chord: shortcuts.chord($0), hold: heldSpeedShortcut($0))
            }
        )
    }

    var admitsHeldSpeedShortcut: Bool {
        let command: DeadCellsCommand = liveReady ? .liveSet : .setDesired
        return admission.issue(for: command, connected: liveReady) == nil
    }

    private func heldSpeedShortcut(_ action: DeadCellsShortcutAction) -> TrainerHeldHotkey? {
        guard action == .decreaseGameSpeed || action == .increaseGameSpeed else { return nil }
        return TrainerHeldHotkey(owner: { [weak self] in
            guard let self, !self.management.shortcutSettingsPresented,
                  self.speedShortcutTarget(action) != self.gameSpeed else { return nil }
            // A live speed request makes the editor temporarily busy. It has
            // not lost its owner or admission; wait for the receipt instead.
            guard self.admitsHeldSpeedShortcut else { return nil }
            return self.editGeneration
        }, ready: { [weak self] in
            guard let self else { return false }
            return self.desiredUnavailableReason == nil
        }, step: { [weak self] receipt in
            guard let self else { receipt(false); return }
            self.performShortcut(action.rawValue, speedReceipt: receipt)
        })
    }

    private func speedShortcutTarget(_ action: DeadCellsShortcutAction) -> Double {
        TrainerPercentField.wholeGameSpeed.speedShortcutTarget(gameSpeed, decreasing: action == .decreaseGameSpeed)
    }

    func performShortcut(_ rawValue: String, speedReceipt: ((Bool) -> Void)? = nil) {
        guard !management.shortcutSettingsPresented, let action = DeadCellsShortcutAction(rawValue: rawValue) else {
            speedReceipt?(false)
            return
        }
        let reason: TrainerTextToken? = switch action {
        case .infiniteHealth, .increaseGameSpeed, .decreaseGameSpeed: desiredUnavailableReason
        case .disableAll: disableAllUnavailableReason
        case .freezeTimer, .refillFlasks, .liftCurse, .clearMalaise, .addScroll, .revealMap, .activateTeleporters,
             .refreshShop, .teleportToExit, .restockShop: runActionUnavailableReason(rawValue)
        default: liveToggleUnavailableReason(rawValue)
        }
        guard services.admitShortcut(rawValue, unavailable: reason) else {
            speedReceipt?(false)
            return
        }
        let feedback = services.shortcutCompletion(liveReady ? .completed : .deferred)
        switch action {
        case .infiniteHealth:
            setInfiniteHealth(!infiniteHealthEnabled, completion: feedback)
        case .decreaseGameSpeed, .increaseGameSpeed:
            if !setGameSpeed(speedShortcutTarget(action), reply: { [weak self] receipt in
                guard let self, receipt.success, self.backendSession.acceptsCurrentReply(receipt),
                      let desired = receipt.result?["desired"] as? [String: Any],
                      let speed = TrainerPercentField.wholeGameSpeed.receiptFactor(desired["gameSpeed"]) else { return }
                self.feedbackCenter.present("deadcells.shortcut.speedTarget",
                    arguments: [TrainerPercentField.wholeGameSpeed.display(speed)], tone: .success)
            }, completion: { success in
                feedback(success)
                speedReceipt?(success)
            }) {
                feedback(false)
                speedReceipt?(false)
            }
        case .disableAll:
            disableAll(completion: feedback)
        case .invincibility, .infiniteFlasks, .noMalaise, .unlimitedJumps, .revealHidden, .freeMovement, .ignoreDoorConditions, .noSkillCooldowns, .noKnockback,
             .oneHitKills, .invisible, .rapidFire, .infiniteGold, .infiniteCells, .infiniteAmmo:
            toggleLiveFeature(action.rawValue, completion: feedback)
        case .freezeTimer, .refillFlasks, .liftCurse, .clearMalaise, .addScroll, .revealMap, .activateTeleporters, .refreshShop,
             .teleportToExit, .restockShop:
            performRunShortcut(action.rawValue, completion: feedback)
        }
    }

    func applyProfileMetadata(_ payload: [String: Any], inventory: DeadCellsProfileSection.OfflineInventory? = nil) {
        profileSection.applyReply(payload, inventory: inventory, applyShortcuts: { shortcuts.applyProfile($0) },
                                  installShortcuts: installShortcuts)
    }
}
