import Foundation
import TrainerCore

/// Hades II-specific shortcut defaults and historical schema migrations over Core `TrainerShortcutStore`.
struct Hades2ShortcutStore {
    private static let retiredAcquisitionIDs = ["acquireChaosPair", "acquireExactBoon"]
    static let currentLayoutVersion = 9
    private static let moduleNamespace = "hades2"
    static var layoutVersionKey: String { "\(moduleNamespace).shortcut.layoutVersion" }
    private static let legacyLayoutVersionKey = "shortcut.layoutVersion"
    private static let lastLegacyLayoutVersion = 6

    static let legacyActionAliases: [String: ShortcutAction] = {
        var result: [String: ShortcutAction] = [:]
        for (legacyKey, canonicalKey) in Hades2CheatCatalog.legacyAliases {
            if let action = ShortcutAction(rawValue: canonicalKey) {
                result[legacyKey] = action
            }
        }
        return result
    }()

    private static let retiredAndAliasSuffixes: [String] = Array(
        Hades2CheatCatalog.catalog.retiredIDs
            .union(Hades2CheatCatalog.legacyAliases.keys)
            .union(["forceLegendary", "forceDuo"])
            .union(retiredAcquisitionIDs)
    ).sorted()

    private var core: TrainerShortcutStore<ShortcutAction>

