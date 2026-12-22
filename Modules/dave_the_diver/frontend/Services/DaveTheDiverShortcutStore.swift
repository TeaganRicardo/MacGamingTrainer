import Foundation
import TrainerCore

enum DaveShortcut: String {
    case oxygen, damage, ammo, infiniteDrones, infiniteTraps, weightless, stealth, perfectCatch, infiniteBattery
    case infiniteWasabi, infiniteStamina, patientCustomers, perfectServiceResult
    case autoHarpoon, freezeFish, infiniteItems, infiniteToolCharges, noMaterialConsume
    case moneyMultiplier, itemMultiplier
    case decreaseGameSpeed, increaseGameSpeed, disableAll
}

enum DaveTheDiverShortcutStore {
    static let orderedActions = (
        DaveTheDiverCheats.commonToggles.compactMap { $0.shortcutID.flatMap(DaveShortcut.init(rawValue:)) }
        + [.moneyMultiplier, .itemMultiplier]
        + DaveTheDiverCheats.fishingToggles.compactMap { $0.shortcutID.flatMap(DaveShortcut.init(rawValue:)) }
        + DaveTheDiverCheats.restaurantToggles.compactMap { $0.shortcutID.flatMap(DaveShortcut.init(rawValue:)) }
    ) + [.decreaseGameSpeed, .increaseGameSpeed, .disableAll]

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
        if action == .decreaseGameSpeed || action == .increaseGameSpeed {
            let points = action == .decreaseGameSpeed ? -10 : 10
            setValue(.gameSpeed, DaveWorkbenchPercent.gameSpeed.offset(desiredSpeed, by: points))
            return
        }
        if action == .infiniteToolCharges {
            toggle(DaveTheDiverCheats.infiniteToolCharges)
            return
        }
        if action == .moneyMultiplier {
            toggleMultiplier(.moneyMultiplier)
            return
        }
        if action == .itemMultiplier {
            toggleMultiplier(.itemMultiplier)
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
