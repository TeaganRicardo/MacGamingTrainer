import Foundation
import XCTest
@testable import TrainerCore

/// Saved Profiles outlive the actions and defaults that they were written with.
func shortcutSemantics() {
    typealias Store = DeclaredHades2Shortcuts
    let defaults = Store.defaultLayout()
    XCTAssertEqual(Set(defaults.keys), Set(ShortcutAction.allCases))
    XCTAssertEqual(Store.controlOptionDefault(index: 9)?.displayText, "⌃⌥A", "legacy v4 defaults must remain frozen")
    func matchesDefaults(_ store: Store) -> Bool { defaults.allSatisfy { store.chord($0) == $1 } }
    func unique(_ store: Store) -> Bool {
        Set(ShortcutAction.allCases.map { TrainerHotkeyLayout.identity(store.chord($0)) }).count == ShortcutAction.allCases.count
    }
    let custom = HotkeyChord(keyCode: 7, modifiers: HotkeyChord.commandModifier, keyLabel: "X")
    let other = HotkeyChord(keyCode: 18, modifiers: HotkeyChord.commandModifier, keyLabel: "1")
    XCTAssertTrue(matchesDefaults(Store()) && unique(Store()))
    XCTAssertEqual(Store().payload().keys.sorted(), ["_layoutVersion"])
    XCTAssertEqual(Store().payload()["_layoutVersion"] as? Int, 1)

    // A retired ID keeps no key, and cannot take the chord of a surviving action.
    let retiredIDs = ["gardenQoL", "damageEnabled", "forceLegendary", "forceDuo", "acquireChaosPair", "acquireExactBoon"]
    var retiredProfile: [String: Any] = ["_layoutVersion": 1, "openSellTraits": custom.payload]
    for id in retiredIDs {
        XCTAssertNil(ShortcutAction(rawValue: id))
        retiredProfile[id] = custom.payload
    }
    var retired = Store()
    XCTAssertEqual(retired.applyProfile(retiredProfile), .applied)
    XCTAssertEqual(retired.payload().keys.sorted(), ["_layoutVersion", "openSellTraits"])
    XCTAssertEqual(retired.chord(.openSellTraits), custom)

    // A newer Profile layout changes nothing.
    var future = Store()
    XCTAssertEqual(future.applyProfile(["_layoutVersion": 2, "invincibility": custom.payload]), .unsupportedLayoutVersion(2))
    XCTAssertTrue(matchesDefaults(future) && future.payload()["invincibility"] == nil)

    // Legacy Profiles serialized every derived chord. Loading their untouched
    // layout uses the current defaults, while a real custom chord survives.
    let legacyV4Order = [
        "invincibility", "infiniteHealth", "infiniteMana", "instantCastCooldown", "hexAlwaysReady",
        "infiniteAmmo", "damageEnabled", "autoMiniGames", "gardenQoL", "boonRarityEnabled",
        "forceEnableRerolls", "forceLegendary", "forceDuo", "moneyMultiplierEnabled",
        "resourceMultiplierEnabled", "spawnOlympian", "spawnPickup", "spawnSpecial",
        "applyNextRoomReward", "disableAll",
    ]
    let legacyV4Profile: [String: Any] = Dictionary(uniqueKeysWithValues: legacyV4Order.enumerated().map { index, action in
        (action, Store.controlOptionDefault(index: index)!.payload as Any)
    })
    var legacyDefaults = Store()
    XCTAssertEqual(legacyDefaults.set(.invincibility, chord: custom), .applied)
    XCTAssertEqual(legacyDefaults.applyProfile(legacyV4Profile), .applied)
    XCTAssertTrue(matchesDefaults(legacyDefaults))

    var legacyCustomProfile = legacyV4Profile
    legacyCustomProfile["invincibility"] = custom.payload
    var legacyCustom = Store()
    XCTAssertEqual(legacyCustom.applyProfile(legacyCustomProfile), .applied)
    XCTAssertTrue(legacyCustom.chord(.invincibility) == custom && unique(legacyCustom))

    // Released Workers strip retired v4 keys and rewrite "applyNextRoomReward"
    // to "applyWorldExit". That canonical v4 payload still counts as a complete
    // legacy layout, so its computed defaults are not pinned.
    var canonicalV4Profile = legacyCustomProfile
    canonicalV4Profile["applyWorldExit"] = canonicalV4Profile.removeValue(forKey: "applyNextRoomReward")
    for id in retiredIDs { canonicalV4Profile[id] = nil }
    var canonicalV4 = Store()
    XCTAssertEqual(canonicalV4.set(.applyWorldExit, chord: other), .applied)
    XCTAssertEqual(canonicalV4.applyProfile(canonicalV4Profile), .applied)
    XCTAssertEqual(canonicalV4.chord(.applyWorldExit), defaults[.applyWorldExit])
    XCTAssertTrue(canonicalV4.chord(.invincibility) == custom && unique(canonicalV4))

    // So does a v3 Profile without its retired "damageEnabled".
    let legacyV3Digits = [
        "invincibility": 1, "infiniteHealth": 2, "infiniteMana": 3, "instantCastCooldown": 4,
        "hexAlwaysReady": 5, "infiniteAmmo": 6, "autoMiniGames": 8,
        "moneyMultiplierEnabled": 9, "disableAll": 0,
    ]
    var legacyV3 = Store()
    XCTAssertEqual(legacyV3.set(.infiniteHealth, chord: custom), .applied)
    XCTAssertEqual(legacyV3.applyProfile(legacyV3Digits.mapValues { HotkeyChord.controlOptionDigit($0)!.payload }), .applied)
    XCTAssertTrue(matchesDefaults(legacyV3))

    // A current Profile replaces the layout.
    var replaced = Store()
    XCTAssertEqual(replaced.set(.invincibility, chord: custom), .applied)
    XCTAssertEqual(replaced.applyProfile(Store().payload()), .applied)
    XCTAssertTrue(matchesDefaults(replaced))
    var exchanged = Store().payload()
    exchanged["invincibility"] = defaults[.infiniteHealth]!.payload
    exchanged["infiniteHealth"] = defaults[.invincibility]!.payload
    XCTAssertEqual(replaced.applyProfile(exchanged), .applied)
    XCTAssertTrue(replaced.chord(.invincibility) == defaults[.infiniteHealth] && replaced.chord(.infiniteHealth) == defaults[.invincibility])
    XCTAssertTrue(unique(replaced))

    // An incomplete unversioned Profile only adds its own keys.
    let wanted = defaults[.infiniteHealth]!
    var partial = Store()
    XCTAssertEqual(partial.applyProfile(["invincibility": wanted.payload]), .applied)
    XCTAssertTrue(partial.chord(.invincibility) == wanted && partial.chord(.infiniteHealth) != wanted && unique(partial))
    var overridden = Store()
    XCTAssertEqual(overridden.set(.infiniteHealth, chord: other), .applied)
    XCTAssertEqual(overridden.applyProfile(["invincibility": other.payload]), .applied)
    XCTAssertTrue(overridden.chord(.invincibility) == other && overridden.chord(.infiniteHealth) != other && unique(overridden))

    // No Profile moves Disable All or takes its key, whatever its label says.
    let panic = TrainerHotkeyLayout.disableAllChord
    var imported = Store()
    XCTAssertEqual(imported.applyProfile([
        "_layoutVersion": 1,
        "disableAll": HotkeyChord(keyCode: 98, modifiers: HotkeyChord.commandModifier, keyLabel: "F4").payload,
        "spawnPickup": HotkeyChord(keyCode: panic.keyCode, modifiers: panic.modifiers, keyLabel: "Backspace").payload,
        "infiniteHealth": other.payload,
        "applyNextRoomReward": custom.payload,
    ]), .applied)
    XCTAssertEqual(imported.chord(.disableAll), panic)
    XCTAssertEqual(imported.chord(.infiniteHealth), other)
    XCTAssertEqual(imported.chord(.applyWorldExit), custom)
    XCTAssertEqual(imported.payload().keys.sorted(), ["_layoutVersion", "applyWorldExit", "infiniteHealth"])
    XCTAssertTrue(unique(imported))
    imported.resetToDefaults()
    XCTAssertTrue(matchesDefaults(imported))

    XCTAssertNil(HotkeyChord(payload: ["keyCode": 18, "modifiers": Int(UInt32.max) + 1, "keyLabel": "1"]))
    XCTAssertNil(HotkeyChord(payload: ["keyCode": 18, "modifiers": 1, "keyLabel": "1"]))
    XCTAssertNil(HotkeyChord(payload: ["keyCode": 18, "modifiers": 6144, "keyLabel": "\n"]))

    print("shortcut_chord_semantics_ok")
}
