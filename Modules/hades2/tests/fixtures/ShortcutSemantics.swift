import Foundation
import XCTest
@testable import TrainerCore

func shortcutSemantics() {
    XCTAssertTrue(Set(ShortcutAction.allCases.map(\.rawValue)).count == ShortcutAction.allCases.count)
    XCTAssertTrue(ShortcutAction.allCases.count <= HotkeyChord.defaultShortcutCapacity)
    XCTAssertTrue(DeclaredHades2Shortcuts.defaultLayout().count == ShortcutAction.allCases.count)
    XCTAssertTrue(ShortcutAction.allCases.last == .disableAll)
    XCTAssertTrue(HotkeyChord.defaultShortcut(index: 9)?.displayText == "⌃⌥0")
    XCTAssertTrue(HotkeyChord.defaultShortcut(index: 10)?.displayText == "⌃⌥Q")
    XCTAssertTrue(HotkeyChord.defaultShortcut(index: 35)?.displayText == "⌃⌥M")
    XCTAssertTrue(HotkeyChord.defaultShortcut(index: 36)?.displayText == "⌃⌥⇧1")
    XCTAssertTrue(HotkeyChord.defaultShortcut(index: 72)?.displayText == "⌃⌥⌘1")
    XCTAssertTrue(HotkeyChord.defaultShortcut(index: 108)?.displayText == "⌃⌥⇧⌘1")
    XCTAssertTrue(HotkeyChord.defaultShortcut(index: HotkeyChord.defaultShortcutCapacity - 1)?.displayText == "⌃⌥⇧⌘M")
    XCTAssertTrue(DeclaredHades2Shortcuts.defaultLayout()[.disableAll]?.displayText == "⌃⌥⌫", "disable all keeps one fixed panic chord")
    XCTAssertTrue(DeclaredHades2Shortcuts.controlOptionDefault(index: 9)?.displayText == "⌃⌥A", "legacy v4 defaults must remain frozen")
    XCTAssertTrue(HotkeyChord.defaultShortcut(index: HotkeyChord.defaultShortcutCapacity) == nil)
    let generatedDefaults = (0..<HotkeyChord.defaultShortcutCapacity).compactMap(HotkeyChord.defaultShortcut(index:))
    XCTAssertTrue(Set(generatedDefaults.map { "\($0.keyCode):\($0.modifiers)" }).count == HotkeyChord.defaultShortcutCapacity)

    // InMemoryDefaults (tests/fixtures/swift) keeps this harness off the real
    // preferences directory; a real suite there cannot be cleaned up afterwards.
    func makeDefaults() -> UserDefaults { InMemoryDefaults() }

    final class RecordingDefaults: UserDefaults {
        private let inner = InMemoryDefaults()
        var events: [String] = []

        override func object(forKey defaultName: String) -> Any? { inner.object(forKey: defaultName) }
        override func string(forKey defaultName: String) -> String? { inner.string(forKey: defaultName) }
        override func integer(forKey defaultName: String) -> Int { inner.integer(forKey: defaultName) }
        override func set(_ value: Any?, forKey defaultName: String) {
            events.append("set:\(defaultName)")
            inner.set(value, forKey: defaultName)
        }
        override func removeObject(forKey defaultName: String) {
            events.append("remove:\(defaultName)")
            inner.removeObject(forKey: defaultName)
        }
    }

    func unique(_ store: DeclaredHades2Shortcuts) -> Bool {
        let values = ShortcutAction.allCases.map { "\(store.chord($0).keyCode):\(store.chord($0).modifiers)" }
        return Set(values).count == values.count
    }



    func shortcutKey(_ action: ShortcutAction) -> String {
        "hades2.shortcut.action.\(action.rawValue)"
    }

    func unprefixedShortcutKey(_ action: ShortcutAction) -> String {
        "shortcut.action.\(action.rawValue)"
    }

    func legacyShortcutKey(_ identity: String) -> String {
        "shortcut.action.\(identity == "invincibility" ? "godMode" : identity)"
    }

    func legacyShortcutKey(_ action: ShortcutAction) -> String {
        action == .invincibility ? "shortcut.action.godMode" : unprefixedShortcutKey(action)
    }

    func seedV3Defaults(_ defaults: UserDefaults, invincibilityOverride: Int? = nil) {
        defaults.set(3, forKey: "shortcut.layoutVersion")
        let legacy: [String: Int] = [
            "invincibility": 1, "infiniteHealth": 2, "infiniteMana": 3, "instantCastCooldown": 4,
            "hexAlwaysReady": 5, "infiniteAmmo": 6, "damageEnabled": 7, "autoMiniGames": 8,
            "moneyMultiplierEnabled": 9, "disableAll": 0,
        ]
        for (identity, digit) in legacy {
            defaults.set(identity == "invincibility" ? (invincibilityOverride ?? digit) : digit, forKey: legacyShortcutKey(identity))
        }
    }

    let legacyV4Order: [String] = [
        "invincibility", "infiniteHealth", "infiniteMana", "instantCastCooldown", "hexAlwaysReady",
        "infiniteAmmo", "damageEnabled", "autoMiniGames", "gardenQoL", "boonRarityEnabled",
        "forceEnableRerolls", "forceLegendary", "forceDuo", "moneyMultiplierEnabled",
        "resourceMultiplierEnabled", "spawnOlympian", "spawnPickup", "spawnSpecial",
        "applyNextRoomReward", "disableAll",
    ]

    func legacyV4DefaultLayout() -> [String: HotkeyChord] {
        Dictionary(uniqueKeysWithValues: legacyV4Order.enumerated().compactMap { index, action in
            DeclaredHades2Shortcuts.controlOptionDefault(index: index).map { (action, $0) }
        })
    }

    func seedKnownBrokenV4Defaults(_ defaults: UserDefaults) {
        defaults.set(4, forKey: "shortcut.layoutVersion")
        let clean = legacyV4DefaultLayout()
        for action in legacyV4Order {
            defaults.set(clean[action]!.payload, forKey: legacyShortcutKey(action))
        }
        defaults.set(clean["moneyMultiplierEnabled"]!.payload, forKey: legacyShortcutKey("gardenQoL"))
        defaults.set(HotkeyChord.controlOptionDigit(9)!.payload, forKey: legacyShortcutKey(.moneyMultiplierEnabled))
        defaults.set(HotkeyChord.controlOptionDigit(0)!.payload, forKey: legacyShortcutKey(.disableAll))
    }

    let migratedV3DefaultsStore = makeDefaults()
    seedV3Defaults(migratedV3DefaultsStore)
    let migratedV3Defaults = DeclaredHades2Shortcuts(defaults: migratedV3DefaultsStore)
    func matchesDerivedDefaults(_ store: DeclaredHades2Shortcuts) -> Bool {
        DeclaredHades2Shortcuts.defaultLayout().allSatisfy { action, expected in store.chord(action) == expected }
    }

    XCTAssertTrue(matchesDerivedDefaults(migratedV3Defaults))

    let migratedV3CustomStore = makeDefaults()
    seedV3Defaults(migratedV3CustomStore, invincibilityOverride: 0)
    let migratedV3Custom = DeclaredHades2Shortcuts(defaults: migratedV3CustomStore)
    XCTAssertTrue(migratedV3Custom.chord(.invincibility).keyLabel == "0")
    XCTAssertTrue(migratedV3Custom.chord(.infiniteHealth).keyLabel == "2")
    XCTAssertTrue(migratedV3Custom.chord(.infiniteAmmo).keyLabel == "9")
    XCTAssertTrue(migratedV3Custom.chord(.moneyMultiplierEnabled) == DeclaredHades2Shortcuts.defaultLayout()[.moneyMultiplierEnabled])
    let disableAllDefault = DeclaredHades2Shortcuts.defaultLayout()[.disableAll]!
    XCTAssertTrue(migratedV3Custom.chord(.disableAll) == disableAllDefault)
    XCTAssertTrue(unique(migratedV3Custom))

    let brokenV4Store = makeDefaults()
    seedKnownBrokenV4Defaults(brokenV4Store)
    let repairedV4 = DeclaredHades2Shortcuts(defaults: brokenV4Store)
    XCTAssertTrue(matchesDerivedDefaults(repairedV4))

    let retiredAcquisitionIDs = ["acquireChaosPair", "acquireExactBoon"]
    let seededAcquisition = makeDefaults()
    seededAcquisition.set(DeclaredHades2Shortcuts.currentLayoutVersion, forKey: DeclaredHades2Shortcuts.layoutVersionKey)
    let retainedPoolChord = HotkeyChord(keyCode: 7, modifiers: HotkeyChord.commandModifier, keyLabel: "X")
    seededAcquisition.set(retainedPoolChord.payload, forKey: shortcutKey(.openSellTraits))
    for id in retiredAcquisitionIDs {
        seededAcquisition.set(retainedPoolChord.payload, forKey: "hades2.shortcut.action." + id)
    }
    var retiredAcquisitionStore = DeclaredHades2Shortcuts(defaults: seededAcquisition)
    XCTAssertTrue(retiredAcquisitionStore.chord(.openSellTraits) == retainedPoolChord)
    var oldAcquisitionProfile: [String: Any] = ["_layoutVersion": 1, "openSellTraits": retainedPoolChord.payload]
    for id in retiredAcquisitionIDs {
        XCTAssertTrue(ShortcutAction(rawValue: id) == nil)
        XCTAssertTrue(seededAcquisition.object(forKey: "hades2.shortcut.action." + id) == nil)
        oldAcquisitionProfile[id] = retainedPoolChord.payload
    }
    XCTAssertTrue(retiredAcquisitionStore.applyProfile(oldAcquisitionProfile) == .applied)
    XCTAssertTrue(retiredAcquisitionStore.chord(.openSellTraits) == retainedPoolChord)
    XCTAssertTrue(retiredAcquisitionIDs.allSatisfy { retiredAcquisitionStore.payload()[$0] == nil })
    let defaults = DeclaredHades2Shortcuts(defaults: makeDefaults())
    XCTAssertTrue(defaults.chord(.openSellTraits).displayText == "⌃⌥W")
    XCTAssertTrue(defaults.chord(.moneyMultiplierEnabled).displayText == "⌃⌥T")
    XCTAssertTrue(!DeclaredHades2Shortcuts.defaultLayout().values.contains { ["⌃⌥E", "⌃⌥R"].contains($0.displayText) })
    XCTAssertTrue(matchesDerivedDefaults(defaults))
    XCTAssertTrue(unique(defaults))
    XCTAssertTrue(defaults.chord(.disableAll) == disableAllDefault)
    // The panic chord is reserved: another action cannot claim it and push the
    // panic key onto some arbitrary free slot.
    var reservedStore = DeclaredHades2Shortcuts(defaults: makeDefaults())
    XCTAssertTrue(reservedStore.set(.spawnPickup, chord: disableAllDefault) == .conflict(.disableAll),
                 "the disable-all chord must be reserved")
    XCTAssertTrue(reservedStore.chord(.disableAll) == disableAllDefault)
    XCTAssertTrue(TrainerHotkeyLayout.disableAllChord == disableAllDefault)
    let samePhysical = HotkeyChord(keyCode: 51, modifiers: disableAllDefault.modifiers, keyLabel: "Backspace")
    XCTAssertTrue(TrainerHotkeyLayout.isDisableAllChord(samePhysical))
    XCTAssertTrue(reservedStore.set(.spawnPickup, chord: samePhysical) == .conflict(.disableAll),
                 "physical identity must win over display label")
    let unrelatedChord = HotkeyChord(keyCode: 98, modifiers: HotkeyChord.commandModifier, keyLabel: "F4")
    XCTAssertTrue(reservedStore.set(.disableAll, chord: unrelatedChord) == .conflict(.disableAll),
                 "Disable All cannot be rebound even to an unused key")
    XCTAssertTrue(reservedStore.set(.disableAll, chord: samePhysical) == .applied)
    XCTAssertTrue(reservedStore.chord(.disableAll) == disableAllDefault)
    XCTAssertTrue(reservedStore.payload()["disableAll"] == nil)
    let coreOrder: [ShortcutAction] = [.invincibility, .disableAll, .infiniteHealth]
    let coreDefaults = TrainerHotkeyLayout.defaultLayout(
        orderedActions: coreOrder, dedicated: [.disableAll: disableAllDefault]
    )
    XCTAssertTrue(coreDefaults[.invincibility] == HotkeyChord.defaultShortcut(index: 0))
    XCTAssertTrue(coreDefaults[.infiniteHealth] == HotkeyChord.defaultShortcut(index: 1))
    let coreResolved = TrainerHotkeyLayout.resolvedLayout(
        orderedActions: coreOrder, defaults: coreDefaults,
        overrides: [.infiniteHealth: coreDefaults[.invincibility]!],
        locked: [.disableAll: disableAllDefault]
    )
    XCTAssertTrue(coreResolved[.infiniteHealth] == coreDefaults[.invincibility])
    XCTAssertTrue(coreResolved[.invincibility] == coreDefaults[.infiniteHealth])
    XCTAssertTrue(coreResolved[.disableAll] == disableAllDefault)
    XCTAssertTrue(defaults.payload()["_layoutVersion"] as? Int == 1)
    XCTAssertTrue(defaults.payload()["invincibility"] == nil)
    let common: [ShortcutAction] = [.invincibility, .infiniteHealth, .infiniteMana, .infiniteMoney,
        .infiniteRerolls, .forceEnableRerolls, .instantCastCooldown, .hexAlwaysReady, .infiniteAmmo, .autoMiniGames]
    XCTAssertTrue(Array(DeclaredHades2Shortcuts.ordered.prefix(10)) == common)
    let commonRows = DeclaredHades2Shortcuts.workbench.sections.first { $0.id == "common" }!.groups.flatMap { group -> [GamePackWorkbench.Row] in
        if case .rows(let rows) = group { return rows }; return []
    }
    XCTAssertEqual(commonRows.filter(\.shortcut).map(\.id), common.map(\.rawValue))
    XCTAssertTrue(common.map { defaults.chord($0).displayText } == ["⌃⌥1", "⌃⌥2", "⌃⌥3", "⌃⌥4", "⌃⌥5", "⌃⌥6", "⌃⌥7", "⌃⌥8", "⌃⌥9", "⌃⌥0"])
    XCTAssertTrue(!ShortcutAction.allCases.contains { $0.rawValue == "damageEnabled" })
    XCTAssertTrue(defaults.payload()["damageEnabled"] == nil)
    XCTAssertTrue(defaults.chord(.decreaseGameSpeed).displayText == "⌃⌥−")
    XCTAssertTrue(defaults.chord(.increaseGameSpeed).displayText == "⌃⌥+")
    let retiredStore = makeDefaults()
    retiredStore.set(6, forKey: "shortcut.layoutVersion")
    retiredStore.set(HotkeyChord(keyCode: 7, modifiers: HotkeyChord.commandModifier, keyLabel: "X").payload, forKey: "shortcut.action.gardenQoL")
    retiredStore.set(HotkeyChord(keyCode: 7, modifiers: HotkeyChord.commandModifier, keyLabel: "X").payload, forKey: "shortcut.action.damageEnabled")
    let retired = DeclaredHades2Shortcuts(defaults: retiredStore)
    XCTAssertTrue(retiredStore.object(forKey: "shortcut.action.gardenQoL") == nil)
    XCTAssertTrue(retiredStore.object(forKey: "shortcut.action.damageEnabled") == nil)
    XCTAssertTrue(ShortcutAction(rawValue: "gardenQoL") == nil)
    XCTAssertTrue(ShortcutAction(rawValue: "damageEnabled") == nil)
    XCTAssertTrue(retired.payload()["gardenQoL"] == nil)
    XCTAssertTrue(retired.payload()["damageEnabled"] == nil)

    // Legacy Profiles serialized every derived chord. Loading their untouched
    // layout should reflow to current visible order, while a real custom chord survives.
    let legacyDefaults = legacyV4DefaultLayout()
    var legacyDefaultProfile: [String: Any] = [:]
    for action in legacyV4Order {
        legacyDefaultProfile[action] = legacyDefaults[action]!.payload
    }
    var migratedLegacyProfile = DeclaredHades2Shortcuts(defaults: makeDefaults())
    let seedCustom = HotkeyChord(keyCode: 7, modifiers: HotkeyChord.commandModifier, keyLabel: "X")
    var futureVersionStore = DeclaredHades2Shortcuts(defaults: makeDefaults())
    let futureVersionOriginal = futureVersionStore.chord(.invincibility)
    let futureVersionResult = futureVersionStore.applyProfile([
        "_layoutVersion": 2,
        ShortcutAction.invincibility.rawValue: seedCustom.payload,
    ])
    XCTAssertTrue(futureVersionResult == .unsupportedLayoutVersion(2))
    XCTAssertTrue(futureVersionStore.chord(.invincibility) == futureVersionOriginal)
    XCTAssertTrue(futureVersionStore.payload()["invincibility"] == nil)
    XCTAssertTrue(migratedLegacyProfile.set(.invincibility, chord: seedCustom) == .applied)
    migratedLegacyProfile.applyProfile(legacyDefaultProfile)
    XCTAssertTrue(matchesDerivedDefaults(migratedLegacyProfile))

    var legacyCustomProfile = legacyDefaultProfile
    legacyCustomProfile[ShortcutAction.invincibility.rawValue] = seedCustom.payload
    var migratedCustomProfile = DeclaredHades2Shortcuts(defaults: makeDefaults())
    migratedCustomProfile.applyProfile(legacyCustomProfile)
    XCTAssertTrue(migratedCustomProfile.chord(.invincibility) == seedCustom)
    XCTAssertTrue(unique(migratedCustomProfile))

    // Python's Hades2ProfileService strips retired v4 keys and rewrites "applyNextRoomReward"
    // to "applyWorldExit". That canonicalized v4 payload must still count as a complete legacy
    // layout so computed v4 defaults re-derive rather than pinning applyWorldExit's v4 chord.
    var pythonMigratedV4Profile: [String: Any] = [:]
    for (index, rawAction) in legacyV4Order.enumerated() {
        let key = rawAction == "applyNextRoomReward" ? "applyWorldExit" : rawAction
        guard ShortcutAction(rawValue: key) != nil else { continue }
        pythonMigratedV4Profile[key] = DeclaredHades2Shortcuts.controlOptionDefault(index: index)!.payload
    }
    pythonMigratedV4Profile[ShortcutAction.invincibility.rawValue] = seedCustom.payload
    var migratedFromPythonV4 = DeclaredHades2Shortcuts(defaults: makeDefaults())
    let priorCustomWorldExit = HotkeyChord(keyCode: 8, modifiers: HotkeyChord.commandModifier, keyLabel: "C")
    XCTAssertTrue(migratedFromPythonV4.set(.applyWorldExit, chord: priorCustomWorldExit) == .applied)
    migratedFromPythonV4.applyProfile(pythonMigratedV4Profile)
    XCTAssertTrue(migratedFromPythonV4.chord(.applyWorldExit) == DeclaredHades2Shortcuts.defaultLayout()[.applyWorldExit])
    XCTAssertTrue(migratedFromPythonV4.chord(.invincibility) == seedCustom)
    XCTAssertTrue(unique(migratedFromPythonV4))

    // Historical v3 Profiles stripped by Python (`_RETIRED_SHORTCUT_ACTIONS` removes
    // `"damageEnabled"`) must still match as a complete legacy layout so existing
    // overrides are replaced cleanly by the v3 Profile.
    let legacyV3Digits: [String: Int] = [
        "invincibility": 1, "infiniteHealth": 2, "infiniteMana": 3, "instantCastCooldown": 4,
        "hexAlwaysReady": 5, "infiniteAmmo": 6, "autoMiniGames": 8,
        "moneyMultiplierEnabled": 9, "disableAll": 0,
    ]
    let legacyV3StrippedProfile: [String: Any] = Dictionary(uniqueKeysWithValues: legacyV3Digits.map { action, digit in
        (action, HotkeyChord.controlOptionDigit(digit)!.payload as Any)
    })
    var migratedV3Profile = DeclaredHades2Shortcuts(defaults: makeDefaults())
    XCTAssertTrue(migratedV3Profile.set(.infiniteHealth, chord: seedCustom) == .applied)
    migratedV3Profile.applyProfile(legacyV3StrippedProfile)
    XCTAssertTrue(matchesDerivedDefaults(migratedV3Profile))

    let currentDefaultProfile = DeclaredHades2Shortcuts(defaults: makeDefaults()).payload()
    var resetByCurrentProfile = DeclaredHades2Shortcuts(defaults: makeDefaults())
    XCTAssertTrue(resetByCurrentProfile.set(.invincibility, chord: seedCustom) == .applied)
    resetByCurrentProfile.applyProfile(currentDefaultProfile)
    XCTAssertTrue(matchesDerivedDefaults(resetByCurrentProfile))

    var full = DeclaredHades2Shortcuts(defaults: makeDefaults())
    var profile = full.payload()
    profile[ShortcutAction.invincibility.rawValue] = full.chord(.infiniteHealth).payload
    profile[ShortcutAction.infiniteHealth.rawValue] = full.chord(.invincibility).payload
    full.applyProfile(profile)
    XCTAssertTrue(full.chord(.invincibility).keyLabel == "2" && full.chord(.infiniteHealth).keyLabel == "1")
    XCTAssertTrue(unique(full))

    var partial = DeclaredHades2Shortcuts(defaults: makeDefaults())
    let wanted = partial.chord(.infiniteHealth)
    partial.applyProfile([ShortcutAction.invincibility.rawValue: wanted.payload])
    XCTAssertTrue(partial.chord(.invincibility) == wanted && partial.chord(.infiniteHealth) != wanted)
    XCTAssertTrue(unique(partial))

    var partialWithExistingOverride = DeclaredHades2Shortcuts(defaults: makeDefaults())
    let custom = HotkeyChord(keyCode: 18, modifiers: HotkeyChord.commandModifier, keyLabel: "1")
    XCTAssertTrue(partialWithExistingOverride.set(.infiniteHealth, chord: custom) == .applied)
    partialWithExistingOverride.applyProfile([ShortcutAction.invincibility.rawValue: custom.payload])
    XCTAssertTrue(partialWithExistingOverride.chord(.invincibility) == custom)
    XCTAssertTrue(partialWithExistingOverride.chord(.infiniteHealth) != custom)
    XCTAssertTrue(unique(partialWithExistingOverride))

    // Versioned preferences and Profile imports must never restore a stale panic
    // reassignment. Valid non-reserved explicit overrides remain in place across v6 -> v7 migration
    // and v7 reload.
    let migratedV6Preferences = makeDefaults()
    migratedV6Preferences.set(6, forKey: "shortcut.layoutVersion")
    migratedV6Preferences.set(unrelatedChord.payload, forKey: unprefixedShortcutKey(.disableAll))
    migratedV6Preferences.set(samePhysical.payload, forKey: unprefixedShortcutKey(.spawnPickup))
    migratedV6Preferences.set(custom.payload, forKey: unprefixedShortcutKey(.invincibility))
    let migratedFromV6 = DeclaredHades2Shortcuts(defaults: migratedV6Preferences)
    XCTAssertTrue(migratedFromV6.chord(.disableAll) == disableAllDefault)
    XCTAssertTrue(migratedFromV6.chord(.invincibility) == custom)
    XCTAssertTrue(migratedFromV6.chord(.spawnPickup) == DeclaredHades2Shortcuts.defaultLayout()[.spawnPickup])
    XCTAssertTrue(migratedV6Preferences.integer(forKey: "hades2.shortcut.layoutVersion") == DeclaredHades2Shortcuts.currentLayoutVersion)
    XCTAssertTrue(migratedV6Preferences.object(forKey: "shortcut.layoutVersion") == nil)
    XCTAssertTrue(migratedV6Preferences.object(forKey: unprefixedShortcutKey(.invincibility)) == nil)
    XCTAssertTrue(migratedV6Preferences.object(forKey: shortcutKey(.invincibility)) != nil)
    XCTAssertTrue(migratedV6Preferences.object(forKey: shortcutKey(.disableAll)) == nil)
    XCTAssertTrue(migratedV6Preferences.object(forKey: shortcutKey(.spawnPickup)) == nil)
    XCTAssertTrue(unique(migratedFromV6))

    let savedPreferences = makeDefaults()
    savedPreferences.set(8, forKey: "hades2.shortcut.layoutVersion")
    savedPreferences.set(unrelatedChord.payload, forKey: shortcutKey(.disableAll))
    savedPreferences.set(samePhysical.payload, forKey: shortcutKey(.spawnPickup))
    savedPreferences.set(custom.payload, forKey: shortcutKey(.invincibility))
    let reloaded = DeclaredHades2Shortcuts(defaults: savedPreferences)
    XCTAssertTrue(reloaded.chord(.disableAll) == disableAllDefault)
    XCTAssertTrue(reloaded.chord(.invincibility) == custom)
    XCTAssertTrue(reloaded.chord(.spawnPickup) == DeclaredHades2Shortcuts.defaultLayout()[.spawnPickup])
    XCTAssertTrue(savedPreferences.object(forKey: shortcutKey(.disableAll)) == nil)
    XCTAssertTrue(savedPreferences.object(forKey: shortcutKey(.spawnPickup)) == nil)
    XCTAssertTrue(unique(reloaded))

    // #821 / #828: v6 -> v8 and v7 -> v8 migrations must write new version & canonical keys before deleting legacy keys,
    // and an interrupted migration with both v8 and leftover v6 keys must keep custom v8 bindings.
    let orderedDefaults = RecordingDefaults()
    orderedDefaults.set(6, forKey: "shortcut.layoutVersion")
    orderedDefaults.set(custom.payload, forKey: unprefixedShortcutKey(.invincibility))
    orderedDefaults.set(seedCustom.payload, forKey: "shortcut.action.gardenQoL")
    orderedDefaults.events.removeAll()
    let orderedMigrated = DeclaredHades2Shortcuts(defaults: orderedDefaults)
    XCTAssertTrue(orderedMigrated.chord(.invincibility) == custom)
    let v8SetIndex = orderedDefaults.events.firstIndex(of: "set:hades2.shortcut.layoutVersion")!
    let legacyVersionRemoveIndex = orderedDefaults.events.firstIndex(of: "remove:shortcut.layoutVersion")!
    XCTAssertTrue(v8SetIndex < legacyVersionRemoveIndex)
    for (index, event) in orderedDefaults.events.enumerated() where event.hasPrefix("remove:shortcut.action.") {
        XCTAssertTrue(v8SetIndex < index, "v8 marker must be written before removing \(event)")
    }

    let v7OrderedDefaults = RecordingDefaults()
    let legacyWorldExitKey = "hades2.shortcut.action." + "applyNextRoomReward"
    v7OrderedDefaults.set(7, forKey: "hades2.shortcut.layoutVersion")
    v7OrderedDefaults.set(custom.payload, forKey: legacyWorldExitKey)
    v7OrderedDefaults.events.removeAll()
    let v7Migrated = DeclaredHades2Shortcuts(defaults: v7OrderedDefaults)
    XCTAssertTrue(v7Migrated.chord(.applyWorldExit) == custom)
    XCTAssertTrue(v7OrderedDefaults.integer(forKey: "hades2.shortcut.layoutVersion") == DeclaredHades2Shortcuts.currentLayoutVersion)
    XCTAssertTrue(v7OrderedDefaults.object(forKey: legacyWorldExitKey) == nil)
    let v7ToV8MarkerIndex = v7OrderedDefaults.events.firstIndex(of: "set:hades2.shortcut.layoutVersion")!
    let worldExitWriteIndex = v7OrderedDefaults.events.firstIndex(of: "set:hades2.shortcut.action.applyWorldExit")!
    let worldExitRemoveIndex = v7OrderedDefaults.events.firstIndex(of: "remove:" + legacyWorldExitKey)!
    XCTAssertTrue(worldExitWriteIndex < worldExitRemoveIndex)
    XCTAssertTrue(v7ToV8MarkerIndex < worldExitRemoveIndex)

    for (versionKey, value): (String, AnyHashable) in [
        ("hades2.shortcut.layoutVersion", 99),
        ("hades2.shortcut.layoutVersion", "invalid"),
        ("hades2.shortcut.layoutVersion", "9"),
        ("hades2.shortcut.layoutVersion", true),
        ("hades2.shortcut.layoutVersion", false),
        ("hades2.shortcut.layoutVersion", 7.5),
        ("hades2.shortcut.layoutVersion", Double(0.0)),
        ("hades2.shortcut.layoutVersion", Double(-0.0)),
        ("hades2.shortcut.layoutVersion", Double(7.0)),
        ("hades2.shortcut.layoutVersion", Float(6.0)),
        ("hades2.shortcut.layoutVersion", NSDecimalNumber(string: "7")),
        ("hades2.shortcut.layoutVersion", -1),
        ("hades2.shortcut.layoutVersion", UInt64.max),
        ("hades2.shortcut.layoutVersion", [1]),
        ("hades2.shortcut.layoutVersion", ["version": 1]),
        ("shortcut.layoutVersion", 99),
        ("shortcut.layoutVersion", "invalid"),
        ("shortcut.layoutVersion", "6"),
        ("shortcut.layoutVersion", true),
        ("shortcut.layoutVersion", false),
        ("shortcut.layoutVersion", Double(0.0)),
        ("shortcut.layoutVersion", Double(-0.0)),
        ("shortcut.layoutVersion", Float(6.0)),
        ("shortcut.layoutVersion", NSDecimalNumber(string: "6")),
        ("shortcut.layoutVersion", -1),
        ("shortcut.layoutVersion", UInt64.max),
        ("shortcut.layoutVersion", [1]),
        ("shortcut.layoutVersion", ["version": 1]),
    ] {
        let protectedDefaults = RecordingDefaults()
        protectedDefaults.set(value.base, forKey: versionKey)
        protectedDefaults.set(custom.payload, forKey: legacyWorldExitKey)
        protectedDefaults.set(custom.payload, forKey: shortcutKey(.disableAll))
        protectedDefaults.set(custom.payload, forKey: shortcutKey(.invincibility))
        protectedDefaults.events.removeAll()

        var protectedStore = DeclaredHades2Shortcuts(defaults: protectedDefaults)
        XCTAssertTrue(!protectedStore.canEdit && matchesDerivedDefaults(protectedStore))
        XCTAssertTrue(protectedStore.set(.invincibility, chord: seedCustom) == .storageUnavailable)
        XCTAssertTrue(!protectedStore.resetToDefaults())
        XCTAssertTrue(protectedStore.applyProfile([
            "_layoutVersion": 1,
            "invincibility": seedCustom.payload,
        ]) == .storageUnavailable)
        XCTAssertTrue(matchesDerivedDefaults(protectedStore))
        XCTAssertTrue(protectedStore.chord(.disableAll) == disableAllDefault)
        XCTAssertTrue(protectedDefaults.events.isEmpty, "an unreadable or newer version must not write or delete keys")
        XCTAssertTrue(protectedDefaults.object(forKey: versionKey) as? AnyHashable == value)
        XCTAssertTrue(protectedDefaults.object(forKey: legacyWorldExitKey) != nil)
    }

    // The current namespaced store is authoritative; unreadable old data
    // stays in its own namespace and cannot turn off valid current bindings.
    for legacyMarker: Any in ["garbled", 99] {
        let currentDefaults = RecordingDefaults()
        currentDefaults.set(DeclaredHades2Shortcuts.currentLayoutVersion, forKey: DeclaredHades2Shortcuts.layoutVersionKey)
        currentDefaults.set(custom.payload, forKey: shortcutKey(.invincibility))
        currentDefaults.set(legacyMarker, forKey: "shortcut.layoutVersion")
        currentDefaults.set(seedCustom.payload, forKey: unprefixedShortcutKey(.invincibility))
        currentDefaults.events.removeAll()

        var currentStore = DeclaredHades2Shortcuts(defaults: currentDefaults)
        XCTAssertTrue(currentStore.canEdit && currentStore.chord(.invincibility) == custom,
                     "old unreadable layout overrode the authoritative current namespace")
        XCTAssertTrue(currentStore.set(.invincibility, chord: seedCustom) == .applied)
        let reopened = DeclaredHades2Shortcuts(defaults: currentDefaults)
        XCTAssertTrue(reopened.chord(.invincibility) == seedCustom)
        XCTAssertTrue(currentDefaults.object(forKey: "shortcut.layoutVersion") as? AnyHashable
                     == legacyMarker as? AnyHashable)
        XCTAssertTrue(HotkeyChord(payload: currentDefaults.object(forKey: unprefixedShortcutKey(.invincibility)) as Any)
                     == seedCustom)
        XCTAssertTrue(!currentDefaults.events.contains { $0.hasPrefix("remove:shortcut.") || $0.hasPrefix("set:shortcut.") })
    }

    let interruptedDefaults = makeDefaults()
    interruptedDefaults.set(DeclaredHades2Shortcuts.currentLayoutVersion, forKey: "hades2.shortcut.layoutVersion")
    interruptedDefaults.set(custom.payload, forKey: shortcutKey(.invincibility))
    interruptedDefaults.set(6, forKey: "shortcut.layoutVersion")
    interruptedDefaults.set(seedCustom.payload, forKey: unprefixedShortcutKey(.invincibility))
    interruptedDefaults.set(seedCustom.payload, forKey: "shortcut.action.gardenQoL")
    let interruptedRecovered = DeclaredHades2Shortcuts(defaults: interruptedDefaults)
    XCTAssertTrue(interruptedRecovered.chord(.invincibility) == custom)
    XCTAssertTrue(interruptedDefaults.integer(forKey: "hades2.shortcut.layoutVersion") == DeclaredHades2Shortcuts.currentLayoutVersion)
    XCTAssertTrue(interruptedDefaults.object(forKey: "shortcut.layoutVersion") == nil)
    XCTAssertTrue(interruptedDefaults.object(forKey: unprefixedShortcutKey(.invincibility)) == nil)
    XCTAssertTrue(interruptedDefaults.object(forKey: "shortcut.action.gardenQoL") == nil)

    // v7 store with already-deleted shortcut.layoutVersion but leftover unprefixed keys must preserve v7 bindings.
    let v7WorldExitChord = HotkeyChord(keyCode: 9, modifiers: HotkeyChord.commandModifier, keyLabel: "V")
    let v7LeftoverDefaults = makeDefaults()
    v7LeftoverDefaults.set(7, forKey: "hades2.shortcut.layoutVersion")
    v7LeftoverDefaults.set(custom.payload, forKey: shortcutKey(.invincibility))
    v7LeftoverDefaults.set(v7WorldExitChord.payload, forKey: legacyWorldExitKey)
    v7LeftoverDefaults.set(seedCustom.payload, forKey: "shortcut.action.godMode")
    v7LeftoverDefaults.set(seedCustom.payload, forKey: "shortcut.action.gardenQoL")
    let v7LeftoverMigrated = DeclaredHades2Shortcuts(defaults: v7LeftoverDefaults)
    XCTAssertTrue(v7LeftoverMigrated.chord(.invincibility) == custom)
    XCTAssertTrue(v7LeftoverMigrated.chord(.applyWorldExit) == v7WorldExitChord)
    XCTAssertTrue(v7LeftoverDefaults.integer(forKey: "hades2.shortcut.layoutVersion") == DeclaredHades2Shortcuts.currentLayoutVersion)
    XCTAssertTrue(v7LeftoverDefaults.object(forKey: "shortcut.action.godMode") == nil)
    XCTAssertTrue(v7LeftoverDefaults.object(forKey: "shortcut.action.gardenQoL") == nil)
    XCTAssertTrue(v7LeftoverDefaults.object(forKey: legacyWorldExitKey) == nil)

    // v7 store with stale v5 marker and unprefixed keys must keep committed v7 overrides over v5.
    let v7WithStaleV5Defaults = makeDefaults()
    v7WithStaleV5Defaults.set(7, forKey: "hades2.shortcut.layoutVersion")
    v7WithStaleV5Defaults.set(custom.payload, forKey: shortcutKey(.invincibility))
    v7WithStaleV5Defaults.set(5, forKey: "shortcut.layoutVersion")
    v7WithStaleV5Defaults.set(seedCustom.payload, forKey: "shortcut.action.godMode")
    let v7StaleV5Migrated = DeclaredHades2Shortcuts(defaults: v7WithStaleV5Defaults)
    XCTAssertTrue(v7StaleV5Migrated.chord(.invincibility) == custom)
    XCTAssertTrue(v7WithStaleV5Defaults.integer(forKey: "hades2.shortcut.layoutVersion") == DeclaredHades2Shortcuts.currentLayoutVersion)
    XCTAssertTrue(v7WithStaleV5Defaults.object(forKey: "shortcut.layoutVersion") == nil)
    XCTAssertTrue(v7WithStaleV5Defaults.object(forKey: "shortcut.action.godMode") == nil)

    var imported = DeclaredHades2Shortcuts(defaults: makeDefaults())
    let applied = imported.applyProfile([
        "_layoutVersion": 1,
        "disableAll": unrelatedChord.payload,
        "spawnPickup": samePhysical.payload,
        "infiniteHealth": custom.payload,
        "applyNextRoomReward": seedCustom.payload,
    ])
    XCTAssertTrue(applied == .applied)
    XCTAssertTrue(imported.chord(.disableAll) == disableAllDefault)
    XCTAssertTrue(imported.chord(.infiniteHealth) == custom)
    XCTAssertTrue(imported.chord(.applyWorldExit) == seedCustom)
    XCTAssertTrue(imported.payload()["disableAll"] == nil && imported.payload()["spawnPickup"] == nil)
    XCTAssertTrue(unique(imported))

    XCTAssertTrue(HotkeyChord(payload: ["keyCode":18,"modifiers":Int(UInt32.max)+1,"keyLabel":"1"]) == nil)
    XCTAssertTrue(HotkeyChord(payload: ["keyCode":18,"modifiers":1,"keyLabel":"1"]) == nil)
    XCTAssertTrue(HotkeyChord(payload: ["keyCode":18,"modifiers":6144,"keyLabel":"\n"]) == nil)

    // Reset is a storage operation, not a visual reflow. It removes explicit
    // overrides and persists the current derived layout across a new store.
    let resetDefaults = makeDefaults()
    var resetStore = DeclaredHades2Shortcuts(defaults: resetDefaults)
    let resetChord = HotkeyChord(keyCode: 7, modifiers: HotkeyChord.commandModifier, keyLabel: "X")
    XCTAssertTrue(resetStore.set(.infiniteHealth, chord: resetChord) == .applied)
    XCTAssertTrue(resetDefaults.object(forKey: shortcutKey(.infiniteHealth)) != nil)
    resetStore.resetToDefaults()
    XCTAssertTrue(matchesDerivedDefaults(resetStore) && unique(resetStore))
    XCTAssertTrue(resetStore.chord(.disableAll) == disableAllDefault)
    XCTAssertTrue(resetDefaults.object(forKey: shortcutKey(.infiniteHealth)) == nil)
    XCTAssertTrue(resetStore.payload().keys.sorted() == ["_layoutVersion"])
    XCTAssertTrue(matchesDerivedDefaults(DeclaredHades2Shortcuts(defaults: resetDefaults)))
    // Reset remains meaningful after a Profile import and does not remove Profiles.
    XCTAssertTrue(resetStore.applyProfile(["_layoutVersion": 1, "infiniteHealth": resetChord.payload]) == .applied)
    XCTAssertTrue(resetStore.chord(.infiniteHealth) == resetChord)
    resetStore.resetToDefaults()
    XCTAssertTrue(matchesDerivedDefaults(resetStore))

    // Version 8 -> 9 migration preserves surviving custom overrides, retires forceLegendary
    // and forceDuo AFTER updating the layout version, shifts subsequent defaults cleanly,
    // and refuses v10+ schemas without overwriting.
    let v8Defaults = makeDefaults()
    v8Defaults.set(8, forKey: "hades2.shortcut.layoutVersion")
    let v8HealthChord = HotkeyChord(keyCode: 4, modifiers: HotkeyChord.commandModifier, keyLabel: "H")
    v8Defaults.set(v8HealthChord.payload, forKey: shortcutKey(.infiniteHealth))
    v8Defaults.set(HotkeyChord(keyCode: 11, modifiers: HotkeyChord.commandModifier, keyLabel: "B").payload,
                   forKey: "hades2.shortcut.action.forceLegendary")
    v8Defaults.set(HotkeyChord(keyCode: 8, modifiers: HotkeyChord.commandModifier, keyLabel: "C").payload,
                   forKey: "hades2.shortcut.action.forceDuo")
    let migratedV8 = DeclaredHades2Shortcuts(defaults: v8Defaults)
    XCTAssertTrue(v8Defaults.integer(forKey: "hades2.shortcut.layoutVersion") == DeclaredHades2Shortcuts.currentLayoutVersion)
    XCTAssertTrue(v8Defaults.object(forKey: "hades2.shortcut.action.forceLegendary") == nil)
    XCTAssertTrue(v8Defaults.object(forKey: "hades2.shortcut.action.forceDuo") == nil)
    XCTAssertTrue(migratedV8.chord(.infiniteHealth) == v8HealthChord)
    XCTAssertTrue(migratedV8.chord(.openSellTraits) == DeclaredHades2Shortcuts.defaultLayout()[.openSellTraits])
    XCTAssertTrue(unique(migratedV8))
    let futureStoreDefaults = makeDefaults()
    futureStoreDefaults.set(DeclaredHades2Shortcuts.currentLayoutVersion + 1, forKey: "hades2.shortcut.layoutVersion")
    futureStoreDefaults.set(v8HealthChord.payload, forKey: shortcutKey(.infiniteHealth))
    futureStoreDefaults.set(HotkeyChord(keyCode: 11, modifiers: HotkeyChord.commandModifier, keyLabel: "B").payload,
                            forKey: "hades2.shortcut.action.forceLegendary")
    let _ = DeclaredHades2Shortcuts(defaults: futureStoreDefaults)
    XCTAssertTrue(futureStoreDefaults.integer(forKey: "hades2.shortcut.layoutVersion") == DeclaredHades2Shortcuts.currentLayoutVersion + 1)
    XCTAssertTrue(futureStoreDefaults.object(forKey: "hades2.shortcut.action.forceLegendary") != nil,
                 "future shortcut schema must not be modified or cleaned up")

    // Legacy Profiles containing retired forceLegendary/forceDuo keys still import cleanly.
    var retiredKeyProfileStore = DeclaredHades2Shortcuts(defaults: makeDefaults())
    XCTAssertTrue(retiredKeyProfileStore.applyProfile([
        "_layoutVersion": 1,
        "forceLegendary": HotkeyChord(keyCode: 11, modifiers: HotkeyChord.commandModifier, keyLabel: "B").payload,
        "forceDuo": HotkeyChord(keyCode: 8, modifiers: HotkeyChord.commandModifier, keyLabel: "C").payload,
        "infiniteHealth": v8HealthChord.payload,
    ]) == .applied)
    XCTAssertTrue(retiredKeyProfileStore.chord(.infiniteHealth) == v8HealthChord)

    print("shortcut_chord_semantics_ok")
}
