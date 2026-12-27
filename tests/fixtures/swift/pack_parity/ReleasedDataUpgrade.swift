import Foundation
import TrainerCore

/// Mount existing signed Packs over the last released built-in product's data.
/// The copied Worker files were written by the actual v0.6.1 release Workers.
@MainActor
enum ReleasedDataUpgrade {
    private struct Expected {
        let shortcut: String
        let initialSpeed: Double
        let initialToggle: Bool
        let presetSpeed: Double?
        let settingsFile: String?
    }

    private static let released: [String: Expected] = [
        "hades": .init(shortcut: "infiniteHealth", initialSpeed: 1.25, initialToggle: true,
                       presetSpeed: 1.75, settingsFile: "preferences.json"),
        "hades2": .init(shortcut: "invincibility", initialSpeed: 1.25, initialToggle: true,
                        presetSpeed: 1.75, settingsFile: "desired-state.json"),
        // Dead Cells persisted presets, not detached settings across App launches.
        "deadcells": .init(shortcut: "infiniteHealth", initialSpeed: 1, initialToggle: false,
                           presetSpeed: 2, settingsFile: nil),
        // Dave never re-arms a previous trainer's settings automatically.
        "dave_the_diver": .init(shortcut: "oxygen", initialSpeed: 1, initialToggle: false,
                                presetSpeed: nil, settingsFile: "dave-settings.json"),
    ]

    static func run(home: URL, ids: [String]) throws {
        let games = ids.filter { released[$0] != nil }
        precondition(!games.isEmpty)
        let defaults = InMemoryDefaults()
        let plist = try Data(contentsOf: home.appendingPathComponent("Library/Preferences/com.gao.macgamingtrainer.plist"))
        let values = try PropertyListSerialization.propertyList(from: plist, format: nil) as! [String: Any]
        for (key, value) in values { defaults.set(value, forKey: key) }
        let before = try Dictionary(uniqueKeysWithValues: games.compactMap { game -> (URL, Data)? in
            guard let file = released[game]!.settingsFile else { return nil }
            let url = BackendDataLayout.directory(gameID: game, home: home).appendingPathComponent(file)
            return (url, try Data(contentsOf: url))
        })

        let journey = MountedPackParity(home: home, defaults: defaults)
        journey.start(expected: Set(games))
        journey.require(journey.localization.language == .zhCN && defaults.string(forKey: "unrelated.fixture.key") == "retained",
                        "released app preference was not preserved")
        let localChord = HotkeyChord(keyCode: 7, modifiers: HotkeyChord.commandModifier, keyLabel: "X")
        let presetChord = HotkeyChord(keyCode: 99, modifiers: HotkeyChord.commandModifier, keyLabel: "F3")
        for game in games {
            let expected = released[game]!
            let context = journey.select(game), model = context.model
            let action = TrainerPackShortcut(rawValue: expected.shortcut)
            func value(_ id: String) -> BackendValue? { model.state?.controls[id]?.value }
            journey.require(!model.connected && value("gameSpeed")?.number == expected.initialSpeed &&
                            value(expected.shortcut) == .bool(expected.initialToggle),
                            "released settings were lost or a previous trainer's expired intent became active: " + game)
            journey.require(model.shortcuts.store.chord(action) == localChord, "released local shortcut was lost: " + game)
            if let file = expected.settingsFile {
                let url = BackendDataLayout.directory(gameID: game, home: home).appendingPathComponent(file)
                let current = try Data(contentsOf: url)
                journey.require(current == before[url], "opening the pack rewrote released settings: " + game)
            }
            if let preset = expected.presetSpeed {
                model.listProfiles()
                journey.wait("released preset listed") {
                    !context.session.currentStatus.busy && model.management.profiles.contains { $0.name == "Released preset" }
                }
                model.loadProfile("Released preset")
                journey.wait("released preset and its saved shortcut loaded") {
                    !context.session.currentStatus.busy && value("gameSpeed")?.number == preset &&
                    value(expected.shortcut) == .bool(true) && model.shortcuts.store.chord(action) == presetChord
                }
                journey.require(model.management.profileWarning == nil && !model.connected, "released preset did not load cleanly: " + game)
            }

            let manager = context.saveManager
            manager.refresh()
            journey.wait("released backup validated") {
                !manager.busy && manager.snapshots.contains { $0.name == "Released backup" && $0.valid && $0.protected && $0.fileCount == 1 }
            }
            let backup = manager.snapshots.first { $0.name == "Released backup" }!
            manager.restore(id: backup.id, preserveCurrent: true)
            journey.wait("released backup restored through Core") {
                !manager.busy && manager.notice == "host.save.notice.restored" &&
                manager.snapshots.contains { $0.origin == "preRestore" && $0.valid && $0.protected }
            }
            print("stage5_released_data_upgrade_ok \(game)")
        }
        journey.finish(expected: Set(games))
    }
}
