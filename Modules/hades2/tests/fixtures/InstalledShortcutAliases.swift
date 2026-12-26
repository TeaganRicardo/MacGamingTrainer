import Foundation
import XCTest
@testable import TrainerCore

/// The App prepares the stored shortcuts at every start, also without the pack. The installed pack
/// still imports the aliases of its own layout, so only a stored canonical binding may remove one.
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
        func seeded(_ chords: [String: HotkeyChord]) -> InMemoryDefaults {
            let defaults = InMemoryDefaults()
            defaults.set(version, forKey: Store.layoutVersionKey)
            for (key, chord) in chords { defaults.set(chord.payload, forKey: key) }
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
        XCTAssertNil(replaced.object(forKey: invincibility))
        XCTAssertEqual(Store(defaults: replaced).chord(.invincibility), second)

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
