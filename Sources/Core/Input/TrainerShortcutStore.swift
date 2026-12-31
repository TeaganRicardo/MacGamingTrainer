import CoreFoundation
import Foundation

/// Outcome of importing a serialized shortcut snapshot from a saved Profile.
package enum TrainerShortcutProfileApplyResult: Equatable {
    case applied
    case unsupportedLayoutVersion(Int)
    case invalidLayoutVersion
}

/// Outcome of assigning one shortcut.
package enum TrainerShortcutSetResult<Action: Equatable>: Equatable {
    case applied
    /// The keys or the action are fixed, so nothing changed.
    case conflict(Action)
}

extension TrainerHotkeyLayout {
    /// Reject Boolean and floating-point values even when Foundation
    /// can bridge them to a valid layout version.
    package static func nonnegativeInteger(_ value: Any) -> Int? {
        if value is NSDecimalNumber { return nil }
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        let type = String(cString: number.objCType)
        guard type != "f", type != "d",
              let integer = Int(exactly: number), integer >= 0 else { return nil }
        return integer
    }
}

/// One game's shortcut changes in this App process, in the form a Profile
/// stores them. A new model of the game starts from them; they never reach a disk.
package final class TrainerShortcutDraft {
    package var payload: [String: Any]
    package init(payload: [String: Any] = [:]) { self.payload = payload }
}

