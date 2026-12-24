import Foundation
import Observation
import TrainerCore

@MainActor
@Observable
final class Hades2Management {
    var diagnostics: [TrainerDiagnosticCheck] = []
    fileprivate var shortcutStore: Hades2ShortcutStore
    fileprivate(set) var shortcutRegistrationFailure: TrainerHotkeyRegistrationFailure?
    var shortcutSettingsPresented = false
    var diagnosticsPresented = false
    @ObservationIgnored fileprivate var hotkeys: GlobalHotkeys?

    init(defaults: UserDefaults) {
        shortcutStore = Hades2ShortcutStore(defaults: defaults)
    }
}

extension Hades2TrainerModel {
    func applyManagementPatch(_ patch: Hades2StatePatch) {
        if let value = patch.profiles { profileSection.applyEntries(value) }
        if let shortcuts = patch.shortcuts { applyProfileShortcuts(shortcuts) }
    }

    private func shortcutPayload() -> [String: Any] { management.shortcutStore.payload() }

    func saveProfile(_ name: String, completion: ((Bool) -> Void)? = nil) {
        guard !name.isEmpty else { completion?(false); return }
        send(.saveProfile(name: name, shortcuts: shortcutPayload()), title: "hades2.op.saveProfile", completion: completion)
    }

    func loadProfile(_ name: String) {
        guard !name.isEmpty else { return }
        profileSection.clearWarning()
        sendBarrier(.loadProfile(name), title: "hades2.op.loadProfile")
    }

    func deleteProfile(_ name: String) {
        guard !name.isEmpty else { return }
        send(.deleteProfile(name), title: "hades2.op.deleteProfile")
    }

    func listProfiles() { send(.listProfiles, title: "hades2.op.listProfiles") }
    func manageNewerProfile(_ action: TrainerNewerProfileAction, _ id: String, _ name: String?,
                            _ completion: @escaping (String?, Bool) -> Void) {
        let command = Hades2Command.manageNewerProfile
        backendSession.manageNewerProfile(action, id: id, name: name, command: command.rawValue,
                                          timeout: command.timeout, completion: completion)
    }
    func installDiagnostics(_ checks: [TrainerDiagnosticCheck], report: [String: Any]?) {
        let state = report?["state"] as? [String: Any]
        let diagnostics = state?["runtimeDiagnostics"] as? [String: Any]
        let errors = state?["featureErrorPresentations"] as? [String: Any]
        let factor = state?["connected"] as? Bool == true && errors?["gameSpeed"] == nil
            && state?["preferenceApplyError"] as? String == nil
            ? TrainerPercentField.gameSpeed.receiptFactor(diagnostics?["gameSpeedAppliedValue"]) : nil
        management.diagnostics = checks.map { check in
            guard check.id == "featureSupport.gameSpeed", check.status == .passed, let factor else { return check }
            return .init(id: check.id, name: check.name, ok: check.ok,
                         detail: .init(key: "hades2.diagnostics.detail.speedApplied",
                                       arguments: [TrainerPercentField.gameSpeed.display(factor)]), status: check.status)
        }
    }

    func runDiagnostics() { send(.diagnostics, title: "hades2.op.runDiagnostics") }
    func exportDiagnostics(saveHandler: TrainerDiagnosticsService.ExportSaveHandler? = nil) {
        send(.diagnostics, title: "hades2.op.exportDiagnostics", announceSuccess: false, onReply: { [weak self] reply in
            self?.services.exportDiagnosticReply(reply, report: { $0 }, saveHandler: saveHandler)
        })
    }

    private func applyProfileShortcuts(_ values: [String: Any]) {
        let result = management.shortcutStore.applyProfile(values)
        profileSection.applyShortcutResult(result)
        if result == .applied { installHotkeys() }
    }

    var shortcutEditingUnavailableKey: String? {
        management.shortcutStore.canEdit ? nil : "host.hotkeys.layoutUnavailable"
    }

    func shortcutChord(_ action: ShortcutAction) -> HotkeyChord { management.shortcutStore.chord(action) }
    func shortcutText(_ action: ShortcutAction) -> String { management.shortcutStore.chord(action).displayText }

    func resetShortcuts() {
        guard management.shortcutStore.resetToDefaults() else { return }
        installHotkeys()
    }

    @discardableResult
    func setShortcut(action: ShortcutAction, chord: HotkeyChord) -> TrainerShortcutAssignmentResult {
        switch management.shortcutStore.set(action, chord: chord) {
        case .applied:
            installHotkeys()
            return .applied
        case .conflict(let conflict):
            return .conflict(actionID: conflict.rawValue)
        case .storageUnavailable:
            return .rejected(messageKey: "host.hotkeys.layoutUnavailable")
        }
    }

