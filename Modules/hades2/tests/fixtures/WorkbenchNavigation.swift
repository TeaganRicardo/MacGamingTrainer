import Foundation
import XCTest
@testable import TrainerCore

func workbenchNavigation(labelsURL: URL) throws {
    let data = try Data(contentsOf: labelsURL)
    let labels = try! JSONDecoder().decode([String: [String]].self, from: data)
    func resolve(_ key: String) -> [String] { labels[key] ?? [] }
    let environment = ProcessInfo.processInfo.environment
    let commands = try JSONSerialization.jsonObject(with: Data(contentsOf:URL(fileURLWithPath:
        try XCTUnwrap(environment["MGT_XCTEST_COMMANDS"])))) as! [[String:Any]]
    let workbench = try GamePackWorkbench.validated(Data(contentsOf: URL(fileURLWithPath:
        try XCTUnwrap(environment["MGT_XCTEST_WORKBENCH"]))),
        commands:Set(commands.map{$0["name"] as! String}),prefix:"hades2.",
        texts:Set(labels.filter{$0.value.count == 2}.keys))
    func matches(_ query: String) -> [TrainerPackSearchEntry] {
        TrainerPackSearchEntry.matches(query,workbench:workbench,resolving:resolve)
    }
    let orderedTerms = [["Éther", "材料"], ["Aether", "materials"], ["éTHER", "材料"]]
    func genericMatches(_ query: String) -> [Int] {
        TrainerWorkbenchSearch.matches(query, entries: [2, 0, 1]) { orderedTerms[$0] }
    }
    XCTAssertTrue(genericMatches(" ETHER\t材料 ") == [2, 0], "aliases, diacritics and input order must survive matching")
    XCTAssertTrue(genericMatches("材料 ether missing").isEmpty, "every query token must match")
    XCTAssertTrue(genericMatches(" \n\t ").isEmpty)
    XCTAssertTrue(genericMatches("AETHER MATERIALS") == [1])

    var presentation = TrainerWorkbenchSearchPresentation<Int>()
    var destinations: [Int] = []
    func show(_ query: String, visible: Bool = true) {
        presentation.queryChanged(query, pageVisible: visible, results: genericMatches(query))
    }
    func submit(_ query: String, visible: Bool = true) {
        presentation.submit(query: query, pageVisible: visible, search: genericMatches,
                            identifier: { $0 }) { destinations.append($0) }
    }
    func select(_ id: Int, query: String, visible: Bool = true) {
        presentation.select(id, query: query, pageVisible: visible, search: genericMatches,
                            identifier: { $0 }) { destinations.append($0) }
    }
    show("ether 材料")
    XCTAssertTrue(presentation.resultsPresented && presentation.selectedID == 2)
    submit("ether 材料")
    XCTAssertTrue(destinations == [2] && !presentation.resultsPresented, "submit must navigate to the first ordered result and dismiss")
    show("unmatched")
    XCTAssertTrue(presentation.resultsPresented && presentation.selectedID == nil, "a nonempty unmatched query must present the empty state")
    submit("unmatched")
    XCTAssertTrue(destinations == [2] && !presentation.resultsPresented)
    show("ether")
    submit("")
    XCTAssertTrue(destinations == [2] && !presentation.resultsPresented, "clearing must not submit a captured previous result")
    show("ether")
    presentation.pageVisibilityChanged(false)
    XCTAssertTrue(!presentation.resultsPresented && presentation.selectedID == nil)
    show("materials", visible: false)
    presentation.pageVisibilityChanged(true)
    XCTAssertTrue(!presentation.resultsPresented, "returning to a page must not reopen a stale popover")
    select(0, query: "ether", visible: false)
    submit("ether", visible: false)
    XCTAssertTrue(destinations == [2], "hidden-page callbacks must not navigate another page")
    show("ether")
    presentation.dismiss()
    XCTAssertTrue(!presentation.resultsPresented && presentation.selectedID == nil)
    select(0, query: "ether")
    XCTAssertTrue(destinations == [2], "a queued row action must not outlive its popover")

    // Keyboard selection follows stable identities through filtering and catalog
    // refreshes, stops at either edge, and resolves today's result on Return.
    show("ether")
    XCTAssertTrue(presentation.moveSelection(by: 1, query: "ether", pageVisible: true, results: genericMatches("ether")))
    XCTAssertTrue(presentation.selectedID == 0)
    show("ETHER 材料")
    XCTAssertTrue(presentation.selectedID == 0, "query refinement reset a still-present keyboard selection")
    presentation.moveSelection(by: 1, query: "ETHER 材料", pageVisible: true, results: genericMatches("ETHER 材料"))
    XCTAssertTrue(presentation.selectedID == 0, "Down wrapped past the last result")
    presentation.moveSelection(by: -1, query: "ETHER 材料", pageVisible: true, results: genericMatches("ETHER 材料"))
    presentation.moveSelection(by: -1, query: "ETHER 材料", pageVisible: true, results: genericMatches("ETHER 材料"))
    XCTAssertTrue(presentation.selectedID == 2, "Up wrapped past the first result")
    presentation.moveSelection(by: 1, query: "ether", pageVisible: true, results: genericMatches("ether"))
    submit("ether")
    XCTAssertTrue(destinations == [2, 0], "Return ignored the keyboard-selected destination")
    presentation.moveSelection(by: -1, query: "ether", pageVisible: true, results: genericMatches("ether"))
    XCTAssertTrue(presentation.resultsPresented && presentation.selectedID == 1, "Up did not reopen the retained query at its last result")
    presentation.resultsChanged([2, 1])
    XCTAssertTrue(presentation.selectedID == 1, "dynamic aliases reset a surviving result")
    presentation.resultsChanged([2])
    XCTAssertTrue(presentation.selectedID == 2, "removed selection did not fall back to the first current result")
    presentation.resultsChanged([])
    XCTAssertTrue(presentation.selectedID == nil && presentation.resultsPresented, "an empty refresh closed the discovery panel")
    show("ether")
    select(0, query: "aether")
    XCTAssertTrue(destinations == [2, 0] && presentation.resultsPresented, "a removed row changed today's query presentation or navigated")
    show("ether")
    presentation.moveSelection(by: 1, query: "ether", pageVisible: true, results: genericMatches("ether"))
    submit("aether")
    XCTAssertTrue(destinations == [2, 0, 1], "Return used a stale array while the current query had changed")
    XCTAssertTrue(!presentation.moveSelection(by: 1, query: " ", pageVisible: true, results: []))
    XCTAssertTrue(!presentation.moveSelection(by: 1, query: "ether", pageVisible: false, results: [2, 0, 1]))
    XCTAssertTrue(!presentation.resultsPresented && presentation.selectedID == nil)

    let mixedResults = [2, 0, 3, 1]
    var available: Set<Int> = [0, 1]
    presentation.queryChanged("query", pageVisible: true, results: mixedResults.filter { available.contains($0) })
    XCTAssertTrue(presentation.selectedID == 0, "a disabled result cannot own the default selection")
    presentation.moveSelection(by: 1, query: "query", pageVisible: true, results: mixedResults.filter { available.contains($0) })
    XCTAssertTrue(presentation.selectedID == 1, "arrows must skip disabled rows")
    XCTAssertTrue(!presentation.select(3, query: "query", pageVisible: true, search: { _ in mixedResults },
                                      identifier: { $0 }, isAvailable: { available.contains($0) }) { destinations.append($0) })
    available.remove(1)
    XCTAssertTrue(presentation.submit(query: "query", pageVisible: true, search: { _ in mixedResults },
                                     identifier: { $0 }, isAvailable: { available.contains($0) }) { destinations.append($0) })
    XCTAssertTrue(destinations == [2, 0, 1, 0], "Return must resolve newer availability and use the first available result")
    available.removeAll()
    XCTAssertTrue(!presentation.submit(query: "query", pageVisible: true, search: { _ in mixedResults },
                                      identifier: { $0 }, isAvailable: { available.contains($0) }) { destinations.append($0) })
    XCTAssertTrue(presentation.resultsPresented && presentation.selectedID == nil && destinations == [2, 0, 1, 0],
                 "an unavailable-only result list must show reasons without navigation or a selection")

    let entries = matches("")
    func assertSearch(_ key: String, _ id: String, _ section: String) {
        XCTAssertEqual(resolve(key).count,2,key)
        for label in resolve(key) {
            XCTAssertTrue(matches(label).contains { $0.id == id && $0.section.id == section },
                          "lost actual discovery destination: \(label) -> \(id)")
        }
    }
    XCTAssertTrue(matches(" INFINITE  GOLD ").contains { $0.id == "infiniteMoney" })
    assertSearch("hades2.feature.infiniteMoney","infiniteMoney","common")
    assertSearch("hades2.stat.grasp","grasp","values")
    for id in ["castRadius","castDuration","attackRange","specialRange","dashInterval","manaCost","enemyProjectileSpeed"] {
        assertSearch("hades2.stat." + id,id,"values")
    }
    assertSearch("hades2.garden.title","matureGarden","resources")
    assertSearch("hades2.chaosGate.title","chaosGateProbability","rooms")
    assertSearch("hades2.traits.remainingUses","traitUses","boons")
    assertSearch("hades2.traits.expireNow","expire_trait","boons")
    assertSearch("hades2.traits.chaos.cancelPair","remove_trait","boons")
    assertSearch("hades2.rarity.minimum","boonMinimumRarity","boons")
    assertSearch("hades2.spawn.exactBoons","exactBoons","boons")
    assertSearch("hades2.shortcut.acquireExactBoon","exactBoons","boons")
    assertSearch("hades2.shortcut.acquireChaosPair","chaosPair","boons")
    for (key,id,section) in [
        ("host.hotkeys.decreaseGameSpeed","gameSpeed","common"),
        ("host.hotkeys.increaseGameSpeed","gameSpeed","common"),
        ("hades2.shortcut.openPurgingPool","openSellTraits","boons"),
        ("hades2.shortcut.applyWorldExit","applyWorldExit","rooms"),
        ("hades2.shortcut.applyNextOccurrence","applyNextOccurrence","rooms"),
        ("hades2.shortcut.generateChaosGate","generateChaosGate","rooms"),
        ("hades2.shortcut.spawnOlympian","spawnOlympian","rooms"),
        ("hades2.shortcut.spawnPickup","spawnPickup","rooms"),
        ("hades2.shortcut.spawnSpecial","spawnSpecial","rooms"),
        ("hades2.gathering.restoreNative","gatheringFlora","resources"),
        ("hades2.gathering.restoreNative","chaosGateProbability","rooms"),
        ("hades2.chaosGate.probability","chaosGateProbability","rooms"),
        ("hades2.section.elements","elementFire","boons"),
    ] { assertSearch(key,id,section) }
    XCTAssertTrue(matches("无法匹配的功能").isEmpty)
    XCTAssertEqual(Set(entries.map(\.id)).count,entries.count)
    XCTAssertEqual(entries.filter{$0.section.id == "values"}.map(\.id),[
        "health","mana","armor","money","damageMultiplier","crit","attackSpeed","chargeSpeed","attackRange","specialRange",
        "castRadius","castDuration","moveSpeed","sprintSpeed","dashSpeed","dashInterval","manaCost","manaRegen","spellCharge",
        "grasp","dodge","enemyProjectileSpeed","enemyDamage","enemyHealth","rerolls","biomeTime"
    ])
    for entry in entries {
        XCTAssertEqual(resolve(entry.title).count,2,entry.title)
    }
    let byID = Dictionary(uniqueKeysWithValues:entries.map{($0.id,$0)})
    XCTAssertNotEqual(byID["attackRange"]?.icon,byID["specialRange"]?.icon)
    XCTAssertEqual(byID["infiniteHealth"]?.icon,byID["health"]?.icon)
    XCTAssertNotEqual(byID["infiniteHealth"]?.icon,byID["enemyHealth"]?.icon)
    XCTAssertFalse(entries.contains{$0.section.id == "management"})
    XCTAssertEqual(Set(DeclaredHades2Shortcuts.ordered),Set(ShortcutAction.allCases))
    XCTAssertNil(byID["damageEnabled"])
    for action in DeclaredHades2Shortcuts.ordered where action != .disableAll {
        let id = [.decreaseGameSpeed,.increaseGameSpeed].contains(action) ? "gameSpeed" : action.rawValue
        XCTAssertNotNil(byID[id],"shortcut destination missing: " + id)
    }
    for id in ["gameSpeed","applyWorldExit","applyNextOccurrence","spawnOlympian","spawnPickup","spawnSpecial"] {
        let entry = try XCTUnwrap(byID[id])
        for (index,label) in resolve(entry.title).enumerated() {
            let sameTitle = matches(label).filter { resolve($0.title)[index] == label }
            XCTAssertEqual(sameTitle.map(\.id),[id],"duplicate destination: " + label)
        }
    }
    print("hades2_workbench_navigation_ok")
}
