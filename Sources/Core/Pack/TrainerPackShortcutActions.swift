import Foundation

extension TrainerPackModel {
    /// Nil for a row without a shortcut.
    func shortcutText(_ id: String) -> String? { shortcuts.store.chords[.init(rawValue: id)]?.displayText }

    /// Re-read the durable preferences only after this pack's successful
    /// greeting has been recorded. A rejected trial never owns their layout.
    func activateShortcutPersistence(defaults: UserDefaults) {
        shortcuts = TrainerPackShortcuts(workbench, gameID: services.descriptor.id, defaults: defaults)
        installShortcuts()
    }

    func installShortcuts() {
        hotkeys.register(shortcuts.entries.map {
            HotkeyBinding(actionID: $0.action.rawValue, chord: shortcuts.store.chord($0.action), hold: held($0))
        })
    }

    func setShortcut(_ id: String, chord: HotkeyChord) -> TrainerShortcutAssignmentResult {
        guard let entry = shortcuts.entries.first(where: { $0.action.rawValue == id }) else {
            return .rejected(messageKey: "host.hotkeys.unrecognized")
        }
        switch shortcuts.store.set(entry.action, chord: chord) {
        case .applied:
            installShortcuts()
            return .applied
        case .conflict(let other): return .conflict(actionID: other.rawValue)
        case .storageUnavailable: return .rejected(messageKey: "host.hotkeys.layoutUnavailable")
        }
    }

    func resetShortcuts() { if shortcuts.store.reset() { installShortcuts() } }

