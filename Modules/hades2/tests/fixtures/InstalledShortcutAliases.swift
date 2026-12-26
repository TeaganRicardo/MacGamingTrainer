import Foundation
import XCTest
@testable import TrainerCore

/// The App prepares the stored shortcuts at every start, also without the pack. The installed pack
/// still imports the aliases of its own layout, and only it can tell whether a current name holds a usable binding.
func installedShortcutAliases() {
    typealias Store = DeclaredHades2Shortcuts
    let first = HotkeyChord(keyCode: 9, modifiers: HotkeyChord.commandModifier, keyLabel: "V")
    let second = HotkeyChord(keyCode: 7, modifiers: HotkeyChord.commandModifier, keyLabel: "X")
    func key(_ id: String) -> String { "hades2.shortcut.action.\(id)" }
    let invincibility = key("godMode"), worldExit = key("applyNextRoomReward")
    func startWithoutPack(_ defaults: InMemoryDefaults) {
        for _ in 0..<2 { XCTAssertTrue(TrainerProductMigrations.prepareShortcutStorage(defaults: defaults).isEmpty) }
    }
    for version in [7, 8, Store.currentLayoutVersion] {
        func seeded(_ chords: [String: HotkeyChord], raw: [String: Any] = [:]) -> InMemoryDefaults {
            let defaults = InMemoryDefaults()
            defaults.set(version, forKey: Store.layoutVersionKey)
            for (key, chord) in chords { defaults.set(chord.payload, forKey: key) }
            for (key, value) in raw { defaults.set(value, forKey: key) }
            startWithoutPack(defaults)
            return defaults
        }
        let aliases = seeded([invincibility: first, worldExit: second])
        let imported = Store(defaults: aliases)
        XCTAssertEqual(imported.chord(.invincibility), first)
        XCTAssertEqual(imported.chord(.applyWorldExit), second)
        XCTAssertNil(aliases.object(forKey: invincibility))
        XCTAssertNil(aliases.object(forKey: worldExit))

        let replaced = seeded([invincibility: first, key("invincibility"): second])
        XCTAssertEqual(Store(defaults: replaced).chord(.invincibility), second)
        XCTAssertNil(replaced.object(forKey: invincibility))

        // A current name that holds another action's chord, or nothing readable, leaves the alias in use.
        let conflicting = seeded([key("infiniteHealth"): first, key("applyWorldExit"): first, worldExit: second])
        let resolved = Store(defaults: conflicting)
        XCTAssertEqual(resolved.chord(.infiniteHealth), first)
        XCTAssertEqual(resolved.chord(.applyWorldExit), second)
        XCTAssertNil(conflicting.object(forKey: worldExit))
        let unreadable = seeded([invincibility: first], raw: [key("invincibility"): "not a chord"])
        XCTAssertEqual(Store(defaults: unreadable).chord(.invincibility), first)
        XCTAssertNil(unreadable.object(forKey: invincibility))

        // A later action uses the alias's chord under its own name. The alias waits, however often the App starts.
        let waiting = seeded([invincibility: first, key("infiniteHealth"): first])
        for _ in 0..<2 {
            let store = Store(defaults: waiting)
            XCTAssertEqual(store.chord(.infiniteHealth), first)
            XCTAssertNotEqual(store.chord(.invincibility), first)
            startWithoutPack(waiting)
            XCTAssertNotNil(waiting.object(forKey: invincibility))
        }
        var freed = Store(defaults: waiting)
        XCTAssertEqual(freed.set(.infiniteHealth, chord: second), .applied)
        startWithoutPack(waiting)
        XCTAssertEqual(Store(defaults: waiting).chord(.invincibility), first)

        let forgotten = seeded([invincibility: first, key("infiniteHealth"): first])
        var reset = Store(defaults: forgotten)
        XCTAssertTrue(reset.resetToDefaults())
        startWithoutPack(forgotten)
        XCTAssertNil(forgotten.object(forKey: invincibility))
        XCTAssertEqual(Store(defaults: forgotten).payload().count, 1)
    }
}
