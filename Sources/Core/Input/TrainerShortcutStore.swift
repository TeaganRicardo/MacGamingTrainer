import CoreFoundation
import Foundation

/// Outcome of importing a serialized shortcut snapshot from a saved Profile.
package enum TrainerShortcutProfileApplyResult: Equatable {
    case applied
    case unsupportedLayoutVersion(Int)
    case invalidLayoutVersion
    /// The stored layout is unreadable or newer, so it stays untouched.
    case storageUnavailable
}

/// Outcome of assigning one shortcut.
package enum TrainerShortcutSetResult<Action: Equatable>: Equatable {
    case applied
    case conflict(Action)
    /// The stored layout is unreadable or newer, so nothing changed.
    case storageUnavailable
}

extension TrainerHotkeyLayout {
    /// A stored shortcut layout version: 0 when absent, nil unless it is a
    /// non-negative integer. A Boolean, fraction, decimal or string is
    /// unreadable, so it never passes as an older layout to migrate.
    package static func storedLayoutVersion(in defaults: UserDefaults, forKey key: String) -> Int? {
        guard let value = defaults.object(forKey: key) else { return 0 }
        return nonnegativeInteger(value)
    }

    /// Reject Boolean and floating-point preferences even when Foundation
    /// can bridge them to a valid layout version or shortcut digit.
    package static func nonnegativeInteger(_ value: Any) -> Int? {
        if value is NSDecimalNumber { return nil }
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        let type = String(cString: number.objCType)
        guard type != "f", type != "d",
              let integer = Int(exactly: number), integer >= 0 else { return nil }
        return integer
    }
}

/// Module-scoped UserDefaults storage so each game's `<moduleID>.` key
/// namespace holds by construction at the Core/module boundary.
package struct TrainerShortcutStorage<Action: RawRepresentable> where Action.RawValue == String {
    let read: (Action) -> Any?
    let write: (Action, [String: Any]) -> Void
    let remove: (Action) -> Void
    let canWrite: () -> Bool
    let finalizePersistence: () -> Void
    let discardLegacy: () -> Void

    /// The first local layout keeps unversioned overrides at their existing keys.
    /// Profile snapshots have an independent version and migration path.
    package init(moduleID: String, defaults: UserDefaults, actionPrefix: String = "shortcut.",
                 storageAllowed: Bool = true, allowPersistence: Bool = true) {
        let key = "\(moduleID).shortcut.layoutVersion"
        let currentVersion = 1
        let canAccess = {
            storageAllowed && TrainerHotkeyLayout.storedLayoutVersion(in: defaults, forKey: key) == currentVersion
        }
        self.init(
            moduleID: moduleID,
            defaults: defaults,
            actionPrefix: actionPrefix,
            canRead: {
                canAccess() || storageAllowed && !allowPersistence &&
                    TrainerHotkeyLayout.storedLayoutVersion(in: defaults, forKey: key) == 0
            },
            canWrite: { allowPersistence && canAccess() }
        )
        // Only an accepted pack may commit the in-place migration before the store cleans up obsolete bindings.
        if storageAllowed && allowPersistence && TrainerHotkeyLayout.storedLayoutVersion(in: defaults, forKey: key) == 0 {
            defaults.set(currentVersion, forKey: key)
        }
    }

    /// Modules with historical layouts supply their own migration policy.
    package init(
        moduleID: String,
        defaults: UserDefaults,
        actionPrefix: String = "shortcut.",
        canRead: @escaping () -> Bool,
        canWrite: @escaping () -> Bool,
        finalizePersistence: @escaping () -> Void = {},
        discardLegacy: @escaping () -> Void = {}
    ) {
        precondition(!moduleID.isEmpty && !moduleID.contains("."), "moduleID must be a single module identifier")
        precondition(!actionPrefix.isEmpty, "actionPrefix must be non-empty")
        let prefix = "\(moduleID).\(actionPrefix)"
        self.canWrite = canWrite
        self.read = { action in
            guard canRead() else { return nil }
            return defaults.object(forKey: prefix + action.rawValue)
        }
        self.write = { action, value in
            guard canWrite() else { return }
            defaults.set(value, forKey: prefix + action.rawValue)
        }
        self.remove = { action in
            guard canWrite() else { return }
            defaults.removeObject(forKey: prefix + action.rawValue)
        }
        self.finalizePersistence = {
            guard canWrite() else { return }
            finalizePersistence()
        }
        self.discardLegacy = {
            guard canWrite() else { return }
            discardLegacy()
        }
    }
}

