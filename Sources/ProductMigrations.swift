import Foundation
import TrainerCore

/// Upgrade preferences from the released built-in product before installed Packs
/// are discovered. Only this trusted product code may interpret old global keys.
enum TrainerProductMigrations {
    static func prepareShortcutStorage(defaults: UserDefaults) -> Set<String> {
        LegacyHades2Shortcuts.prepare(defaults) ? [] : ["hades2"]
    }
}

/// Released v3–v9 mappings, frozen independently of all installed Pack declarations.
private enum LegacyHades2Shortcuts {
    private enum Action: String, CaseIterable {
        case invincibility, infiniteHealth, infiniteMana, infiniteMoney, infiniteRerolls
        case forceEnableRerolls, instantCastCooldown, hexAlwaysReady, infiniteAmmo, autoMiniGames
        case decreaseGameSpeed, increaseGameSpeed
        case boonRarityEnabled, openSellTraits
        case moneyMultiplierEnabled, resourceMultiplierEnabled
        case generateFlora, generateMining, generateDigging, generateShades, generateFishing, matureGarden
        case applyWorldExit, applyNextOccurrence, generateChamberFacility, generateChaosGate
        case spawnOlympian, spawnPickup, spawnSpecial
        case disableAll

        static let legacyDigitActions: [Action] = [
            .invincibility, .infiniteHealth, .infiniteMana, .instantCastCooldown, .hexAlwaysReady,
            .infiniteAmmo, .autoMiniGames, .moneyMultiplierEnabled, .disableAll,
        ]
    }

    private static let currentLayoutVersion = 9
    private static let moduleNamespace = "hades2"
    private static let layoutVersionKey = "hades2.shortcut.layoutVersion"
    private static let legacyLayoutVersionKey = "shortcut.layoutVersion"
    private static let lastLegacyLayoutVersion = 6
    private static let legacyActionAliases: [String: Action] = [
        "godMode": .invincibility, "applyNextRoomReward": .applyWorldExit,
    ]
    private static let retiredSuffixes = [
        "gardenQoL", "damageEnabled", "forceLegendary", "forceDuo", "acquireChaosPair", "acquireExactBoon",
    ]
    private static let retiredAndAliasSuffixes = retiredSuffixes + legacyActionAliases.keys.sorted()

    /// Frozen key sequence used only to recognize the released v4 defaults.
    private static let legacyV4Keys: [(keyCode: UInt32, label: String)] = [
        (18, "1"), (19, "2"), (20, "3"), (21, "4"), (23, "5"),
        (22, "6"), (26, "7"), (28, "8"), (25, "9"),
        (0, "A"), (11, "B"), (8, "C"), (2, "D"), (14, "E"), (3, "F"), (5, "G"),
        (4, "H"), (34, "I"), (38, "J"), (40, "K"), (37, "L"), (46, "M"), (45, "N"),
        (31, "O"), (35, "P"), (12, "Q"), (15, "R"), (1, "S"), (17, "T"), (32, "U"),
        (9, "V"), (13, "W"), (7, "X"), (16, "Y"), (6, "Z"),
    ]

    /// Historical v4 migration only. Do not use this for active allocation.
    private static func controlOptionDefault(index: Int) -> HotkeyChord? {
        guard legacyV4Keys.indices.contains(index) else { return nil }
        let key = legacyV4Keys[index]
        return HotkeyChord(
            keyCode: key.keyCode,
            modifiers: HotkeyChord.controlModifier | HotkeyChord.optionModifier,
            keyLabel: key.label
        )
    }

    /// Frozen ordering used only to recognize defaults written by released
    /// shortcut layouts. Active allocation follows the ordered workbench catalog.
    private static let legacyV4ActionOrder: [String] = [
        "invincibility", "infiniteHealth", "infiniteMana", "instantCastCooldown", "hexAlwaysReady",
        "infiniteAmmo", "damageEnabled", "autoMiniGames", "gardenQoL", "boonRarityEnabled",
        "forceEnableRerolls", "forceLegendary", "forceDuo", "moneyMultiplierEnabled",
        "resourceMultiplierEnabled", "spawnOlympian", "spawnPickup", "spawnSpecial",
        "applyNextRoomReward", "disableAll",
    ]