    /// Refused for the reason its control shows. `receipt` ends one step of a held shortcut.
    func performShortcut(_ id: String, play: @escaping (TrainerHotkeyFeedback) -> Void = TrainerHotkeyFeedbackPlayer.play,
                         receipt: ((Bool) -> Void)? = nil) {
        guard !shortcutSettingsPresented, let entry = shortcuts.entries.first(where: { $0.action.rawValue == id }) else {
            receipt?(false)
            return
        }
        let reason = switch entry.target {
        case .row(let row), .speed(let row, _): unavailableReason(row)
        case .paired(let action): pairedIssue(action)
        case .disableAll: disableAllIssue
        }
        guard services.admitShortcut(id, unavailable: reason, play: play) else { receipt?(false); return }
        let owner = services.targetObservation
        let expectedToggle: Bool?
        if case .row(let row) = entry.target, row.kind == .toggle { expectedToggle = !togglePresentation(row).enabled }
        else { expectedToggle = nil }
        var confirmed: WorkbenchState.ShortcutFeedback?, retired = false, unknownOutcome = false
        let failed: (BackendFailure) -> Void = { [weak self] failure in
            guard let self, owner == self.services.targetObservation else { return }
            unknownOutcome = WorkbenchState.ShortcutFeedback.isUnconfirmed(failure)
        }
        let received: (BackendReply) -> Void = { [weak self] reply in
            guard let self, owner == self.services.targetObservation,
                  self.services.session.acceptsCurrentReply(reply) else { retired = true; return }
            if let failure = reply.failure { failed(failure) }
            guard self.acceptsWorkbenchReceipt(reply) else { return }
            let report = reply.result?[WorkbenchState.payloadKey] as? [String: Any]
            if self.following.runtimeReadiness != nil {
                // The raw report may describe a retired native scene even when
                // the current durable-setting acknowledgement itself is valid.
                let declared = (report?["shortcutFeedback"] as? String).flatMap(WorkbenchState.ShortcutFeedback.init(rawValue:))
                if report?["shortcutFeedback"] != nil, declared == nil || declared == .unconfirmed {
                    confirmed = .unconfirmed
                } else if let expectedToggle, self.state?.controls[id]?.value == .bool(expectedToggle) {
                    confirmed = expectedToggle ? .deferred : .disabled
                } else if case .speed(let row, _) = entry.target, self.state?.controls[row.id]?.value?.number != nil {
                    confirmed = .deferred
                } else {
                    confirmed = .unconfirmed
                }
            } else {
                confirmed = WorkbenchState.ShortcutFeedback.confirm(report,
                    controlID: id, expectedToggle: expectedToggle, independent: reply.isIndependentTargetReply)
            }
        }
        let feedback: (Bool) -> Void = { [weak self] success in
            guard let self, !retired, owner == self.services.targetObservation else { return }
            let sound: TrainerHotkeyFeedback
            if !success { sound = unknownOutcome ? .unconfirmed : .rejected }
            else {
                switch confirmed ?? .unconfirmed {
                case .completed: sound = .completed
                case .enabled: sound = .enabled
                case .disabled: sound = .disabled
                case .deferred: sound = .deferred
                case .unconfirmed: sound = .unconfirmed
                }
            }
            play(sound)
        }
        switch entry.target {
        case .disableAll: disableAll(reply: received, failed: failed, completion: feedback)
        case .row(let row) where row.kind == .toggle: toggle(row, generation: controlGeneration(row.id), reply: received, failed: failed, completion: feedback)
        case .row(let row): perform(row, intent: actionIntent(row), generation: controlGeneration(row.id), reply: received, failed: failed, completion: feedback)
        case .paired(let action): performPaired(action, generation: controlGeneration(action.id), reply: received, failed: failed, completion: feedback)
        case .speed(let row, let decreasing):
            guard let target = speedTarget(row, decreasing: decreasing) else { feedback(false); receipt?(false); return }
            let generation = controlGeneration(row.id)
            var reportedSpeed: Double?, unreadable = false
            let receiveSpeed: (BackendReply) -> Void = { [weak self] reply in
                received(reply)
                guard let self, !retired else { return }
                guard self.controlGeneration(row.id) == generation else {
                    // A report that cannot be read takes the controls with it. The game may have changed its speed.
                    unreadable = self.state == nil
                    retired = !unreadable
                    return
                }
                guard self.acceptsWorkbenchReceipt(reply) else { return }
                reportedSpeed = WorkbenchState.confirmedSpeed(reply.result?[WorkbenchState.payloadKey] as? [String: Any],
                    controlID: row.id, requested: target, singlePrecision: self.workbench.shortcuts?.speedPrecision == .float32)
                if reportedSpeed == nil { confirmed = .unconfirmed }
                else if confirmed == .unconfirmed, self.following.runtimeReadiness == nil,
                        WorkbenchState.hasEffectiveSpeedReceipt(reply.result?[WorkbenchState.payloadKey] as? [String: Any],
                            controlID: row.id, requested: target, singlePrecision: self.workbench.shortcuts?.speedPrecision == .float32,
                            independent: reply.isIndependentTargetReply) {
                    confirmed = .completed
                }
            }
            set(row, to: target, generation: generation, reply: receiveSpeed, failed: failed) { [weak self] success in
                guard let self, !retired, owner == self.services.targetObservation,
                      self.controlGeneration(row.id) == generation else {
                    if unknownOutcome { feedback(false) } else if unreadable { feedback(success) }
                    receipt?(false)
                    return
                }
                let valid = success && reportedSpeed != nil && confirmed != nil && confirmed != .unconfirmed
                if valid, let speed = reportedSpeed {
                    self.services.feedback.present("host.hotkeys.speedTarget",
                                                   arguments: [row.speedField.display(speed)], tone: .success)
                }
                if success && !valid { confirmed = .unconfirmed }
                feedback(success)
                receipt?(valid)
            }
        }
    }

    /// Nil at the end of the range.
    private func speedTarget(_ row: Row, decreasing: Bool) -> Double? {
        guard let speed = newestSpeed(row) else { return nil }
        let proposed = row.speedField.speedShortcutTarget(speed, decreasing: decreasing)
        return row.speedGesture(proposed, rounding: decreasing ? .down : .up).flatMap { $0 == speed ? nil : $0 }
    }

    func held(_ entry: TrainerPackShortcuts.Entry) -> TrainerHeldHotkey? {
        guard case .speed(let row, let decreasing) = entry.target else { return nil }
        return TrainerHeldHotkey(owner: { [weak self] in
            guard let self, !self.shortcutSettingsPresented, self.admitsSpeed,
                  self.speedTarget(row, decreasing: decreasing) != nil else { return nil }
            return self.controlGeneration(row.id)
        }, ready: { [weak self] in
            guard let self else { return false }
            return self.unavailableReason(row) == nil
        }, step: { [weak self] receipt in
            guard let self else { receipt(false); return }
            self.performShortcut(entry.action.rawValue, receipt: receipt)
        })
    }
}