/// One game's shortcuts in memory: the page's defaults, the player's own keys,
/// and Profile import/export. Keys compare physically, never by their labels.
package struct TrainerShortcutStore<Action: Hashable & RawRepresentable> where Action.RawValue == String {
    package static var profileLayoutVersionKey: String { BackendProfileShortcutLayout.marker }
    package static var currentProfileLayoutVersion: Int { BackendProfileShortcutLayout.current }

    package private(set) var chords: [Action: HotkeyChord]
    package private(set) var overrides: [Action: HotkeyChord] = [:]

    private let orderedActions: [Action]
    private let defaultLayout: [Action: HotkeyChord]
    private let lockedActions: [Action: HotkeyChord]

    package init(
        orderedActions: [Action],
        defaultLayout: [Action: HotkeyChord],
        lockedActions: [Action: HotkeyChord] = [:]
    ) {
        self.orderedActions = orderedActions
        self.defaultLayout = defaultLayout
        self.lockedActions = lockedActions
        chords = defaultLayout
        rebuild()
    }

    package func chord(_ action: Action) -> HotkeyChord {
        chords[action] ?? defaultLayout[action]!
    }

    package mutating func reset() {
        overrides.removeAll()
        rebuild()
    }

    /// Assign keys. If another action uses them, the two actions exchange their
    /// current keys. No other action loses its keys.
    package mutating func set(_ action: Action, chord proposed: HotkeyChord) -> TrainerShortcutSetResult<Action> {
        let previous = chord(action)
        if lockedActions[action] != nil {
            return TrainerHotkeyLayout.sameKeys(proposed, previous) ? .applied : .conflict(action)
        }
        if let locked = lockedAction(matching: proposed) { return .conflict(locked) }
        // Nothing to change. Keys that a displaced action got by itself do not become its own.
        if TrainerHotkeyLayout.sameKeys(proposed, previous) { return .applied }

        let other = orderedActions.first { $0 != action && TrainerHotkeyLayout.sameKeys(chord($0), proposed) }
        var staged = self
        staged.assign(proposed, to: action)
        if let other { staged.assign(previous, to: other) }
        staged.rebuild(keeping: chords)
        if let other {
            let exchanged = orderedActions.allSatisfy { candidate in
                let expected = candidate == action ? proposed : candidate == other ? previous : chord(candidate)
                return TrainerHotkeyLayout.sameKeys(staged.chord(candidate), expected)
            }
            guard exchanged else { return .conflict(other) }
        }
        self = staged
        return .applied
    }

    /// An action's own default needs no override.
    private mutating func assign(_ chord: HotkeyChord, to action: Action) {
        let isDefault = defaultLayout[action].map { TrainerHotkeyLayout.sameKeys($0, chord) } == true
        overrides[action] = isDefault ? nil : chord
    }

    /// The player's own keys and the layout version, as a Profile stores them. A displaced
    /// action is included only if loading them would otherwise give it other keys than now.
    package func payload() -> [String: Any] {
        var kept = overrides
        while true {
            let layout = resolved(kept)
            guard let moved = orderedActions.first(where: {
                kept[$0] == nil && layout[$0].map(TrainerHotkeyLayout.identity) != chords[$0].map(TrainerHotkeyLayout.identity)
            }) else { break }
            kept[moved] = chord(moved)
        }
        var result: [String: Any] = [
            Self.profileLayoutVersionKey: Self.currentProfileLayoutVersion,
        ]
        for action in orderedActions where lockedActions[action] == nil {
            if let chord = kept[action] {
                result[action.rawValue] = chord.payload
            }
        }
        return result
    }

    @discardableResult
    package mutating func applyProfile(
        _ values: [String: Any],
        legacyDefaultTables: [[String: HotkeyChord]] = [],
        completeLegacyLayouts: [[String]] = [],
        legacyActionAliases: [String: Action] = [:]
    ) -> TrainerShortcutProfileApplyResult {
        let isCurrentPayload: Bool
        if let rawVersion = values[Self.profileLayoutVersionKey] {
            guard let version = TrainerHotkeyLayout.nonnegativeInteger(rawVersion), version > 0 else {
                return .invalidLayoutVersion
            }
            guard version == Self.currentProfileLayoutVersion else { return .unsupportedLayoutVersion(version) }
            isCurrentPayload = true
        } else {
            isCurrentPayload = false
        }
        var legacyKeysByAction: [Action: [String]] = [:]
        for (legacyKey, canonicalAction) in legacyActionAliases {
            legacyKeysByAction[canonicalAction, default: []].append(legacyKey)
        }
        for action in legacyKeysByAction.keys {
            legacyKeysByAction[action]?.sort()
        }

        var patch: [Action: HotkeyChord] = [:]
        var patchTokens = Set<TrainerHotkeyLayout.PhysicalKey>()

        let editable = orderedActions.filter { lockedActions[$0] == nil }
        // Canonical names come first, so an alias cannot take the chord of a later action.
        for action in editable.filter({ values[$0.rawValue] != nil }) + editable.filter({ values[$0.rawValue] == nil }) {
            var matchedKey: String?
            var rawValue: Any?
            if let canonicalValue = values[action.rawValue] {
                matchedKey = action.rawValue
                rawValue = canonicalValue
            } else if let aliases = legacyKeysByAction[action] {
                for alias in aliases {
                    if let aliasValue = values[alias] {
                        matchedKey = alias
                        rawValue = aliasValue
                        break
                    }
                }
            }
            guard let matchedKey,
                  let value = rawValue,
                  let proposed = HotkeyChord(payload: value),
                  lockedAction(matching: proposed) == nil else { continue }
            if !isCurrentPayload,
               legacyDefaultTables.contains(where: { $0[matchedKey] == proposed || $0[action.rawValue] == proposed }) {
                // Historical full-layout Profiles persisted computed defaults as
                // explicit bindings; re-derive them under the active order.
                continue
            }
            let identity = TrainerHotkeyLayout.identity(proposed)
            guard patchTokens.insert(identity).inserted else { continue }
            patch[action] = proposed
        }

        let replacesLayout = isCurrentPayload || completeLegacyLayouts.contains { layout in
            !layout.isEmpty && layout.allSatisfy { values[$0] != nil }
        }
        if replacesLayout {
            overrides = patch
        } else {
            // An unversioned or empty shortcut section (for example, legacy
            // Profiles without shortcuts) leaves current bindings unchanged.
            guard !patch.isEmpty else { return .applied }
            for action in orderedActions where patch[action] == nil {
                if let existing = overrides[action],
                   patchTokens.contains(TrainerHotkeyLayout.identity(existing)) {
                    overrides[action] = nil
                }
            }
            for (action, proposed) in patch {
                overrides[action] = proposed
            }
        }

        rebuild()
        return .applied
    }

    private func lockedAction(matching chord: HotkeyChord) -> Action? {
        orderedActions.first { action in
            guard let fixed = lockedActions[action] else { return false }
            return TrainerHotkeyLayout.sameKeys(chord, fixed)
        }
    }

    private mutating func rebuild(keeping current: [Action: HotkeyChord] = [:]) {
        overrides = overrides.filter { action, chord in
            lockedActions[action] == nil && lockedAction(matching: chord) == nil
        }
        chords = resolved(overrides, keeping: current)
    }

    private func resolved(_ overrides: [Action: HotkeyChord], keeping current: [Action: HotkeyChord] = [:]) -> [Action: HotkeyChord] {
        TrainerHotkeyLayout.resolvedLayout(
            orderedActions: orderedActions,
            defaults: defaultLayout,
            overrides: overrides,
            locked: lockedActions,
            keeping: current
        )
    }
}