    private func featureHotkeyFeedback(_ key: Hades2FeatureKey, targetEnabled: Bool) -> TrainerHotkeyFeedback {
        guard targetEnabled else { return .disabled }
        if settings.activeFeatures[key.rawValue] == true { return .enabled }
        if settings.dormantFeatures[key.rawValue] == true || !connected || status != "ready" { return .deferred }
        // Success without evidence of activation must get a distinct sound;
        // neither "enabled" nor "deferred" is a truthful status here.
        return .unconfirmed
    }

    private func performFeatureShortcut(_ key: Hades2FeatureKey) {
        let targetEnabled = !desiredFeatureEnabled(key)
        feature(key, value: targetEnabled) { [weak self] success in
            guard let self else { return }
            guard success else {
                TrainerHotkeyFeedbackPlayer.play(.rejected)
                return
            }
            let feedback = self.featureHotkeyFeedback(key, targetEnabled: targetEnabled)
            if case .unconfirmed = feedback {
                self.presentFeedback(self.presentation("hades2.shortcut.unconfirmed"), tone: .information)
            }
            TrainerHotkeyFeedbackPlayer.play(feedback)
        }
    }

    private func rejectShortcut(_ action: ShortcutAction, reason: TrainerTextToken? = nil) {
        appendLog("shortcut.rejected action=\(action.rawValue) reason=\(reason?.key ?? "unavailable")")
        presentFeedback(reason ?? presentation("hades2.shortcut.unavailable"), tone: .warning)
        TrainerHotkeyFeedbackPlayer.play(.rejected)
    }

    var admitsHeldSpeedShortcut: Bool {
        canEditDesired && (!connected || settings.featureSupport["gameSpeed"] == true)
    }

    func invalidateHeldSpeedShortcuts(ifAdmissionWas previous: Bool) {
        if previous, !admitsHeldSpeedShortcut { management.hotkeys?.invalidateHeldPresses() }
    }

    private func heldSpeedShortcut(_ action: ShortcutAction) -> TrainerHeldHotkey? {
        guard action.isSpeedAdjustment else { return nil }
        return TrainerHeldHotkey(owner: { [weak self] in
            guard let self, self.admitsHeldSpeedShortcut,
                  self.speedShortcutTarget(action) != self.settings.gameSpeed else { return nil }
            return self.editGeneration
        }, step: { [weak self] receipt in
            guard let self else { receipt(false); return }
            self.performShortcut(action, speedReceipt: receipt)
        })
    }

    private func speedShortcutTarget(_ action: ShortcutAction) -> Double {
        TrainerPercentField.gameSpeed.offset(settings.gameSpeed, by: action == .decreaseGameSpeed ? -10 : 10)
    }

