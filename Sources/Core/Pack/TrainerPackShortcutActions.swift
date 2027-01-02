import Foundation

extension TrainerPackModel {
    /// Nil for a row without a shortcut.
    func shortcutText(_ id: String) -> String? { shortcuts.store.chords[.init(rawValue: id)]?.displayText }

    /// The next version of this game in the same App process starts from this layout.
    func shortcutsChanged() {
        shortcutDraft.payload = shortcuts.store.payload()
        installShortcuts()
    }

    func installShortcuts() {
        hotkeys.register(shortcuts.entries.map(shortcutBinding))
    }

    func shortcutBinding(_ entry: TrainerPackShortcuts.Entry) -> HotkeyBinding {
        let id = entry.action.rawValue
        return HotkeyBinding(actionID: id, chord: shortcuts.store.chord(entry.action), hold: held(entry)) { [weak self] in
            guard let self, !self.shortcutSettingsPresented else { return { false } }
            let observation = self.services.session.currentTargetObservationID
            let generation = self.controlGeneration(id)
            // A refresh can change a pick or reverse a button without
            // replacing its binding. Match the same intent as a click.
            let intent = self.shortcutIntent(entry)
            let admitted = self.shortcutIssue(entry) == nil
            return { [weak self] in
                guard let self, !self.shortcutSettingsPresented else { return false }
                // Preserve refusal feedback, but recovery cannot authorize
                // a key pressed while this control was unavailable.
                return self.services.session.currentTargetObservationID == observation
                    && self.controlGeneration(id) == generation && self.shortcutIntent(entry) == intent
                    && (admitted || self.shortcutIssue(entry) != nil)
            }
        }
    }

    private func shortcutIntent(_ entry: TrainerPackShortcuts.Entry) -> ActionIntent? {
        guard case .row(let row) = entry.target, case .action = row.kind else { return nil }
        return actionIntent(row)
    }

    private func shortcutIssue(_ entry: TrainerPackShortcuts.Entry) -> TrainerTextToken? {
        switch entry.target {
        case .row(let row), .speed(let row, _): unavailableReason(row)
        case .paired(let action): pairedIssue(action)
        case .disableAll: disableAllIssue
        }
    }

    func canAssignShortcut(_ id: String) -> Bool {
        guard !following.ending, let entry = shortcuts.entries.first(where: { $0.action.rawValue == id }) else { return false }
        return !shortcuts.isFixed(entry)
    }

    func setShortcut(_ id: String, chord: HotkeyChord) -> TrainerShortcutAssignmentResult {
        guard let entry = shortcuts.entries.first(where: { $0.action.rawValue == id }) else {
            return .rejected(messageKey: "host.hotkeys.unrecognized")
        }
        let current = shortcuts.store.chords
        switch shortcuts.store.set(entry.action, chord: chord) {
        case .applied:
            if shortcuts.store.chords != current { shortcutsChanged() }
            return .applied
        case .conflict(let other): return .conflict(actionID: other.rawValue)
        }
    }

    func resetShortcuts() {
        shortcuts.store.reset()
        shortcutsChanged()
    }

    /// Refused for the reason its control shows. `receipt` ends one step of a held shortcut.
    func performShortcut(_ id: String, play: @escaping (TrainerHotkeyFeedback) -> Void = TrainerHotkeyFeedbackPlayer.play,
                         receipt: ((Bool) -> Void)? = nil) {
        guard !shortcutSettingsPresented, let entry = shortcuts.entries.first(where: { $0.action.rawValue == id }) else {
            receipt?(false)
            return
        }
        guard services.admitShortcut(id, unavailable: shortcutIssue(entry), play: play) else { receipt?(false); return }
        let owner = services.targetObservation
        let queuedOwner: (() -> Bool)? = switch entry.target {
        case .row(let row), .speed(let row, _): queuedEditOwner(row.id)
        default: nil
        }
        let expectedToggle: Bool?
        if case .row(let row) = entry.target, row.kind == .toggle { expectedToggle = !togglePresentation(row).enabled }
        else { expectedToggle = nil }
        let expectation: WorkbenchState.ReceiptExpectation
        if case .disableAll = entry.target { expectation = .disableAll }
        else { expectation = expectedToggle.map { .toggle(id, expected: $0) } ?? .action }
        var confirmed: WorkbenchState.ShortcutFeedback?, retired = false
        var failureSound: TrainerHotkeyFeedback?
        let failed: (BackendFailure) -> Void = { [weak self] failure in
            guard let self, owner == self.services.targetObservation else { return }
            if failure.code == "backend_cancelled", queuedOwner?() == false { retired = true; return }
            failureSound = WorkbenchState.ShortcutFeedback.isUnconfirmed(failure) ? .unconfirmed : .rejected
        }
        let received: (BackendReply) -> Void = { [weak self] reply in
            guard let self, owner == self.services.targetObservation else { retired = true; return }
            // The session can retire this request's own observation before
            // delivering its failure. Keep only the sound for the same target.
            if reply.retiredByOutcome, let failure = reply.failure {
                if let pid = reply.processTargetIdentifier,
                   !owner.isRunning || (owner.processIdentifier.map(Int.init) ?? pid) != pid {
                    retired = true
                    return
                }
                failed(failure)
                return
            }
            guard self.services.session.acceptsCurrentReply(reply) else { retired = true; return }
            if let failure = reply.failure { failed(failure); return }
            guard self.acceptsWorkbenchReceipt(reply) else { return }
            confirmed = self.receiptFeedback(reply, expecting: expectation)
        }
        let feedback: (Bool) -> Void = { [weak self] success in
            guard let self, !retired, owner == self.services.targetObservation else { return }
            let sound: TrainerHotkeyFeedback
            if !success { sound = failureSound ?? .rejected }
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
                guard let self, !retired, reply.success else { return }
                guard self.controlGeneration(row.id) == generation else {
                    // A report that cannot be read takes the controls with it. The game may have changed its speed.
                    unreadable = self.state == nil
                    retired = !unreadable
                    return
                }
                guard self.acceptsWorkbenchReceipt(reply) else { return }
                let outcome = WorkbenchState.speedShortcutReceipt(reply.result?[WorkbenchState.payloadKey] as? [String: Any],
                    controlID: row.id, requested: target, singlePrecision: self.workbench.shortcuts?.speedPrecision == .float32,
                    independent: reply.isIndependentTargetReply, awaitingRuntime: self.following.runtimeReadiness != nil)
                confirmed = outcome.feedback
                reportedSpeed = outcome.effectiveSpeed
            }
            set(row, to: target, generation: generation, reply: receiveSpeed, failed: failed) { [weak self] success in
                guard let self, !retired, owner == self.services.targetObservation,
                      self.controlGeneration(row.id) == generation else {
                    if failureSound != nil { feedback(false) } else if unreadable { feedback(success) }
                    receipt?(false)
                    return
                }
                // The first tap can save a deferred target, but only an
                // effective receipt permits a successful notice and the next held step.
                let valid = success && reportedSpeed != nil && confirmed == .completed
                if valid, let speed = reportedSpeed, self.state?.notice == nil {
                    self.services.feedback.present("host.hotkeys.speedTarget",
                                                   arguments: [row.speedField.display(speed)], tone: .success)
                }
                if success && !valid && confirmed != .deferred { confirmed = .unconfirmed }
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
