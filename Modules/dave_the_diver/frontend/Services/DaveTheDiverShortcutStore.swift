import Foundation
import TrainerCore

enum DaveShortcut: String {
    case oxygen, damage, ammo, infiniteDrones, infiniteTraps, weightless, stealth, perfectCatch, infiniteBattery
    case infiniteWasabi, infiniteStamina, patientCustomers
    case autoHarpoon, freezeFish, infiniteItems
    case moneyMultiplier, itemMultiplier, noMaterialConsume, perfectServiceResult, fishFarmIgnoreDensity
    case decreaseGameSpeed, increaseGameSpeed, disableAll
}

enum DaveTheDiverShortcutStore {
    static let orderedActions = DaveTheDiverCheats.catalog.definitions.compactMap {
        $0.shortcutID.flatMap(DaveShortcut.init(rawValue:))
    } + [.decreaseGameSpeed, .increaseGameSpeed, .disableAll]

    static func make(defaults: UserDefaults = .standard) -> TrainerShortcutStore<DaveShortcut> {
        let layout = TrainerHotkeyLayout.defaultLayout(orderedActions: orderedActions, dedicated: [
            .decreaseGameSpeed: TrainerHotkeyLayout.decreaseSpeedChord,
            .increaseGameSpeed: TrainerHotkeyLayout.increaseSpeedChord,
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
            HotkeyBinding(actionID: $0.rawValue, chord: shortcuts.chord($0), hold: heldSpeedShortcut($0))
        })
    }

    private func speedTarget(_ action: DaveShortcut) -> Double {
        DaveWorkbenchPercent.gameSpeed.speedShortcutTarget(desiredSpeed, decreasing: action == .decreaseGameSpeed)
    }

    func heldSpeedShortcut(_ action: DaveShortcut) -> TrainerHeldHotkey? {
        guard action == .decreaseGameSpeed || action == .increaseGameSpeed else { return nil }
        return TrainerHeldHotkey(owner: { [weak self] in
            guard let self, !showShortcuts, valueReason(.gameSpeed) == nil,
                  Float(speedTarget(action)) != Float(desiredSpeed) else { return nil }
            return editGeneration
        }, step: { [weak self] receipt in
            guard let self else { receipt(false); return }
            performShortcut(action.rawValue, speedReceipt: receipt)
        })
    }

    func performShortcut(_ id: String, speedReceipt: ((Bool) -> Void)? = nil) {
        guard !showShortcuts, let action = DaveShortcut(rawValue: id) else {
            speedReceipt?(false)
            return
        }
        let reason: TrainerTextToken? = switch action {
        case .disableAll: disableAllReason
        case .decreaseGameSpeed, .increaseGameSpeed: valueReason(.gameSpeed)
        default: featureReason(id)
        }
        guard services.admitShortcut(id, unavailable: reason) else {
            speedReceipt?(false)
            return
        }
        if action == .disableAll {
            disableAll(completion: services.shortcutCompletion())
        } else if action == .decreaseGameSpeed || action == .increaseGameSpeed {
            setSpeed(speedTarget(action)) { [weak self] target in
                defer { speedReceipt?(target != nil) }
                guard let self else { return }
                guard let target else {
                    TrainerHotkeyFeedbackPlayer.play(.rejected)
                    return
                }
                services.feedback.present("host.hotkeys.speedTarget",
                    arguments: [DaveWorkbenchPercent.gameSpeed.display(target)], tone: .success)
                TrainerHotkeyFeedbackPlayer.play(.completed)
            }
        } else if let feature = DaveTheDiverCheats.catalog.definition(id: id) {
            toggle(feature, completion: services.shortcutCompletion(connected && available.contains(id) ? .completed : .deferred))
        }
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
