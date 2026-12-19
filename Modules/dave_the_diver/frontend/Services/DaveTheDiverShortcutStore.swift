import Foundation
import TrainerCore

enum DaveShortcut: String {
    case oxygen, damage, ammo, infiniteDrones, infiniteTraps, weightless, stealth, perfectCatch, infiniteBattery
    case infiniteWasabi, infiniteStamina, patientCustomers
    case decreaseGameSpeed, increaseGameSpeed, disableAll
}

enum DaveTheDiverShortcutStore {
    static let orderedActions = DaveTheDiverCheats.catalog.definitions.compactMap {
        $0.shortcutID.flatMap(DaveShortcut.init(rawValue:))
    } + [.decreaseGameSpeed, .increaseGameSpeed, .disableAll]

    static func make(defaults: UserDefaults = .standard) -> TrainerShortcutStore<DaveShortcut> {
        let modifiers = HotkeyChord.controlModifier | HotkeyChord.optionModifier
        let layout = TrainerHotkeyLayout.defaultLayout(orderedActions: orderedActions, dedicated: [
            .decreaseGameSpeed: HotkeyChord(keyCode: 27, modifiers: modifiers, keyLabel: "−"),
            .increaseGameSpeed: HotkeyChord(keyCode: 24, modifiers: modifiers, keyLabel: "+"),
            .disableAll: TrainerHotkeyLayout.disableAllChord
        ])
        return TrainerShortcutStore(
            orderedActions: orderedActions, defaultLayout: layout,
            lockedActions: [.disableAll: TrainerHotkeyLayout.disableAllChord],
            storage: TrainerShortcutStorage(moduleID: DaveTheDiverGameModule.descriptor.id, defaults: defaults)
        )
    }
}

extension DaveTheDiverModel {
    func shortcutText(_ id: String) -> String? {
        DaveShortcut(rawValue: id).map { shortcuts.chord($0).displayText }
    }

    func installShortcuts() {
        hotkeys.register(DaveTheDiverShortcutStore.orderedActions.map {
            HotkeyBinding(actionID: $0.rawValue, chord: shortcuts.chord($0))
        })
    }

    func performShortcut(_ id: String) {
        guard !showShortcuts, let action = DaveShortcut(rawValue: id) else { return }
        if action == .disableAll { disableAll(); return }
        // A scene change can leave some unrelated controls available. Refresh
        // the requested capability once, without queuing a future write.
        let capability = action == .decreaseGameSpeed || action == .increaseGameSpeed ? "gameSpeed" : id
        if connected, canRefreshFromHost, !available.contains(capability) {
            refreshStatus { [weak self] in
                guard let self, !showShortcuts else { return }
                applyShortcut(action)
            }
            return
        }
        applyShortcut(action)
    }

    private func applyShortcut(_ action: DaveShortcut) {
        if action == .decreaseGameSpeed || action == .increaseGameSpeed {
            guard let speed = values[.gameSpeed] else { return }
            let step: Double = action == .decreaseGameSpeed ? -1 : 1
            let range = bounds(.gameSpeed)
            setValue(.gameSpeed, min(range.upperBound, max(range.lowerBound, ((speed * 10).rounded() + step) / 10)))
            return
        }
        if let feature = DaveTheDiverCheats.catalog.definition(id: action.rawValue) { toggle(feature) }
    }

    func setShortcut(_ id: String, chord: HotkeyChord) -> TrainerShortcutAssignmentResult {
        guard let action = DaveShortcut(rawValue: id), action != .disableAll else {
            return .rejected(messageKey: "host.hotkeys.unrecognized")
        }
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
}
