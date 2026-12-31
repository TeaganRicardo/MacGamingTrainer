import Foundation
import XCTest
@testable import TrainerCore

func invincibilityShortcutMigration() {
    // InMemoryDefaults (tests/fixtures/swift) keeps this harness off the real
    // preferences directory; a real suite there cannot be cleaned up afterwards.
    let defaults = InMemoryDefaults()
    defaults.set(5, forKey: "shortcut.layoutVersion")

    let legacy = HotkeyChord(
        keyCode: 7,
        modifiers: HotkeyChord.commandModifier | HotkeyChord.shiftModifier,
        keyLabel: "X"
    )
    defaults.set(legacy.payload, forKey: "shortcut.action.godMode")

    let store = DeclaredHades2Shortcuts(defaults: defaults)
    XCTAssertTrue(store.chord(.invincibility) == legacy)
    XCTAssertTrue(defaults.integer(forKey: "hades2.shortcut.layoutVersion") == DeclaredHades2Shortcuts.currentLayoutVersion)
    XCTAssertTrue(defaults.object(forKey: "shortcut.layoutVersion") == nil)
    XCTAssertTrue(defaults.object(forKey: "shortcut.action.godMode") == nil)
    XCTAssertTrue(defaults.object(forKey: "shortcut.action.invincibility") == nil)
    XCTAssertTrue(defaults.object(forKey: "hades2.shortcut.action.invincibility") != nil)
    XCTAssertTrue(store.payload()["invincibility"] != nil)
    XCTAssertTrue(store.payload()["godMode"] == nil)

    // A partial upgrade may leave both names. The version on disk decides
    // which binding the player was using when the upgrade started.
    let newer = HotkeyChord(keyCode: 9, modifiers: HotkeyChord.commandModifier, keyLabel: "V")
    let original = HotkeyChord.controlOptionDigit(1)!
    let layouts: [(Int, Any, Any, HotkeyChord)] = [
        (3, 0, 2, HotkeyChord.controlOptionDigit(0)!),
        (4, legacy.payload, newer.payload, legacy),
        (4, original.payload, newer.payload, original),
        (4, "unreadable", newer.payload, newer),
        (5, legacy.payload, newer.payload, legacy),
        (6, legacy.payload, newer.payload, newer),
    ]
    for (version, oldValue, newValue, expected) in layouts {
        let mixed = InMemoryDefaults()
        mixed.set(version, forKey: "shortcut.layoutVersion")
        mixed.set(oldValue, forKey: "shortcut.action.godMode")
        mixed.set(newValue, forKey: "shortcut.action.invincibility")
        for _ in 0..<2 {
            XCTAssertEqual(DeclaredHades2Shortcuts(defaults: mixed).chord(.invincibility), expected, "v\(version)")
        }
        XCTAssertNil(mixed.object(forKey: "shortcut.action.godMode"))
        XCTAssertNil(mixed.object(forKey: "shortcut.action.invincibility"))
    }

    print("invincibility_shortcut_migration_ok")
}
