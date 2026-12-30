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
    private let aliases: [String: TrainerPackShortcut]
    private let profileDefaults: [[String: HotkeyChord]]
    private let completeProfiles: [[String]]

    init(_ workbench: GamePackWorkbench, gameID: String, defaults: UserDefaults, storageAllowed: Bool = true, allowPersistence: Bool = true) {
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
                entries.append(.init(action: .init(rawValue: paired.id), title: paired.shortcutTitle ?? row.title, icon: .declared(row.icon), target: .paired(paired)))
            }
        }
        if workbench.session.disableAll != nil {
            let action = TrainerPackShortcut(.disableAll)
            entries.append(.init(action: action, title: "host.disableAll", icon: TrainerSemanticIcon.Tool.disableAll, target: .disableAll))
            dedicated[action] = TrainerHotkeyLayout.disableAllChord
            locked[action] = TrainerHotkeyLayout.disableAllChord
        }
        if let layout = workbench.shortcuts {
            let byID = Dictionary(uniqueKeysWithValues: entries.map { ($0.action.rawValue, $0) })
            entries = layout.slots.compactMap { $0.flatMap { byID[$0] } }
            let actions = entries.map(\.action)
            let slots = layout.slots.map { $0.map(TrainerPackShortcut.init(rawValue:)) }
            let aliasMap = layout.aliases.mapValues(TrainerPackShortcut.init(rawValue:))
            aliases = aliasMap
            let legacyTables = layout.legacyProfileDefaults.map { table in table.mapValues {
                HotkeyChord(keyCode: $0.keyCode, modifiers: $0.modifiers, keyLabel: $0.keyLabel)
            } }
            profileDefaults = legacyTables.map { table in
                var canonical = table
                for old in aliasMap.keys.sorted() {
                    let action = aliasMap[old]!
                    if canonical[action.rawValue] == nil { canonical[action.rawValue] = table[old] }
                }
                return canonical
            }
            let known = Set(actions.map(\.rawValue))
            completeProfiles = legacyTables.flatMap { table in
                let raw = table.keys.filter { known.contains($0) || aliasMap[$0] != nil }.sorted()
                return [raw, raw.map { aliasMap[$0]?.rawValue ?? $0 }]
            }
            var vacancies = [HotkeyChord]()
            let defaultsByAction = TrainerHotkeyLayout.explicitLayout(slots: slots, dedicated: dedicated) { vacancies.append($0) }
            store = TrainerShortcutStore(orderedActions: actions,
                defaultLayout: defaultsByAction, lockedActions: locked, vacancies: vacancies,
                moduleID: gameID, defaults: defaults, storageVersion: layout.storageVersion, actionPrefix: layout.actionPrefix,
                aliases: aliasMap, retired: layout.retired, storageAllowed: storageAllowed, allowPersistence: allowPersistence)
        } else {
            let actions = entries.map(\.action)
            aliases = [:]
            profileDefaults = []
            completeProfiles = []
            store = TrainerShortcutStore(
                orderedActions: actions, defaultLayout: TrainerHotkeyLayout.defaultLayout(orderedActions: actions, dedicated: dedicated),
                lockedActions: locked, storage: TrainerShortcutStorage(moduleID: gameID, defaults: defaults, storageAllowed: storageAllowed, allowPersistence: allowPersistence)
            )
        }
        self.entries = entries
    }

    mutating func applyProfile(_ values: [String: Any]) -> TrainerShortcutProfileApplyResult {
        store.applyProfile(values, legacyDefaultTables: profileDefaults,
                           completeLegacyLayouts: completeProfiles, legacyActionAliases: aliases)
    }

    func isFixed(_ entry: Entry) -> Bool { if case .disableAll = entry.target { true } else { false } }
}
