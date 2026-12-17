import Foundation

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
    precondition(store.chord(.invincibility) == legacy)
    precondition(defaults.integer(forKey: "hades2.shortcut.layoutVersion") == Hades2ShortcutStore.currentLayoutVersion)
    precondition(defaults.object(forKey: "shortcut.layoutVersion") == nil)
    precondition(defaults.object(forKey: "shortcut.action.godMode") == nil)
    precondition(defaults.object(forKey: "shortcut.action.invincibility") == nil)
    precondition(defaults.object(forKey: "hades2.shortcut.action.invincibility") != nil)
    precondition(store.payload()["invincibility"] != nil)
    precondition(store.payload()["godMode"] == nil)

    print("invincibility_shortcut_migration_ok")
}