    private static let legacyV3DefaultDigits: [String: Int] = [
        "invincibility": 1, "infiniteHealth": 2, "infiniteMana": 3, "instantCastCooldown": 4,
        "hexAlwaysReady": 5, "infiniteAmmo": 6, "damageEnabled": 7, "autoMiniGames": 8,
        "moneyMultiplierEnabled": 9, "disableAll": 0,
    ]

    /// Return false only when an obsolete global layout cannot be read and
    /// the namespace has not yet been committed. The current Pack store must
    /// not convert that ambiguous state into a newly writable namespace.
    static func prepare(_ defaults: UserDefaults) -> Bool {
        guard let stored = TrainerHotkeyLayout.storedLayoutVersion(in: defaults, forKey: layoutVersionKey),
              stored <= currentLayoutVersion else {
            // The scoped store itself handles unreadable or newer layouts.
            return true
        }
        guard compatibleVersions(in: defaults) != nil else { return false }
        if stored == currentLayoutVersion {
            // Finishing an interrupted cleanup must not rewrite canonical bindings.
            finalizePersistence(defaults)
            return true
        }
        let hasScopedData = defaults.object(forKey: layoutVersionKey) != nil
            || Action.allCases.contains { defaults.object(forKey: namespacedKey(suffix: $0.rawValue)) != nil }
            || retiredAndAliasSuffixes.contains { defaults.object(forKey: namespacedKey(suffix: $0)) != nil }
        guard hasScopedData || hasLegacyUnprefixedKeys(defaults) else { return true }

        let canAccessLayout = { Self.compatibleVersions(in: defaults) != nil }
        _ = TrainerShortcutStore(
            orderedActions: Action.allCases,
            defaultLayout: defaultLayout(),
            lockedActions: [.disableAll: TrainerHotkeyLayout.disableAllChord],
            storage: TrainerShortcutStorage(
                moduleID: moduleNamespace, defaults: defaults, actionPrefix: "shortcut.action.",
                canRead: canAccessLayout, canWrite: canAccessLayout,
                finalizePersistence: { Self.finalizePersistence(defaults) }
            ),
            cleanupLegacy: { Self.finalizePersistence(defaults) },
            migrateOverrides: { Self.migrateHistoricalOverrides(defaults) }
        )
        return true
    }

    private static func defaultLayout() -> [Action: HotkeyChord] {
        let slots: [Action?] = Action.allCases.flatMap { action in
            action == .openSellTraits ? [action, nil, nil] : [action]
        }
        return TrainerHotkeyLayout.explicitLayout(slots: slots, dedicated: [
            .decreaseGameSpeed: TrainerHotkeyLayout.decreaseSpeedChord,
            .increaseGameSpeed: TrainerHotkeyLayout.increaseSpeedChord,
            .disableAll: TrainerHotkeyLayout.disableAllChord,
        ])
    }

    private static func compatibleVersions(in defaults: UserDefaults) -> (stored: Int, legacy: Int?)? {
        guard let stored = TrainerHotkeyLayout.storedLayoutVersion(in: defaults, forKey: layoutVersionKey),
              stored <= currentLayoutVersion else { return nil }
        let legacy = TrainerHotkeyLayout.storedLayoutVersion(in: defaults, forKey: legacyLayoutVersionKey)
            .flatMap { $0 <= lastLegacyLayoutVersion ? $0 : nil }
        // The current namespace needs no migration from an obsolete store.
        guard stored == currentLayoutVersion || legacy != nil else { return nil }
        return (stored, legacy)
    }

    private static func finalizePersistence(_ defaults: UserDefaults) {
        guard let versions = compatibleVersions(in: defaults) else { return }
        if versions.stored < currentLayoutVersion {
            defaults.set(currentLayoutVersion, forKey: layoutVersionKey)
        }
        remove(retiredSuffixes.map(namespacedKey), from: defaults)
        // The installed pack still imports these names, some only once their chord is free.
        remove(legacyActionAliases.filter { defaults.object(forKey: namespacedKey(suffix: $0.value.rawValue)) != nil }
            .keys.map(namespacedKey), from: defaults)
        if versions.legacy != nil { removeLegacyKeys(defaults) }
    }

