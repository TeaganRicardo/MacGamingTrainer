import Foundation
import XCTest
@testable import TrainerCore

struct PublishedCheatSpec: Decodable {
    struct ActionSpec: Decodable { let command: String; let valueParam: String? }
    let id: String; let kind: String; let action: ActionSpec; let shortcutId: String?; let aliases: [String]?
}
struct Corpus: Decodable {
    let definitions: [PublishedCheatSpec]
    let labels: [String: [String: String]]
}

final class FixtureContracts: XCTestCase {
    func testPublishedCatalog() throws {
        let workbench = try JSONDecoder().decode(GamePackWorkbench.self, from: Data(contentsOf: URL(fileURLWithPath:
            try XCTUnwrap(ProcessInfo.processInfo.environment["MGT_XCTEST_WORKBENCH"]))))
        let expected = try JSONDecoder().decode(Corpus.self, from: Data(contentsOf: URL(fileURLWithPath:
            try XCTUnwrap(ProcessInfo.processInfo.environment["MGT_XCTEST_CATALOG"]))))
        let layout = try XCTUnwrap(workbench.shortcuts)
        let metrics = workbench.sections.flatMap(\.groups).flatMap { group -> [GamePackWorkbench.Metric] in
            if case .metrics(let cards, _, _) = group { return cards }; return []
        }
        struct Observed {
            let kind: String
            let request: GamePackWorkbench.Request
            let title: String
            let help: String?
            let shortcut: Bool
        }
        var actual: [String:Observed] = [:]
        func add(_ id: String, _ kind: String, _ action: GamePackWorkbench.Action, _ title: String,
                 _ help: String? = nil, _ shortcut: Bool = false) {
            XCTAssertNil(actual.updateValue(.init(kind:kind,request:action.live,title:title,help:help,shortcut:shortcut),forKey:id),id)
        }
        for row in workbench.rows {
            let kind: String
            switch row.kind {
            case .toggle: kind = "toggle"
            case .speed, .select, .percent: kind = "value"
            case .action: kind = "one_shot"
            }
            add(row.id,kind,row.action,row.title,row.help,row.shortcut)
            if let rate = row.multiplier { add(rate.id,"value",rate.action,rate.title ?? row.title,rate.help) }
            if let paired = row.pairedAction { add(paired.id,"one_shot",paired.action,paired.shortcutTitle ?? row.title,paired.help,paired.shortcut) }
        }
        for metric in metrics {
            if let edit = metric.edit { add(metric.id,"value",edit.action,metric.title,metric.help) }
            if let lock = metric.lock { add(lock.id,"lock",lock.action,metric.title) }
            if let maximum = metric.maximumEdit { add(maximum.id,"value",maximum.action,maximum.title ?? metric.title) }
        }
        add("disableAll","one_shot",try XCTUnwrap(workbench.session.disableAll),"host.disableAll",nil,true)
        let moved = ["runGold":"money","spawnReward":"spawnOlympian","forceLegendary":"boonForceLegendary","forceDuo":"boonForceDuo"]
        for published in expected.definitions {
            let id = moved[published.id] ?? published.id
            let report = try XCTUnwrap(actual[id], "missing published control: "+id)
            XCTAssertEqual(report.kind,published.kind,id)
            XCTAssertEqual(report.request.command,published.action.command,id)
            if ["forceLegendary","forceDuo"].contains(published.id) {
                // Native rarity commands now use a typed field selector.
                XCTAssertEqual(report.request.params["workbenchField"],.string(published.id))
                XCTAssertEqual(report.request.valueParam,"value")
            } else {
                XCTAssertEqual(report.request.valueParam,published.action.valueParam,id)
            }
            XCTAssertEqual(report.shortcut,published.shortcutId != nil,id)
            for alias in published.aliases ?? [] { XCTAssertEqual(layout.aliases[alias],id) }
        }
        XCTAssertEqual(layout.aliases,["godMode":"invincibility","applyNextRoomReward":"applyWorldExit"])
        XCTAssertTrue(Set(layout.retired).isSuperset(of:["gardenQoL","damageEnabled"]))
        for control in actual.values {
            for key in [control.title,control.help].compactMap({$0}) {
                for (language,table) in expected.labels {
                    let value = table[key] ?? ""
                    XCTAssertTrue(!value.isEmpty && !value.contains("{term:"),"missing \(language): \(key)")
                }
            }
        }
        var shortcuts = TrainerPackShortcuts(workbench,gameID:"hades2",defaults:InMemoryDefaults())
        XCTAssertEqual(shortcuts.entries.map(\.action.rawValue),layout.slots.compactMap{$0})
        let expectedShortcutIDs = Set(expected.definitions.compactMap(\.shortcutId)).union(["decreaseGameSpeed","increaseGameSpeed"])
        XCTAssertEqual(Set(shortcuts.entries.map(\.action.rawValue)),expectedShortcutIDs)
        let canonical: [String:Any] = ["keyCode":14,"modifiers":6144,"keyLabel":"E"]
        XCTAssertEqual(shortcuts.applyProfile([
            "_layoutVersion":1,
            "applyNextRoomReward":["keyCode":13,"modifiers":6144,"keyLabel":"W"],
            "applyWorldExit":canonical,
            "damageEnabled":["keyCode":19,"modifiers":6144,"keyLabel":"2"],
        ]),.applied)
        let payload = shortcuts.store.payload()
        XCTAssertNil(payload["applyNextRoomReward"])
        XCTAssertNil(payload["damageEnabled"])
        XCTAssertEqual(payload["applyWorldExit"] as? NSDictionary,canonical as NSDictionary)
    }
}
