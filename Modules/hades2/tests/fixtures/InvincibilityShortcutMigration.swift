import Foundation
import XCTest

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

    let store = Hades2ShortcutStore(defaults: defaults)
    XCTAssertTrue(store.chord(.invincibility) == legacy)
    XCTAssertTrue(defaults.integer(forKey: "hades2.shortcut.layoutVersion") == Hades2ShortcutStore.currentLayoutVersion)
    XCTAssertTrue(defaults.object(forKey: "shortcut.layoutVersion") == nil)
    XCTAssertTrue(defaults.object(forKey: "shortcut.action.godMode") == nil)
    XCTAssertTrue(defaults.object(forKey: "shortcut.action.invincibility") == nil)
    XCTAssertTrue(defaults.object(forKey: "hades2.shortcut.action.invincibility") != nil)
    XCTAssertTrue(store.payload()["invincibility"] != nil)
    XCTAssertTrue(store.payload()["godMode"] == nil)

    print("invincibility_shortcut_migration_ok")
}