    private static func migrateHistoricalOverrides(_ defaults: UserDefaults) -> [Action: HotkeyChord]? {
        guard let versions = compatibleVersions(in: defaults),
              versions.stored < currentLayoutVersion, let legacyVersion = versions.legacy else { return nil }
        let storedVersion = versions.stored
        if storedVersion >= 7 {
            // Version 7+ already promoted overrides to `hades2.shortcut.action.*`. Never let
            // leftover unprefixed keys or stale v1-v5 markers overwrite or wipe committed v7+ bindings.
            if legacyVersion == lastLegacyLayoutVersion {
                return migrateV6Unprefixed(defaults, preserveNamespaced: true)
            }
            return migrateV7Namespaced(defaults)
        }
        if legacyVersion == lastLegacyLayoutVersion { return migrateV6Unprefixed(defaults, preserveNamespaced: false) }
        if legacyVersion == 5 { return migrateV5Identity(defaults) }
        if legacyVersion == 4 { return migrateV4Layout(defaults) }
        if legacyVersion == 3 { return migrateV3Digits(defaults) }
        if legacyVersion > 0 || hasLegacyUnprefixedKeys(defaults) {
            // Pre-v3 layouts have already had two historical migrations in released builds.
            return [:]
        }
        if hasNamespacedAliasKeys(defaults) {
            return migrateV7Namespaced(defaults)
        }
        return nil
    }

    private struct Stored {
        let value: Any
        var isAlias = false
    }

    /// An action's own name comes first, so an alias cannot take the chord of a later action.
    private static func overrides(_ stored: (Action) -> Stored?) -> [Action: HotkeyChord] {
        var result: [Action: HotkeyChord] = [:]
        var used = Set<String>()
        let found = Action.allCases.compactMap { action in stored(action).map { (action, $0) } }
        for (action, stored) in found.filter({ !$0.1.isAlias }) + found.filter({ $0.1.isAlias }) {
            guard let parsed = HotkeyChord(payload: stored.value),
                  !TrainerHotkeyLayout.sameKeys(parsed, TrainerHotkeyLayout.disableAllChord),
                  used.insert(TrainerHotkeyLayout.identity(parsed)).inserted else { continue }
            result[action] = parsed
        }
        return result
    }

    private static func migrateV7Namespaced(_ defaults: UserDefaults) -> [Action: HotkeyChord] {
        overrides { namespacedObject(for: $0, in: defaults) }
    }

    private static func migrateV6Unprefixed(
        _ defaults: UserDefaults, preserveNamespaced: Bool
    ) -> [Action: HotkeyChord] {
        overrides { action in
            (preserveNamespaced ? namespacedObject(for: action, in: defaults) : nil)
                ?? unprefixedObject(for: action, in: defaults)
        }
    }

    private static func migrateV5Identity(_ defaults: UserDefaults) -> [Action: HotkeyChord] {
        var result: [Action: HotkeyChord] = [:]
        var used = Set<String>()
        for action in Action.allCases {
            let value = legacyObject(for: action, in: defaults)
            guard let value,
                  let parsed = HotkeyChord(payload: value) else { continue }
            guard used.insert(TrainerHotkeyLayout.identity(parsed)).inserted else { continue }
            result[action] = parsed
        }
        return result
    }

    private static func migrateV3Digits(_ defaults: UserDefaults) -> [Action: HotkeyChord] {
        var result: [Action: HotkeyChord] = [:]
        var used = Set<String>()
        for action in Action.legacyDigitActions {
            guard let digit = legacyObject(for: action, in: defaults) as? Int,
                  digit != legacyV3DefaultDigits[action.rawValue],
                  let chord = HotkeyChord.controlOptionDigit(digit) else { continue }
            guard used.insert(TrainerHotkeyLayout.identity(chord)).inserted else { continue }
            result[action] = chord
        }
        return result
    }

