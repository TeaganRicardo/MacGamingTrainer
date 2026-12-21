import Foundation

import TrainerCore

extension HadesModel {
    private static let fishingUnavailableCodes: Set<String> = [
        "scene", "native", "existing", "placement", "rod", "spacing", "progression",
    ]
    private static let chaosUnavailableCodes: Set<String> = [
        "scene", "native", "existing", "route", "placement", "occupied", "room", "spacing", "progression",
    ]

    private func runtimeActionUnavailableReason(_ use: Availability) -> TrainerTextToken? {
        liveEditUnavailableReason ?? (permitsAction(use) ? nil : Self.workbenchUnavailable)
    }

    func chamberObjectUnavailableReason(_ object: String, for use: Availability = .admission) -> TrainerTextToken? {
        if let reason = runtimeActionUnavailableReason(use) { return reason }
        return rooms.world?.objects.contains(object) == true ? nil
            : TrainerTextToken(key: rooms.world?.objectReasons?[object] ?? "hades.chamberObject.empty")
    }

    func rewardActionUnavailableReason(_ group: HadesRewardGroup, for use: Availability = .admission) -> TrainerTextToken? {
        if let reason = liveEditUnavailableReason { return reason }
        guard permitsAction(use, repeatable: true), scenePolicy.allowsReward(hasWorld: rooms.world != nil) else { return Self.workbenchUnavailable }
        let options = rooms.rewards(in: group)
        if options.isEmpty { return TrainerTextToken(key: "hades.spawn.noItems") }
        return options.contains { $0.id == rooms.selectedRewards[group] }
            ? nil : TrainerTextToken(key: "hades.selectTraitPlaceholder")
    }

    /// Project each destination's admission, including context the generic
    /// runtime cannot explain (selected exit, room, pool, or reward).
    func shortcutUnavailableReason(_ action: HadesShortcutAction, for use: Availability = .admission) -> TrainerTextToken? {
        if let group = action.rewardGroup { return rewardActionUnavailableReason(group, for: use) }
        switch action {
        case .disableAll:
            return disableAllUnavailableReason
        case .generateFishing:
            if let reason = runtimeActionUnavailableReason(use) { return reason }
            guard let world = rooms.world else { return TrainerTextToken(key: "hades.fishing.unavailable.scene") }
            if world.canFish { return nil }
            let code = world.fishingReason.flatMap { Self.fishingUnavailableCodes.contains($0) ? $0 : nil } ?? "room"
            return TrainerTextToken(key: "hades.fishing.unavailable.\(code)")
        case .generateChaosGate:
            if let reason = runtimeActionUnavailableReason(use) { return reason }
            guard let world = rooms.world else { return TrainerTextToken(key: "hades.chaosGate.unavailable.scene") }
            if world.canChaos { return nil }
            let code = world.chaosReason.flatMap { Self.chaosUnavailableCodes.contains($0) ? $0 : nil } ?? "progression"
            return TrainerTextToken(key: "hades.chaosGate.unavailable.\(code)")
        case .applyWorldExit:
            if let reason = runtimeActionUnavailableReason(use) { return reason }
            if rooms.hasApplicableExit { return nil }
            return TrainerTextToken(key: rooms.selectedWorldExit == nil ? "hades.worldActions.noExit" : "hades.worldActions.noTarget")
        case .applyWorldOccurrence:
            if let reason = runtimeActionUnavailableReason(use) { return reason }
            return rooms.hasApplicableOccurrence ? nil : TrainerTextToken(key: "hades.occurrence.noTarget")
        case .generateChamberObject:
            return chamberObjectUnavailableReason(rooms.selectedChamberObject, for: use)
        case .openSellTraits:
            if let reason = runtimeActionUnavailableReason(use) { return reason }
            guard !boons.canOpenSellTraits else { return nil }
            // A false availability flag does not identify a missing menu,
            // an already-open screen, or any other native refusal.
            return TrainerTextToken(key: isHubScene ? "hades.purgingPool.requiresChamber" : "hades.purgingPool.unavailable")
        default:
            return intentUnavailableReason
        }
    }

    func acquisitionUnavailableReason(_ target: HadesAcquisitionTarget, for use: Availability = .admission) -> TrainerTextToken? {
        switch target {
        case .chaos:
            if let reason = runtimeActionUnavailableReason(use) { return reason }
            guard let blessing = boons.acquisitionOption(.chaos), blessing.acquirable != false,
                  boons.catalog.contains(where: { $0.id == boons.selectedChaosCurse && $0.kind == "curse" })
            else { return TrainerTextToken(key: "hades.selectTraitPlaceholder") }
            return nil
        case .exact:
            if let reason = liveEditUnavailableReason { return reason }
            guard permitsAction(use, repeatable: true) else { return Self.workbenchUnavailable }
            guard let trait = boons.acquisitionOption(.exact), trait.acquirable != false
            else { return TrainerTextToken(key: "hades.selectTraitPlaceholder") }
            return nil
        }
    }

    /// Hades II's refusal feedback: a log line, a warning notice and the rejected sound.
    private func rejectShortcut(_ actionID: String, reason: TrainerTextToken? = nil) {
        logSink.append("shortcut.rejected action=\(actionID) reason=\(reason?.key ?? "unavailable")")
        presentFeedback(reason ?? TrainerTextToken(key: "hades.shortcut.unavailable"), tone: .warning)
        playHotkeyFeedback(.rejected)
    }

    private func makeOneShotShortcutResult() -> (Bool) -> Void {
        { [weak self] success in
            self?.playHotkeyFeedback(success ? .completed : .rejected)
        }
    }

