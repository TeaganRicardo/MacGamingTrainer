import Foundation

/// A shortcut is stored under the ID of its row or the name Core reserves for it.
struct TrainerPackShortcut: RawRepresentable, Hashable {
    let rawValue: String
    init(rawValue: String) { self.rawValue = rawValue }
    fileprivate init(_ reserved: GamePackWorkbench.ReservedShortcut) { rawValue = reserved.rawValue }
}

/// The shortcuts of a declared workbench, in the order of its page.
struct TrainerPackShortcuts {
    enum Target {
        case row(GamePackWorkbench.Row)
        case paired(GamePackWorkbench.PairedAction)
        case speed(GamePackWorkbench.Row, decreasing: Bool)
        case disableAll
    }

    struct Entry {
        let action: TrainerPackShortcut
        let title: String
        let icon: TrainerSemanticIcon
        let target: Target
    }

    let entries: [Entry]
    var store: TrainerShortcutStore<TrainerPackShortcut>

    init(_ workbench: GamePackWorkbench, gameID: String, defaults: UserDefaults) {
        var entries: [Entry] = []
        var dedicated: [TrainerPackShortcut: HotkeyChord] = [:], locked: [TrainerPackShortcut: HotkeyChord] = [:]
        for row in workbench.rows {
            if row.kind == .speed {
                for decreasing in [true, false] {
                    let action = TrainerPackShortcut(decreasing ? .decreaseGameSpeed : .increaseGameSpeed)
                    entries.append(.init(action: action, title: "host.hotkeys." + action.rawValue, icon: .declared(row.icon),
                                         target: .speed(row, decreasing: decreasing)))
                    dedicated[action] = decreasing ? TrainerHotkeyLayout.decreaseSpeedChord : TrainerHotkeyLayout.increaseSpeedChord
                }
            } else if row.shortcut {
                entries.append(.init(action: .init(rawValue: row.id), title: row.title, icon: .declared(row.icon), target: .row(row)))
            }
            if let paired = row.pairedAction, paired.shortcut {
                entries.append(.init(action: .init(rawValue: paired.id), title: paired.button, icon: .declared(row.icon), target: .paired(paired)))
            }
        }
        if workbench.session.disableAll != nil {
            let action = TrainerPackShortcut(.disableAll)
            entries.append(.init(action: action, title: "host.disableAll", icon: TrainerSemanticIcon.Tool.disableAll, target: .disableAll))
            dedicated[action] = TrainerHotkeyLayout.disableAllChord
            locked[action] = TrainerHotkeyLayout.disableAllChord
        }
        let actions = entries.map(\.action)
        self.entries = entries
        store = TrainerShortcutStore(
            orderedActions: actions, defaultLayout: TrainerHotkeyLayout.defaultLayout(orderedActions: actions, dedicated: dedicated),
            lockedActions: locked, storage: TrainerShortcutStorage(moduleID: gameID, defaults: defaults)
        )
    }

    func isFixed(_ entry: Entry) -> Bool { if case .disableAll = entry.target { true } else { false } }
}

extension TrainerPackModel {
    /// Nil for a row without a shortcut.
    func shortcutText(_ id: String) -> String? { shortcuts.store.chords[.init(rawValue: id)]?.displayText }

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
    func performShortcut(_ id: String, receipt: ((Bool) -> Void)? = nil) {
        guard !shortcutSettingsPresented, let entry = shortcuts.entries.first(where: { $0.action.rawValue == id }) else {
            receipt?(false)
            return
        }
        let reason = switch entry.target {
        case .row(let row), .speed(let row, _): unavailableReason(row)
        case .paired(let action): pairedIssue(action)
        case .disableAll: disableAllIssue
        }
        guard services.admitShortcut(id, unavailable: reason) else { receipt?(false); return }
        let feedback = services.shortcutCompletion(connected ? .completed : .deferred)
        switch entry.target {
        case .disableAll: disableAll(completion: feedback)
        case .row(let row) where row.kind == .toggle: toggle(row, generation: controlGeneration(row.id), completion: feedback)
        case .row(let row): perform(row, generation: controlGeneration(row.id), completion: feedback)
        case .paired(let action): performPaired(action, generation: controlGeneration(action.id), completion: feedback)
        case .speed(let row, let decreasing):
            let finish = { (success: Bool) in
                feedback(success)
                receipt?(success)
            }
            guard let target = speedTarget(row, decreasing: decreasing) else { finish(false); return }
            set(row, to: target, generation: controlGeneration(row.id)) { [weak self] success in
                if success, let self, let speed = self.number(row.id) {
                    self.services.feedback.present("host.hotkeys.speedTarget",
                                                   arguments: [row.speedField.display(speed)], tone: .success)
                }
                finish(success)
            }
        }
    }

    /// Nil at the end of the range.
    private func speedTarget(_ row: Row, decreasing: Bool) -> Double? {
        guard let speed = number(row.id) else { return nil }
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
