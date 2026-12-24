
import Foundation
import XCTest
import TrainerCore
import HadesCheatsFixture

struct PublishedCheatSpec: Decodable {
    struct ActionSpec: Decodable { let command: String; let valueParam: String? }
    let id: String; let kind: String; let action: ActionSpec; let shortcutId: String?; let aliases: [String]?
}

final class FixtureContracts: XCTestCase {
    func testPublishedCatalog() throws {
        XCTAssertTrue(HadesCheatCatalog.catalog.validationErrors().isEmpty, "Hades catalog reported validation errors")
        XCTAssertEqual(HadesCheatCatalog.definition(id: "gameSpeed")?.help, .key("hades.gameSpeed.hint"),
                       "Hades must own the hint for its game speed ranges")
        let data = try Data(contentsOf: URL(fileURLWithPath: try XCTUnwrap(ProcessInfo.processInfo.environment["MGT_XCTEST_CATALOG"])))
        let published = try JSONDecoder().decode([PublishedCheatSpec].self, from: data)
        XCTAssertTrue(published.count == HadesCheatCatalog.catalog.definitions.count, "cheat definition count drifted")
        for (expected, sw) in zip(published, HadesCheatCatalog.catalog.definitions) {
            XCTAssertTrue(expected.id == sw.id, "id drifted: \(expected.id) vs \(sw.id)")
            XCTAssertTrue(expected.kind == sw.kind.rawValue, "kind drifted for \(expected.id)")
            XCTAssertTrue(expected.action.command == sw.action.command, "command drifted for \(expected.id)")
            XCTAssertTrue(expected.action.valueParam == sw.action.valueParam, "valueParam drifted for \(expected.id)")
            XCTAssertTrue(expected.shortcutId == sw.shortcutID, "shortcutID drifted for \(expected.id)")
            XCTAssertTrue((expected.aliases ?? []) == sw.aliases, "aliases drifted for \(expected.id)")
        }
        print("hades_cheats_ok")
    }
}