    private func makeDeferredShortcutResult() -> (Bool) -> Void {
        { [weak self] success in
            self?.playHotkeyFeedback(success ? .deferred : .rejected)
        }
    }

    func featureHotkeyFeedback(_ feature: HadesFeature, targetEnabled: Bool) -> TrainerHotkeyFeedback {
        guard targetEnabled else { return .disabled }
        if settings.isActive(feature) { return .enabled }
        if settings.isDormant(feature) || !connected || !isFeatureOwnerReady(feature) { return .deferred }
        return .unconfirmed
    }

    private func performFeatureShortcut(_ feature: HadesFeature) {
        let targetEnabled = !settings.isEnabled(feature)
        setFeature(feature, value: targetEnabled, completion: { [weak self] success in
            guard let self else { return }
            guard success else {
                self.playHotkeyFeedback(.rejected)
                return
            }
            let feedback = self.featureHotkeyFeedback(feature, targetEnabled: targetEnabled)
            if case .unconfirmed = feedback {
                self.presentFeedback(TrainerTextToken(key: "hades.shortcut.unconfirmed"), tone: .information)
            }
            self.playHotkeyFeedback(feedback)
        })
    }

    func heldSpeedShortcut(_ action: HadesShortcutAction) -> TrainerHeldHotkey? {
        guard action == .decreaseGameSpeed || action == .increaseGameSpeed else { return nil }
        return TrainerHeldHotkey(owner: { [weak self] in
            guard let self, !self.exiting,
                  !self.management.shortcutSettingsPresented, self.shortcutUnavailableReason(action) == nil,
                  self.speedShortcutTarget(action) != self.settings.number(.gameSpeed) else { return nil }
            return self.gameSpeedDraftGeneration
        }, step: { [weak self] receipt in
            guard let self else { receipt(false); return }
            self.performShortcut(action.rawValue, speedReceipt: receipt)
        })
    }

    private func speedShortcutTarget(_ action: HadesShortcutAction) -> Double {
        TrainerPercentField.gameSpeed.offset(settings.number(.gameSpeed), by: action == .decreaseGameSpeed ? -10 : 10)
    }

    func performShortcut(_ rawValue: String, speedReceipt: ((Bool) -> Void)? = nil) {
        guard !management.shortcutSettingsPresented, let action = HadesShortcutAction(rawValue: rawValue) else {
            rejectShortcut(rawValue)
            speedReceipt?(false)
            return
        }
        if let reason = shortcutUnavailableReason(action) {
            rejectShortcut(rawValue, reason: reason)
            speedReceipt?(false)
            return
        }
        // A Generate row's shortcut acts on the selection the row shows, under
        // the same gate as its button.
        if let group = action.rewardGroup {
            if !spawnReward(rooms.selectedRewards[group] ?? "", in: group, completion: makeOneShotShortcutResult()) {
                rejectShortcut(rawValue)
            }
            return
        }
        if action == .applyWorldExit {
            if !toggleSelectedWorldExit(completion: makeDeferredShortcutResult()) { rejectShortcut(rawValue) }
            return
        }
        if action == .applyWorldOccurrence {
            if !toggleWorldOccurrence(completion: makeDeferredShortcutResult()) { rejectShortcut(rawValue) }
            return
        }
        if action == .generateChamberObject {
            if !generateSelectedChamberObject(completion: makeOneShotShortcutResult()) { rejectShortcut(rawValue) }
            return
        }
        if action == .openSellTraits {
            if !openSellTraits(completion: makeOneShotShortcutResult()) { rejectShortcut(rawValue) }
            return
        }
        if action == .generateFishing {
            if !generateFishing(completion: makeOneShotShortcutResult()) { rejectShortcut(rawValue) }
        } else if action == .generateChaosGate {
            if !generateChaosGate(completion: makeOneShotShortcutResult()) { rejectShortcut(rawValue) }
        } else if action == .decreaseGameSpeed || action == .increaseGameSpeed {
            let next = speedShortcutTarget(action)
            guard next != settings.number(.gameSpeed) else {
                rejectShortcut(rawValue)
                speedReceipt?(false)
                return
            }
            let feedback = makeOneShotShortcutResult()
            var reportedReceipt = false
            setFeature(.gameSpeed, value: next, announceSuccess: false, reply: { [weak self] receipt in
                guard let self, receipt.success, self.session.acceptsCurrentReply(receipt), let result = receipt.result,
                      let features = result["features"] as? [String: Any],
                      let speed = features["gameSpeed"] as? [String: Any],
                      speed["errorPresentation"] as? String == nil,
                      let connected = result["connected"] as? Bool,
                      let desired = TrainerPercentField.gameSpeed.receiptFactor(speed["desired"]) else { return }
                let actual = TrainerPercentField.gameSpeed.receiptFactor(speed["actual"])
                if connected {
                    guard actual == desired else { return }
                    self.presentFeedback(.init(key: "hades.shortcut.speedApplied",
                        arguments: [TrainerPercentField.gameSpeed.display(desired)]), tone: .success)
                } else {
                    self.presentFeedback(.init(key: "hades.shortcut.speedTarget",
                        arguments: [TrainerPercentField.gameSpeed.display(desired)]), tone: .success)
                }
                reportedReceipt = true
            }) { success in
                if !success || reportedReceipt { feedback(success) }
                speedReceipt?(success)
            }
        } else if action == .disableAll {
            let wasConnected = connected
            disableAll { [weak self] success in
                guard let self else { return }
                let confirmed = wasConnected && self.connected
                self.playHotkeyFeedback(success ? (confirmed ? .disabled : .deferred) : .rejected)
            }
        } else if let feature = HadesFeature(rawValue: rawValue) {
            performFeatureShortcut(feature)
        }
    }
}
