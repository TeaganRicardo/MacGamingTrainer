
import Foundation
import XCTest
import TrainerCore
import Hades2CheatsFixture

struct PublishedCheatSpec: Decodable {
    struct ActionSpec: Decodable { let command: String; let valueParam: String? }
    let id: String; let kind: String; let action: ActionSpec; let shortcutId: String?; let aliases: [String]?
}

struct Corpus: Decodable {
    let definitions: [PublishedCheatSpec]
    let labels: [String: [String: String]]
}

enum Shortcut: String { case applyWorldExit }

final class FixtureContracts: XCTestCase {
    func testPublishedCatalog() throws {
        XCTAssertTrue(Hades2CheatCatalog.catalog.validationErrors().isEmpty, "Hades2 catalog reported validation errors")
        XCTAssertTrue(Hades2CheatCatalog.catalog.resolveID("godMode") == "invincibility", "Hades2 godMode alias did not resolve")
        XCTAssertTrue(Hades2CheatCatalog.catalog.resolveID("applyNextRoomReward") == "applyWorldExit", "Hades2 applyNextRoomReward alias did not resolve")
        XCTAssertTrue(Hades2CheatCatalog.catalog.resolveShortcutID("applyNextRoomReward") == "applyWorldExit", "Hades2 applyNextRoomReward shortcut alias did not resolve")
        XCTAssertTrue(Hades2CheatCatalog.catalog.resolveID("gardenQoL") == nil, "Hades2 retired gardenQoL resolved")
        XCTAssertTrue(Hades2CheatCatalog.catalog.resolveID("damageEnabled") == nil, "Hades2 retired damageEnabled resolved")
        let data2 = try Data(contentsOf: URL(fileURLWithPath: try XCTUnwrap(ProcessInfo.processInfo.environment["MGT_XCTEST_CATALOG"])))
        let expected = try JSONDecoder().decode(Corpus.self, from: data2)
        XCTAssertTrue(expected.definitions.count == Hades2CheatCatalog.catalog.definitions.count, "hades2 cheat definition count drifted")
        for (published, sw) in zip(expected.definitions, Hades2CheatCatalog.catalog.definitions) {
            XCTAssertTrue(published.id == sw.id, "hades2 id drifted: \(published.id) vs \(sw.id)")
            XCTAssertTrue(published.kind == sw.kind.rawValue, "hades2 kind drifted for \(published.id)")
            XCTAssertTrue(published.action.command == sw.action.command, "hades2 command drifted for \(published.id)")
            XCTAssertTrue(published.action.valueParam == sw.action.valueParam, "hades2 valueParam drifted for \(published.id)")
            XCTAssertTrue(published.shortcutId == sw.shortcutID, "hades2 shortcutID drifted for \(published.id)")
            XCTAssertTrue((published.aliases ?? []) == sw.aliases, "hades2 aliases drifted for \(published.id)")
            for key in [sw.label.rawKey, sw.help?.rawKey].compactMap({ $0 }) {
                for (language, table) in expected.labels {
                    let value = table[key] ?? ""
                    XCTAssertTrue(!value.isEmpty && !value.contains("{term:"), "missing or unresolved label \(language): \(key)")
                }
            }
        }
        // Exercise the same Core importer used by Hades II profile shortcuts.
        let defaults = UserDefaults(suiteName: "h2-catalog-" + UUID().uuidString)!
        let storage = TrainerShortcutStorage<Shortcut>(moduleID: "hades2", defaults: defaults)
        var shortcuts = TrainerShortcutStore(orderedActions: [.applyWorldExit], defaultLayout: [:], storage: storage)
        let aliases = Hades2CheatCatalog.legacyAliases.compactMapValues(Shortcut.init(rawValue:))
        let canonical: [String: Any] = ["keyCode": 14, "modifiers": 6144, "keyLabel": "E"]
        let current = shortcuts.applyProfile([
            "_layoutVersion": 1,
            "applyNextRoomReward": ["keyCode": 13, "modifiers": 6144, "keyLabel": "W"],
            "applyWorldExit": canonical,
            "damageEnabled": ["keyCode": 19, "modifiers": 6144, "keyLabel": "2"],
        ], legacyActionAliases: aliases)
        XCTAssertTrue(current == .applied, "legacy profile was refused")
        let payload = shortcuts.payload()
        XCTAssertTrue(Set(payload.keys) == ["_layoutVersion", "applyWorldExit"], "alias or retired shortcut leaked")
        XCTAssertTrue(payload["_layoutVersion"] as? Int == 1, "profile layout version changed")
        XCTAssertTrue(payload["applyWorldExit"] as? NSDictionary == canonical as NSDictionary, "alias overrode canonical shortcut")
        print("hades2_cheats_ok")
    }
}
