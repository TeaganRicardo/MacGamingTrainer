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
    let entries = matches("")
    func assertSearch(_ key: String, _ id: String, _ section: String) {
        XCTAssertEqual(resolve(key).count,2,key)
        for label in resolve(key) {
            XCTAssertTrue(matches(label).contains { $0.id == id && $0.section.id == section },
                          "lost actual discovery destination: \(label) -> \(id)")
        }
    }
    XCTAssertTrue(matches(" INFINITE  GOLD ").contains { $0.id == "infiniteMoney" })
    assertSearch("host.control.infiniteGold","infiniteMoney","common")
    assertSearch("hades2.vital.maxHealth","maxHealth","values")
    assertSearch("hades2.vital.maxMana","maxMana","values")
    assertSearch("hades2.stat.grasp","grasp","values")
    for id in ["castRadius","castDuration","attackRange","specialRange","dashInterval","manaCost"] {
        assertSearch("hades2.stat." + id,id,"values")
    }
    assertSearch("host.control.enemyProjectileSpeed","enemyProjectileSpeed","values")
    assertSearch("hades2.garden.title","matureGarden","resources")
    assertSearch("hades2.chaosGate.title","chaosGateProbability","rooms")
    assertSearch("hades2.traits.remainingUses","traitUses","boons")
    assertSearch("host.control.expireNow","expire_trait","boons")
    assertSearch("hades2.traits.chaos.cancelPair","remove_trait","boons")
    assertSearch("hades2.rarity.minimum","boonMinimumRarity","boons")
    assertSearch("hades2.spawn.exactBoons","exactBoons","boons")
    assertSearch("hades2.shortcut.acquireExactBoon","exactBoons","boons")
    assertSearch("hades2.shortcut.acquireChaosPair","acquireChaosPair","boons")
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
        "health","maxHealth","mana","maxMana","money","armor","primedMana","damageMultiplier","crit","attackSpeed","chargeSpeed","attackRange","specialRange",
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
