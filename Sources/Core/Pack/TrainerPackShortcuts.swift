import Foundation

/// A Profile stores a shortcut under the ID of its row or the name Core reserves for it.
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

    init(_ workbench: GamePackWorkbench) {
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
        let actions = entries.map(\.action), declared = workbench.shortcuts
        let aliasMap = (declared?.aliases ?? [:]).mapValues(TrainerPackShortcut.init(rawValue:))
        let legacyTables = (declared?.legacyProfileDefaults ?? []).map { table in table.mapValues {
            HotkeyChord(keyCode: $0.keyCode, modifiers: $0.modifiers, keyLabel: $0.keyLabel)
        } }
        aliases = aliasMap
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
        store = TrainerShortcutStore(
            orderedActions: actions, defaultLayout: TrainerHotkeyLayout.defaultLayout(orderedActions: actions, dedicated: dedicated),
            lockedActions: locked)
        self.entries = entries
    }

    /// Continue this session's layout. The draft then names this version's IDs, so that
    /// a later version needs only its own aliases.
    init(_ workbench: GamePackWorkbench, draft: TrainerShortcutDraft) {
        self.init(workbench)
        _ = applyProfile(draft.payload)
        draft.payload = store.payload()
    }

    mutating func applyProfile(_ values: [String: Any]) -> TrainerShortcutProfileApplyResult {
        store.applyProfile(values, legacyDefaultTables: profileDefaults,
                           completeLegacyLayouts: completeProfiles, legacyActionAliases: aliases)
    }

    func isFixed(_ entry: Entry) -> Bool { if case .disableAll = entry.target { true } else { false } }
}