    private static func migrateV4Layout(_ defaults: UserDefaults) -> [Action: HotkeyChord] {
        var result: [Action: HotkeyChord] = [:]
        let currentDefaults = legacyV4DefaultLayout()
        let brokenDefaults = knownBrokenV4MigratedLayout()
        var used = Set<String>()

        for identity in legacyV4ActionOrder {
            guard let action = Action(rawValue: identity) ?? legacyActionAliases[identity],
                  let value = defaults.object(forKey: "shortcut.action.\(identity)") ?? legacyObject(for: action, in: defaults),
                  let parsed = HotkeyChord(payload: value) else { continue }
            if parsed == currentDefaults[identity] || parsed == brokenDefaults[identity] {
                continue
            }
            guard used.insert(TrainerHotkeyLayout.identity(parsed)).inserted else { continue }
            result[action] = parsed
        }
        return result
    }

    private static func legacyV4DefaultLayout() -> [String: HotkeyChord] {
        Dictionary(uniqueKeysWithValues: legacyV4ActionOrder.enumerated().compactMap { index, action in
            Self.controlOptionDefault(index: index).map { (action, $0) }
        })
    }

    private static func knownBrokenV4MigratedLayout() -> [String: HotkeyChord] {
        var layout = legacyV4DefaultLayout()
        for identity in legacyV4ActionOrder {
            guard let digit = legacyV3DefaultDigits[identity],
                  let proposed = HotkeyChord.controlOptionDigit(digit) else { continue }
            if let other = legacyV4ActionOrder.first(where: {
                $0 != identity && layout[$0].map(TrainerHotkeyLayout.identity) == TrainerHotkeyLayout.identity(proposed)
            }) {
                layout[other] = layout[identity]
            }
            layout[identity] = proposed
        }
        return layout
    }

    private static func aliases(for action: Action) -> [String] {
        legacyActionAliases.compactMap { alias, target in
            target == action ? alias : nil
        }.sorted()
    }

    private static func namespacedKey(suffix: String) -> String {
        "\(moduleNamespace).shortcut.action.\(suffix)"
    }

    private static func namespacedObject(for action: Action, in defaults: UserDefaults) -> Stored? {
        stored(for: action, in: defaults, key: namespacedKey)
    }

    private static func unprefixedObject(for action: Action, in defaults: UserDefaults) -> Stored? {
        stored(for: action, in: defaults) { "shortcut.action.\($0)" }
    }

    private static func stored(for action: Action, in defaults: UserDefaults, key: (String) -> String) -> Stored? {
        if let value = defaults.object(forKey: key(action.rawValue)) { return Stored(value: value) }
        for alias in aliases(for: action) {
            if let value = defaults.object(forKey: key(alias)) { return Stored(value: value, isAlias: true) }
        }
        return nil
    }

    private static func legacyObject(for action: Action, in defaults: UserDefaults) -> Any? {
        if let value = defaults.object(forKey: legacyKey(action)) {
            return value
        }
        return unprefixedObject(for: action, in: defaults)?.value
    }

    private static func hasNamespacedAliasKeys(_ defaults: UserDefaults) -> Bool {
        legacyActionAliases.keys.contains { defaults.object(forKey: namespacedKey(suffix: $0)) != nil }
    }

    private static func hasLegacyUnprefixedKeys(_ defaults: UserDefaults) -> Bool {
        if defaults.object(forKey: legacyLayoutVersionKey) != nil { return true }
        for suffix in retiredAndAliasSuffixes where defaults.object(forKey: "shortcut.action.\(suffix)") != nil {
            return true
        }
        return Action.allCases.contains { defaults.object(forKey: unprefixedKey($0)) != nil }
    }

    private static func removeLegacyKeys(_ defaults: UserDefaults) {
        remove([legacyLayoutVersionKey] + retiredAndAliasSuffixes.map { "shortcut.action.\($0)" }
            + Action.allCases.map(unprefixedKey), from: defaults)
    }

    private static func remove(_ keys: [String], from defaults: UserDefaults) {
        for key in keys where defaults.object(forKey: key) != nil {
            defaults.removeObject(forKey: key)
        }
    }

    private static func unprefixedKey(_ action: Action) -> String {
        "shortcut.action.\(action.rawValue)"
    }

    private static func legacyKey(_ action: Action) -> String {
        action == .invincibility ? "shortcut.action.godMode" : unprefixedKey(action)
    }
}