    var canEdit: Bool { core.canEdit }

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
    static func controlOptionDefault(index: Int) -> HotkeyChord? {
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

    init(defaults: UserDefaults = .standard) {
        let canAccessLayout = { Self.compatibleVersions(in: defaults) != nil }
        self.core = TrainerShortcutStore(
            orderedActions: Hades2WorkbenchCatalog.orderedShortcutActions,
            defaultLayout: Self.defaultLayout(),
            lockedActions: [.disableAll: TrainerHotkeyLayout.disableAllChord],
            storage: TrainerShortcutStorage(
                moduleID: "hades2",
                defaults: defaults,
                actionPrefix: "shortcut.action.",
                canRead: canAccessLayout,
                canWrite: canAccessLayout,
                finalizePersistence: {
                    Self.finalizePersistence(defaults)
                }
            ),
            cleanupLegacy: {
                Self.finalizePersistence(defaults)
            },
            migrateOverrides: { Self.migrateHistoricalOverrides(defaults) }
        )
    }

    static func defaultLayout() -> [ShortcutAction: HotkeyChord] {
        let modifiers = HotkeyChord.controlModifier | HotkeyChord.optionModifier
        let actions = Hades2WorkbenchCatalog.orderedShortcutActions
        // Keep the retired acquisition slots empty by default, not registered.
        let slotOrder = actions.flatMap { action in
            action == .openSellTraits ? [action.rawValue] + retiredAcquisitionIDs : [action.rawValue]
        }
        let layout = TrainerHotkeyLayout.defaultLayout(
            orderedActions: slotOrder,
            dedicated: [
                ShortcutAction.decreaseGameSpeed.rawValue: HotkeyChord(keyCode: 27, modifiers: modifiers, keyLabel: "−"),
                ShortcutAction.increaseGameSpeed.rawValue: HotkeyChord(keyCode: 24, modifiers: modifiers, keyLabel: "+"),
                ShortcutAction.disableAll.rawValue: TrainerHotkeyLayout.disableAllChord,
            ]
        )
        return Dictionary(uniqueKeysWithValues: actions.compactMap { action in
            layout[action.rawValue].map { (action, $0) }
        })
    }

    func chord(_ action: ShortcutAction) -> HotkeyChord {
        core.chord(action)
    }

    /// Reset explicit user overrides, then derive the current visible action
    /// order again. Keep the fixed Disable All chord and schema migrations.
    @discardableResult
    mutating func resetToDefaults() -> Bool {
        core.reset()
    }

    /// Profile payloads persist user overrides, not derived defaults.
    func payload() -> [String: Any] {
        core.payload()
    }

    mutating func set(_ action: ShortcutAction, chord newChord: HotkeyChord) -> TrainerShortcutSetResult<ShortcutAction> {
        core.set(action, chord: newChord, conflictCandidates: ShortcutAction.allCases)
    }

    @discardableResult
    mutating func applyProfile(_ values: [String: Any]) -> TrainerShortcutProfileApplyResult {
        core.applyProfile(
            values,
            legacyDefaultTables: [
                Self.canonicalizeLegacyTable(Self.legacyV4DefaultLayout()),
                Self.canonicalizeLegacyTable(Self.legacyV3DefaultChords()),
            ],
            completeLegacyLayouts: [
                Self.legacyV4ActionOrder.compactMap { (ShortcutAction(rawValue: $0) ?? Self.legacyActionAliases[$0])?.rawValue },
                Self.legacyV4ActionOrder.filter { ShortcutAction(rawValue: $0) != nil || Self.legacyActionAliases[$0] != nil },
                Self.legacyV3DefaultDigits.keys.compactMap { (ShortcutAction(rawValue: $0) ?? Self.legacyActionAliases[$0])?.rawValue },
                Self.legacyV3DefaultDigits.keys.filter { ShortcutAction(rawValue: $0) != nil || Self.legacyActionAliases[$0] != nil },
            ],
            legacyActionAliases: Self.legacyActionAliases
        )
    }

    private static func canonicalizeLegacyTable(_ table: [String: HotkeyChord]) -> [String: HotkeyChord] {
        var result = table
        for (legacyKey, action) in legacyActionAliases {
            if let chord = table[legacyKey], result[action.rawValue] == nil {
                result[action.rawValue] = chord
            }
        }
        return result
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
        for id in retiredAcquisitionIDs { defaults.removeObject(forKey: namespacedKey(suffix: id)) }
        if versions.legacy != nil { removeLegacyAndRetiredKeys(defaults) }
    }

    private static func migrateHistoricalOverrides(_ defaults: UserDefaults) -> [ShortcutAction: HotkeyChord]? {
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

    private static func migrateV7Namespaced(_ defaults: UserDefaults) -> [ShortcutAction: HotkeyChord] {
        var result: [ShortcutAction: HotkeyChord] = [:]
        var used = Set<String>()
        for action in Hades2WorkbenchCatalog.orderedShortcutActions where action != .disableAll {
            let value = namespacedObject(for: action, in: defaults)
            guard let value,
                  let parsed = HotkeyChord(payload: value),
                  !TrainerHotkeyLayout.sameKeys(parsed, TrainerHotkeyLayout.disableAllChord) else { continue }
            guard used.insert(TrainerHotkeyLayout.identity(parsed)).inserted else { continue }
            result[action] = parsed
        }
        return result
    }

    private static func migrateV6Unprefixed(
        _ defaults: UserDefaults, preserveNamespaced: Bool
    ) -> [ShortcutAction: HotkeyChord] {
        var result: [ShortcutAction: HotkeyChord] = [:]
        var used = Set<String>()
        for action in Hades2WorkbenchCatalog.orderedShortcutActions {
            let value = (preserveNamespaced ? namespacedObject(for: action, in: defaults) : nil)
                ?? unprefixedObject(for: action, in: defaults)
            guard let value,
                  let parsed = HotkeyChord(payload: value) else { continue }
            guard used.insert(TrainerHotkeyLayout.identity(parsed)).inserted else { continue }
            result[action] = parsed
        }
        return result
    }

    private static func migrateV5Identity(_ defaults: UserDefaults) -> [ShortcutAction: HotkeyChord] {
        var result: [ShortcutAction: HotkeyChord] = [:]
        var used = Set<String>()
        for action in Hades2WorkbenchCatalog.orderedShortcutActions {
            let value = legacyObject(for: action, in: defaults) ?? unprefixedObject(for: action, in: defaults)
            guard let value,
                  let parsed = HotkeyChord(payload: value) else { continue }
            guard used.insert(TrainerHotkeyLayout.identity(parsed)).inserted else { continue }
            result[action] = parsed
        }
        return result
    }

    private static func migrateV3Digits(_ defaults: UserDefaults) -> [ShortcutAction: HotkeyChord] {
        var result: [ShortcutAction: HotkeyChord] = [:]
        var used = Set<String>()
        for action in ShortcutAction.legacyDigitActions {
            guard let digit = legacyObject(for: action, in: defaults) as? Int,
                  digit != legacyV3DefaultDigits[action.rawValue],
                  let chord = HotkeyChord.controlOptionDigit(digit) else { continue }
            guard used.insert(TrainerHotkeyLayout.identity(chord)).inserted else { continue }
            result[action] = chord
        }
        return result
    }

    private static func migrateV4Layout(_ defaults: UserDefaults) -> [ShortcutAction: HotkeyChord] {
        var result: [ShortcutAction: HotkeyChord] = [:]
        let currentDefaults = legacyV4DefaultLayout()
        let brokenDefaults = knownBrokenV4MigratedLayout()
        var used = Set<String>()

        for identity in legacyV4ActionOrder {
            guard let action = ShortcutAction(rawValue: identity) ?? legacyActionAliases[identity],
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

    private static func legacyV3DefaultChords() -> [String: HotkeyChord] {
        Dictionary(uniqueKeysWithValues: legacyV3DefaultDigits.compactMap { identity, digit in
            HotkeyChord.controlOptionDigit(digit).map { (identity, $0) }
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

    private static func aliases(for action: ShortcutAction) -> [String] {
        legacyActionAliases.compactMap { alias, target in
            target == action ? alias : nil
        }.sorted()
    }

    private static func namespacedKey(suffix: String) -> String {
        "\(moduleNamespace).shortcut.action.\(suffix)"
    }

    private static func namespacedObject(for action: ShortcutAction, in defaults: UserDefaults) -> Any? {
        if let value = defaults.object(forKey: namespacedKey(suffix: action.rawValue)) {
            return value
        }
        for alias in aliases(for: action) {
            if let value = defaults.object(forKey: namespacedKey(suffix: alias)) {
                return value
            }
        }
        return nil
    }

    private static func unprefixedObject(for action: ShortcutAction, in defaults: UserDefaults) -> Any? {
        if let value = defaults.object(forKey: unprefixedKey(action)) {
            return value
        }
        for alias in aliases(for: action) {
            if let value = defaults.object(forKey: "shortcut.action.\(alias)") {
                return value
            }
        }
        return nil
    }

    private static func legacyObject(for action: ShortcutAction, in defaults: UserDefaults) -> Any? {
        if let value = defaults.object(forKey: legacyKey(action)) {
            return value
        }
        return unprefixedObject(for: action, in: defaults)
    }

    private static func hasNamespacedAliasKeys(_ defaults: UserDefaults) -> Bool {
        legacyActionAliases.keys.contains { defaults.object(forKey: namespacedKey(suffix: $0)) != nil }
    }

    private static func hasLegacyUnprefixedKeys(_ defaults: UserDefaults) -> Bool {
        if defaults.object(forKey: legacyLayoutVersionKey) != nil { return true }
        for suffix in retiredAndAliasSuffixes where defaults.object(forKey: "shortcut.action.\(suffix)") != nil {
            return true
        }
        return ShortcutAction.allCases.contains { defaults.object(forKey: unprefixedKey($0)) != nil }
    }

    private static func removeLegacyAndRetiredKeys(_ defaults: UserDefaults) {
        defaults.removeObject(forKey: legacyLayoutVersionKey)
        for suffix in retiredAndAliasSuffixes {
            defaults.removeObject(forKey: "shortcut.action.\(suffix)")
            defaults.removeObject(forKey: namespacedKey(suffix: suffix))
        }
        for action in ShortcutAction.allCases {
            defaults.removeObject(forKey: unprefixedKey(action))
        }
    }

    private static func unprefixedKey(_ action: ShortcutAction) -> String {
        "shortcut.action.\(action.rawValue)"
    }

    private static func legacyKey(_ action: ShortcutAction) -> String {
        action == .invincibility ? "shortcut.action.godMode" : unprefixedKey(action)
    }
}