/// Shared module shortcut store with locked-chord protection, physical-key
/// conflict resolution, retired-action cleanup, and Profile import/export.
package struct TrainerShortcutStore<Action: Hashable & RawRepresentable> where Action.RawValue == String {
    package static var profileLayoutVersionKey: String { BackendProfileShortcutLayout.marker }
    package static var currentProfileLayoutVersion: Int { BackendProfileShortcutLayout.current }

    package private(set) var chords: [Action: HotkeyChord]
    package private(set) var overrides: [Action: HotkeyChord] = [:]

    private let orderedActions: [Action]
    private let defaultLayout: [Action: HotkeyChord]
    private let lockedActions: [Action: HotkeyChord]
    private let vacancies: [HotkeyChord]
    private let storage: TrainerShortcutStorage<Action>

    package init(
        orderedActions: [Action],
        defaultLayout: [Action: HotkeyChord],
        lockedActions: [Action: HotkeyChord] = [:],
        vacancies: [HotkeyChord] = [],
        storage: TrainerShortcutStorage<Action>,
        cleanupLegacy: () -> Void = {},
        migrateOverrides: (() -> [Action: HotkeyChord]?)? = nil
    ) {
        self.orderedActions = orderedActions
        self.defaultLayout = defaultLayout
        self.lockedActions = lockedActions
        self.vacancies = vacancies
        self.storage = storage
        self.chords = defaultLayout

        if let migrated = migrateOverrides?() {
            overrides = migrated
            rebuild()
            persist()
        } else {
            loadPersistedOverrides()
            rebuild()
        }
        cleanupLegacy()
    }

    /// A pack declares its released namespace/version. Historical aliases
    /// cannot reach outside that namespace or override a canonical binding.
    /// An alias whose chord another action already uses is not imported and
    /// stays stored until its chord is free or the player replaces the layout.
    package init(orderedActions: [Action], defaultLayout: [Action: HotkeyChord], lockedActions: [Action: HotkeyChord],
                 vacancies: [HotkeyChord] = [], moduleID: String, defaults: UserDefaults, storageVersion: Int, actionPrefix: String,
                 aliases: [String: Action], retired: [String], storageAllowed: Bool = true, allowPersistence: Bool = true) {
        let versionKey = "\(moduleID).shortcut.layoutVersion"
        let prefix = "\(moduleID).\(actionPrefix)"
        let version = { TrainerHotkeyLayout.storedLayoutVersion(in: defaults, forKey: versionKey) }
        let suffixes = orderedActions.map(\.rawValue) + Array(aliases.keys) + retired
        let canAccess = { storageAllowed && !suffixes.contains("layoutVersion") && version().map { $0 <= storageVersion } == true }
        let canWrite = { allowPersistence && canAccess() }
        let finalize: () -> Void = {
            guard canWrite() else { return }
            defaults.set(storageVersion, forKey: versionKey)
            for id in retired { defaults.removeObject(forKey: prefix + id) }
            for (id, action) in aliases where defaults.object(forKey: prefix + action.rawValue) != nil {
                defaults.removeObject(forKey: prefix + id)
            }
        }
        let migrate: () -> [Action: HotkeyChord]? = {
            // Released layouts can already have the declared version while
            // retaining older action names. Read aliases before retiring them.
            guard canAccess(), version() != storageVersion ||
                    aliases.keys.contains(where: { defaults.object(forKey: prefix + $0) != nil }) else { return nil }
            var result: [Action: HotkeyChord] = [:], occupied = Set(lockedActions.values.map(TrainerHotkeyLayout.identity))
            func take(_ id: String, for action: Action) {
                guard result[action] == nil, let raw = defaults.object(forKey: prefix + id), let chord = HotkeyChord(payload: raw),
                      occupied.insert(TrainerHotkeyLayout.identity(chord)).inserted else { return }
                result[action] = chord
            }
            let editable = orderedActions.filter { lockedActions[$0] == nil }
            // Every canonical binding comes first, so an alias cannot take the chord of a later action.
            for action in editable { take(action.rawValue, for: action) }
            for action in editable {
                for id in aliases.keys.filter({ aliases[$0] == action }).sorted() { take(id, for: action) }
            }
            return result
        }
        self.init(orderedActions: orderedActions, defaultLayout: defaultLayout, lockedActions: lockedActions, vacancies: vacancies,
            storage: TrainerShortcutStorage(moduleID: moduleID, defaults: defaults,
                actionPrefix: actionPrefix, canRead: canAccess, canWrite: canWrite, finalizePersistence: finalize,
                discardLegacy: { for id in aliases.keys { defaults.removeObject(forKey: prefix + id) } }),
            cleanupLegacy: finalize, migrateOverrides: migrate)
    }

    package func chord(_ action: Action) -> HotkeyChord {
        chords[action] ?? defaultLayout[action]!
    }

    /// Whether an edit can be saved. An unreadable or newer stored layout is
    /// kept as it is, so no edit may claim to apply.
    package var canEdit: Bool { storage.canWrite() }

    @discardableResult
    package mutating func reset() -> Bool {
        guard canEdit else { return false }
        overrides.removeAll()
        rebuild()
        persist()
        storage.discardLegacy()
        return true
    }

    package mutating func set(
        _ action: Action,
        chord proposed: HotkeyChord,
        conflictCandidates: [Action]? = nil
    ) -> TrainerShortcutSetResult<Action> {
        guard canEdit else { return .storageUnavailable }
        if let fixed = lockedActions[action] {
            return TrainerHotkeyLayout.sameKeys(proposed, fixed) ? .applied : .conflict(action)
        }
        if let locked = lockedAction(matching: proposed) {
            return .conflict(locked)
        }
        let candidates = conflictCandidates ?? orderedActions
        if let other = candidates.first(where: {
            $0 != action && TrainerHotkeyLayout.sameKeys(chord($0), proposed)
        }) {
            return .conflict(other)
        }

        if proposed == defaultLayout[action] {
            overrides[action] = nil
        } else {
            overrides[action] = proposed
        }
        rebuild()
        persist()
        return .applied
    }

    /// Snapshot of explicit user overrides and layout schema version for Profile storage.
    package func payload() -> [String: Any] {
        var result: [String: Any] = [
            Self.profileLayoutVersionKey: Self.currentProfileLayoutVersion,
        ]
        for action in orderedActions where lockedActions[action] == nil {
            if let explicit = overrides[action] {
                result[action.rawValue] = explicit.payload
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
        guard canEdit else { return .storageUnavailable }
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
        persist()
        // An alias blocked by the old layout may now have a free chord. It
        // belongs to that layout and must not reappear on the next launch.
        if replacesLayout { storage.discardLegacy() }
        return .applied
    }

    private func lockedAction(matching chord: HotkeyChord) -> Action? {
        orderedActions.first { action in
            guard let fixed = lockedActions[action] else { return false }
            return TrainerHotkeyLayout.sameKeys(chord, fixed)
        }
    }

    private mutating func loadPersistedOverrides() {
        overrides.removeAll()
        var seen = Set<TrainerHotkeyLayout.PhysicalKey>()
        for action in orderedActions where lockedActions[action] == nil {
            guard let saved = storage.read(action),
                  let parsed = HotkeyChord(payload: saved) else { continue }
            guard lockedAction(matching: parsed) == nil,
                  seen.insert(TrainerHotkeyLayout.identity(parsed)).inserted else {
                storage.remove(action)
                continue
            }
            overrides[action] = parsed
        }
        for lockedAction in lockedActions.keys {
            storage.remove(lockedAction)
        }
    }

    private mutating func rebuild() {
        overrides = overrides.filter { action, chord in
            lockedActions[action] == nil && lockedAction(matching: chord) == nil
        }
        chords = TrainerHotkeyLayout.resolvedLayout(
            orderedActions: orderedActions,
            defaults: defaultLayout,
            overrides: overrides,
            locked: lockedActions,
            vacancies: vacancies
        )
    }

    private func persist() {
        for action in orderedActions {
            if lockedActions[action] == nil, let explicit = overrides[action] {
                storage.write(action, explicit.payload)
            } else {
                storage.remove(action)
            }
        }
        storage.finalizePersistence()
    }
}