    // Also used by synthetic Model -> Backend tests. Registration and event
    // delivery stay in the generic GlobalHotkeys adapter.
    func performShortcut(_ action: ShortcutAction, speedReceipt: ((Bool) -> Void)? = nil) {
        appendLog("shortcut.received action=\(action.rawValue)")
        guard !exiting else {
            rejectShortcut(action)
            speedReceipt?(false)
            return
        }
        if action == .disableAll {
            // An offline reset only clears the saved settings.
            guard canDisableAll else {
                rejectShortcut(action)
                return
            }
            let successFeedback: TrainerHotkeyFeedback = connected ? .disabled : .deferred
            disableAll { success in
                TrainerHotkeyFeedbackPlayer.play(success ? successFeedback : .rejected)
            }
            return
        }
        switch action {
        case .invincibility, .infiniteHealth, .infiniteMana, .infiniteMoney, .infiniteRerolls,
             .instantCastCooldown, .hexAlwaysReady,
             .infiniteAmmo, .autoMiniGames, .boonRarityEnabled,
             .forceEnableRerolls, .moneyMultiplierEnabled, .resourceMultiplierEnabled:
            // Durable desired edits are FIFO; earlier requests do not discard
            // newer hotkey intent.
            guard let key = action.featureKey else { rejectShortcut(action); return }
            if let reason = featureUnavailableReason(key) {
                rejectShortcut(action, reason: reason)
                return
            }
            performFeatureShortcut(key)
        case .applyWorldExit:
            guard toggleSelectedWorldExit(completion: { success in
                TrainerHotkeyFeedbackPlayer.play(success ? .deferred : .rejected)
            }) else {
                rejectShortcut(action)
                return
            }
        case .generateFlora, .generateMining, .generateDigging, .generateShades, .generateFishing:
            guard let family = action.gatheringFamily,
                  generateGathering(family, completion: Self.playOneShotShortcutResult) else {
                rejectShortcut(action)
                return
            }
        case .generateChamberFacility:
            guard generateChamberFacility(completion: Self.playOneShotShortcutResult) else {
                rejectShortcut(action)
                return
            }
        case .generateChaosGate:
            guard generateChaosGate(completion: Self.playOneShotShortcutResult) else {
                rejectShortcut(action)
                return
            }
        case .matureGarden:
            guard matureGarden(completion: Self.playOneShotShortcutResult) else {
                rejectShortcut(action)
                return
            }
        case .decreaseGameSpeed, .increaseGameSpeed:
            let next = speedShortcutTarget(action)
            guard canEditDesired, (!connected || settings.featureSupport["gameSpeed"] == true), settings.gameSpeed != next else {
                rejectShortcut(action)
                speedReceipt?(false)
                return
            }
            var reportedReceipt = false
            setGameSpeedValue(next, onReply: { [weak self] receipt in
                guard let self, receipt.success, self.backendSession.acceptsCurrentReply(receipt),
                      let result = receipt.result,
                      let connected = result["connected"] as? Bool,
                      let desired = TrainerPercentField.gameSpeed.receiptFactor(result["gameSpeed"]) else { return }
                if connected {
                    let diagnostics = result["runtimeDiagnostics"] as? [String: Any]
                    let errors = result["featureErrorPresentations"] as? [String: Any]
                    guard errors?["gameSpeed"] == nil, result["preferenceApplyError"] as? String == nil,
                          TrainerPercentField.gameSpeed.receiptFactor(diagnostics?["gameSpeedAppliedValue"]) == desired else {
                        return
                    }
                    self.presentFeedback(.init(key: "hades2.shortcut.speedApplied",
                        arguments: [TrainerPercentField.gameSpeed.display(desired)]), tone: .success)
                } else {
                    self.presentFeedback(.init(key: "hades2.shortcut.speedTarget",
                        arguments: [TrainerPercentField.gameSpeed.display(desired)]), tone: .success)
                }
                reportedReceipt = true
            }) { success in
                if !success || reportedReceipt { Self.playOneShotShortcutResult(success) }
                speedReceipt?(success)
            }
        case .spawnOlympian:
            guard !boonCatalog.selectedOlympianReward.isEmpty,
                  spawnBoon(boonCatalog.selectedOlympianReward, completion: Self.playOneShotShortcutResult) else {
                rejectShortcut(action)
                return
            }
        case .spawnPickup:
            guard !boonCatalog.selectedPickupReward.isEmpty,
                  spawnBoon(boonCatalog.selectedPickupReward, completion: Self.playOneShotShortcutResult) else {
                rejectShortcut(action)
                return
            }
        case .spawnSpecial:
            guard !boonCatalog.selectedSpecialReward.isEmpty,
                  performSpecialReward(boonCatalog.selectedSpecialReward, completion: Self.playOneShotShortcutResult) else {
                rejectShortcut(action)
                return
            }
        case .openSellTraits:
            // Modal acceptance is provisional. Its typed action receipt owns
            // the eventual opened/failed outcome, so do not play a completion
            // sound from the transport callback here.
            guard openSellTraits() else {
                rejectShortcut(action)
                return
            }
        case .applyNextOccurrence:
            guard toggleNextOccurrence(
                    completion: { success in
                        TrainerHotkeyFeedbackPlayer.play(success ? .deferred : .rejected)
                    }
                  ) else {
                rejectShortcut(action)
                return
            }
        case .disableAll: break
        }
    }

    private static func playOneShotShortcutResult(_ success: Bool) {
        TrainerHotkeyFeedbackPlayer.play(success ? .completed : .rejected)
    }

    func installHotkeys() {
        management.hotkeys = nil
        let instance = services.makeHotkeys(registrationChanged: { [weak self] failure in
            // Every page switch re-registers; an unchanged write would redraw the page.
            if self?.management.shortcutRegistrationFailure != failure { self?.management.shortcutRegistrationFailure = failure }
        }) { [weak self] actionID in
            guard let self, let action = ShortcutAction(rawValue: actionID) else { return }
            self.performShortcut(action)
        }
        let bindings = ShortcutAction.allCases.map { action in
            HotkeyBinding(actionID: action.rawValue, chord: shortcutChord(action), hold: heldSpeedShortcut(action))
        }
        instance.register(bindings)
        management.hotkeys = instance
    }
}
