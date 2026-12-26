import Foundation
import XCTest

func workbenchNavigation(labelsURL: URL) throws {
    let data = try Data(contentsOf: labelsURL)
    let labels = try! JSONDecoder().decode([String: [String]].self, from: data)
    func resolve(_ key: String) -> [String] { labels[key] ?? [] }
    func matches(_ query: String) -> [Hades2WorkbenchEntry] {
        Hades2WorkbenchCatalog.matches(query, resolving: resolve)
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

    XCTAssertTrue(matches("  \n ").isEmpty, "an empty query must preserve the ordinary workbench")
    XCTAssertTrue(matches("无限金币").contains { $0.shortcut == .infiniteMoney && $0.section == .common })
    XCTAssertTrue(matches(" INFINITE  GOLD ").contains { $0.shortcut == .infiniteMoney }, "English search must tolerate case and spacing")
    XCTAssertTrue(matches("悟性").contains { $0.titleKey == "hades2.stat.grasp" && $0.section == .values })
    XCTAssertTrue(matches("Grasp").contains { $0.titleKey == "hades2.stat.grasp" && $0.section == .values })
    for key in ["hades2.stat.castRadius", "hades2.stat.castDuration", "hades2.stat.attackRange", "hades2.stat.specialRange",
                "hades2.stat.dashInterval", "hades2.stat.manaCost", "hades2.stat.enemyProjectileSpeed"] {
        XCTAssertTrue(resolve(key).count == 2)
        for label in resolve(key) {
            XCTAssertTrue(matches(label).contains { $0.titleKey == key && $0.section == .values })
        }
    }
    XCTAssertTrue(matches("花园瞬间成熟").contains { $0.shortcut == .matureGarden && $0.section == .resources })
    XCTAssertTrue(matches("Chaos Gate").contains { $0.titleKey == "hades2.chaosGate.title" && $0.section == .rooms })
    for key in ["hades2.traits.remainingUses", "hades2.traits.expireNow", "hades2.traits.chaos.cancelPair", "hades2.rarity.minimum"] {
        for label in resolve(key) {
            XCTAssertTrue(matches(label).contains { $0.searchKeys.contains(key) && $0.section == .boons },
                         "a visible non-shortcut function is absent from search: \(label)")
        }
    }
    for (id, key) in [("acquireExactBoon", "hades2.spawn.exactBoons"),
                      ("acquireChaosPair", "hades2.shortcut.acquireChaosPair")] {
        for label in resolve("hades2.shortcut." + id) + resolve(key) {
            XCTAssertTrue(matches(label).contains { $0.titleKey == key && $0.shortcut == nil && $0.section == .boons })
        }
        XCTAssertTrue(Hades2CheatCatalog.definition(id: id)?.shortcutID == nil)
    }
    XCTAssertTrue(matches("无法匹配的功能").isEmpty)
    let entries = Hades2WorkbenchCatalog.entries
    for metric in Hades2ExpandedMetric.order {
        XCTAssertTrue(entries.first { $0.id == metric.titleKey }?.icon == metric.icon)
    }
    for entry in entries {
        if let action = entry.shortcut { XCTAssertTrue(entry.icon == action.icon) }
    }
    XCTAssertTrue(Hades2BoonStat.attackRange.icon != Hades2BoonStat.specialRange.icon)
    XCTAssertTrue(ShortcutAction.infiniteHealth.icon == Hades2CheatCatalog.definition(id: "health")!.icon)
    XCTAssertTrue(ShortcutAction.infiniteHealth.icon != Hades2CheatCatalog.definition(id: "enemyHealth")!.icon)
    let numericKeys = entries.filter { $0.section == .values }.map(\.titleKey)
    XCTAssertTrue(numericKeys == ["hades2.vital.health", "hades2.vital.mana", "hades2.vital.armor", "hades2.vital.runGold"]
        + Hades2ExpandedMetric.order.map(\.titleKey), "search must follow the numeric card order")
    let expandedStats = Hades2ExpandedMetric.order.compactMap { metric -> String? in
        if case let .stat(id) = metric { return id }
        return nil
    }
    XCTAssertTrue(Set(expandedStats) == Set(Hades2CheatCatalog.statDefinitions.map(\.id)),
                 "every stat catalog entry must appear in Run Values")
    XCTAssertTrue(Set(entries.map(\.id)).count == entries.count, "search destinations must be stable and unique")
    XCTAssertTrue(Set(Hades2WorkbenchCatalog.orderedShortcutActions) == Set(ShortcutAction.allCases))
    XCTAssertTrue(Hades2WorkbenchCatalog.orderedShortcutActions.count == ShortcutAction.allCases.count)
    XCTAssertTrue(entries.contains { $0.titleKey == "hades2.feature.damageMultiplier" && $0.shortcut == nil && $0.section == .values })
    XCTAssertTrue(!ShortcutAction.allCases.contains { $0.rawValue == "damageEnabled" })
    // Disable All is projected from the real Management action rather than
    // duplicated in the module's shortcut search catalog. The native model
    // flow verifies its stable shortcut.disableAll result, labels and admission.
    XCTAssertTrue(!entries.contains { $0.section == .management })
    for action in ShortcutAction.allCases where action != .disableAll {
        XCTAssertTrue(entries.filter { $0.searchKeys.contains(action.presentationKey) }.count == 1,
                     "a current shortcut action is absent or duplicated")
    }
    for entry in entries {
        XCTAssertTrue(labels[entry.titleKey]?.count == 2, "search must use shipped bilingual labels: \(entry.titleKey)")
    }
    for (action, titleKey) in [
        (ShortcutAction.decreaseGameSpeed, "hades2.gameSpeed.title"),
        (.applyWorldExit, "hades2.worldActions.modifyExit"),
        (.applyNextOccurrence, "hades2.occurrence.title"),
        (.generateChaosGate, "hades2.chaosGate.title"),
        (.spawnOlympian, "hades2.spawn.olympianBoons"),
        (.spawnPickup, "hades2.spawn.pickupRewards"),
        (.spawnSpecial, "hades2.spawn.characterRewards"),
    ] {
        let entry = entries.first { $0.shortcut == action }!
        XCTAssertTrue(entry.titleKey == titleKey)
        for (index, label) in resolve(titleKey).enumerated() {
            let sameTitle = matches(label).filter { resolve($0.titleKey)[index] == label }
            XCTAssertTrue(sameTitle.map(\.id) == [entry.id], "duplicate destination for \(label)")
        }
        for alias in resolve(action.presentationKey) {
            XCTAssertTrue(matches(alias).contains { $0.id == entry.id }, "lost search alias \(alias)")
        }
    }
    XCTAssertTrue(ShortcutAction.allCases.filter { $0 != .disableAll }.allSatisfy { action in
        matches(resolve(action.presentationKey)[0]).contains { $0.searchKeys.contains(action.presentationKey) }
    })
    print("hades2_workbench_navigation_ok")
}
