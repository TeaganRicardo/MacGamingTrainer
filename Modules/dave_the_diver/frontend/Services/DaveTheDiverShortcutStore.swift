import Foundation
import TrainerCore

enum DaveTheDiverShortcutStore {
    static let orderedActions = DaveTheDiverCheats.catalog.definitions.compactMap {
        $0.shortcutID.flatMap(DaveShortcut.init(rawValue:))
    } + [.decreaseGameSpeed, .increaseGameSpeed, .disableAll]

    static func make(defaults: UserDefaults = .standard) -> TrainerShortcutStore<DaveShortcut> {
        // Reserve the former battery slot so existing default shortcuts stay put.
        let legacy = "infiniteBattery"
        var slots = orderedActions.map(\.rawValue)
        slots.insert(legacy, at: orderedActions.firstIndex(of: .autoHarpoon)!)
        let defaultsByID = TrainerHotkeyLayout.defaultLayout(orderedActions: slots, dedicated: [
            DaveShortcut.decreaseGameSpeed.rawValue: TrainerHotkeyLayout.decreaseSpeedChord,
            DaveShortcut.increaseGameSpeed.rawValue: TrainerHotkeyLayout.increaseSpeedChord,
            DaveShortcut.disableAll.rawValue: TrainerHotkeyLayout.disableAllChord
        ])
        let layout = Dictionary(uniqueKeysWithValues: orderedActions.map { ($0, defaultsByID[$0.rawValue]!) })
        var store = TrainerShortcutStore(
            orderedActions: orderedActions, defaultLayout: layout,
            lockedActions: [.disableAll: TrainerHotkeyLayout.disableAllChord],
            storage: TrainerShortcutStorage(moduleID: DaveTheDiverGameModule.descriptor.id, defaults: defaults)
        )
        // Prefer the existing tools override. Import a battery-only override
        // without displacing any other explicit binding or locked action.
        let oldKey = "\(DaveTheDiverGameModule.descriptor.id).shortcut.\(legacy)"
        if store.canEdit, let value = defaults.object(forKey: oldKey), let chord = HotkeyChord(payload: value) {
            if store.overrides[.infiniteItems] != nil ||
                store.set(.infiniteItems, chord: chord, conflictCandidates: Array(store.overrides.keys)) == .applied {
                defaults.removeObject(forKey: oldKey)
            }
        }
        return store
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

    func performShortcut(_ id: String, speedReceipt: ((Bool) -> Void)? = nil,
                         playFeatureFeedback: @escaping (TrainerHotkeyFeedback) -> Void = TrainerHotkeyFeedbackPlayer.play) {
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
        } else if let feature = DaveTheDiverCheats.catalog.definition(id: id), let control = switches[id] {
            let owner = services.targetObservation
            let targetEnabled = !control.enabled
            var feedback: TrainerHotkeyFeedback?
            var retired = false
            toggle(feature, reply: { [weak self] reply in
                guard let self, owner == services.targetObservation,
                      services.session.acceptsCurrentReply(reply) else { retired = true; return }
                guard reply.success else { return }
                // Only the receipt of this specific request can confirm its
                // effect. A desired-only reply cannot inherit an earlier
                // connected snapshot, even for the same PID.
                if reply.isIndependentTargetReply {
                    feedback = .deferred
                } else if let pid = reply.processTargetIdentifier, pid == owner.processIdentifier.map(Int.init),
                          let payload = reply.result, payload["pid"] as? Int == pid,
                          let connected = payload["connected"] as? Bool,
                          let live = payload["liveAvailable"] as? Bool {
                    if !connected || !live {
                        feedback = .deferred
                    } else if let available = payload["available"] as? [String],
                              let active = payload["active"] as? [String] {
                        feedback = !available.contains(id) ? .deferred :
                            (active.contains(id) == targetEnabled ? .completed : .unconfirmed)
                    } else {
                        feedback = .unconfirmed
                    }
                } else {
                    feedback = .unconfirmed
                }
            }, completion: { [weak self] success in
                guard let self, !retired, owner == services.targetObservation else { return }
                if !success {
                    playFeatureFeedback(.rejected)
                } else if let feedback {
                    playFeatureFeedback(feedback)
                }
            })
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
