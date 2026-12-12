"""Function search locates the continuous Hades workbench in both languages."""

import json
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / 'Tools'))
sys.path.insert(0, str(ROOT / "tests"))
from swift_test_compiler import SWIFT_CORE_MODULE, SwiftModule, compile_swift_test
trainer_host = (ROOT / 'Sources/Core/Host/TrainerHost.swift').read_text()
assert 'TrainerWorkbenchSearchField(' in trainer_host
assert 'resultsPresented' not in trainer_host
SWIFTC = shutil.which('swiftc')
assert SWIFTC, 'swiftc required for workbench search behavior'
labels = {}
for language in ('zh-CN', 'en'):
    entries = json.loads((ROOT/f'Modules/hades2/frontend/Presentation/Localization/hades2.{language}.json').read_text())['entries']
    for key, value in entries.items():
        labels.setdefault(key, []).append(value)
    host = (ROOT/f'Resources/Localization/{language}.lproj/Host.strings').read_text()
    for key, value in re.findall(r'^"([^"]+)"\s*=\s*"((?:\\.|[^"\\])*)";', host, re.M):
        labels.setdefault(key, []).append(json.loads('"'+value+'"'))

HARNESS = r'''
import Foundation
let data = #"""
__LABELS__
"""#.data(using: .utf8)!
let labels = try! JSONDecoder().decode([String: [String]].self, from: data)
func resolve(_ key: String) -> [String] { labels[key] ?? [] }
func matches(_ query: String) -> [Hades2WorkbenchEntry] {
    Hades2WorkbenchCatalog.matches(query, resolving: resolve)
}
let orderedTerms = [["Éther", "材料"], ["Aether", "materials"], ["éTHER", "材料"]]
func genericMatches(_ query: String) -> [Int] {
    TrainerWorkbenchSearch.matches(query, entries: [2, 0, 1]) { orderedTerms[$0] }
}
precondition(genericMatches(" ETHER\t材料 ") == [2, 0], "aliases, diacritics and input order must survive matching")
precondition(genericMatches("材料 ether missing").isEmpty, "every query token must match")
precondition(genericMatches(" \n\t ").isEmpty)
precondition(genericMatches("AETHER MATERIALS") == [1])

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
precondition(presentation.resultsPresented && presentation.selectedID == 2)
submit("ether 材料")
precondition(destinations == [2] && !presentation.resultsPresented, "submit must navigate to the first ordered result and dismiss")
show("unmatched")
precondition(presentation.resultsPresented && presentation.selectedID == nil, "a nonempty unmatched query must present the empty state")
submit("unmatched")
precondition(destinations == [2] && !presentation.resultsPresented)
show("ether")
submit("")
precondition(destinations == [2] && !presentation.resultsPresented, "clearing must not submit a captured previous result")
show("ether")
presentation.pageVisibilityChanged(false)
precondition(!presentation.resultsPresented && presentation.selectedID == nil)
show("materials", visible: false)
presentation.pageVisibilityChanged(true)
precondition(!presentation.resultsPresented, "returning to a page must not reopen a stale popover")
select(0, query: "ether", visible: false)
submit("ether", visible: false)
precondition(destinations == [2], "hidden-page callbacks must not navigate another page")
show("ether")
presentation.dismiss()
precondition(!presentation.resultsPresented && presentation.selectedID == nil)
select(0, query: "ether")
precondition(destinations == [2], "a queued row action must not outlive its popover")

// Keyboard selection follows stable identities through filtering and catalog
// refreshes, stops at either edge, and resolves today's result on Return.
show("ether")
precondition(presentation.moveSelection(by: 1, query: "ether", pageVisible: true, results: genericMatches("ether")))
precondition(presentation.selectedID == 0)
show("ETHER 材料")
precondition(presentation.selectedID == 0, "query refinement reset a still-present keyboard selection")
presentation.moveSelection(by: 1, query: "ETHER 材料", pageVisible: true, results: genericMatches("ETHER 材料"))
precondition(presentation.selectedID == 0, "Down wrapped past the last result")
presentation.moveSelection(by: -1, query: "ETHER 材料", pageVisible: true, results: genericMatches("ETHER 材料"))
presentation.moveSelection(by: -1, query: "ETHER 材料", pageVisible: true, results: genericMatches("ETHER 材料"))
precondition(presentation.selectedID == 2, "Up wrapped past the first result")
presentation.moveSelection(by: 1, query: "ether", pageVisible: true, results: genericMatches("ether"))
submit("ether")
precondition(destinations == [2, 0], "Return ignored the keyboard-selected destination")
presentation.moveSelection(by: -1, query: "ether", pageVisible: true, results: genericMatches("ether"))
precondition(presentation.resultsPresented && presentation.selectedID == 1, "Up did not reopen the retained query at its last result")
presentation.resultsChanged([2, 1])
precondition(presentation.selectedID == 1, "dynamic aliases reset a surviving result")
presentation.resultsChanged([2])
precondition(presentation.selectedID == 2, "removed selection did not fall back to the first current result")
presentation.resultsChanged([])
precondition(presentation.selectedID == nil && presentation.resultsPresented, "an empty refresh closed the discovery panel")
show("ether")
select(0, query: "aether")
precondition(destinations == [2, 0] && presentation.resultsPresented, "a removed row changed today's query presentation or navigated")
show("ether")
presentation.moveSelection(by: 1, query: "ether", pageVisible: true, results: genericMatches("ether"))
submit("aether")
precondition(destinations == [2, 0, 1], "Return used a stale array while the current query had changed")
precondition(!presentation.moveSelection(by: 1, query: " ", pageVisible: true, results: []))
precondition(!presentation.moveSelection(by: 1, query: "ether", pageVisible: false, results: [2, 0, 1]))
precondition(!presentation.resultsPresented && presentation.selectedID == nil)

let mixedResults = [2, 0, 3, 1]
var available: Set<Int> = [0, 1]
presentation.queryChanged("query", pageVisible: true, results: mixedResults.filter { available.contains($0) })
precondition(presentation.selectedID == 0, "a disabled result cannot own the default selection")
presentation.moveSelection(by: 1, query: "query", pageVisible: true, results: mixedResults.filter { available.contains($0) })
precondition(presentation.selectedID == 1, "arrows must skip disabled rows")
precondition(!presentation.select(3, query: "query", pageVisible: true, search: { _ in mixedResults },
                                  identifier: { $0 }, isAvailable: { available.contains($0) }) { destinations.append($0) })
available.remove(1)
precondition(presentation.submit(query: "query", pageVisible: true, search: { _ in mixedResults },
                                 identifier: { $0 }, isAvailable: { available.contains($0) }) { destinations.append($0) })
precondition(destinations == [2, 0, 1, 0], "Return must resolve newer availability and use the first available result")
available.removeAll()
precondition(!presentation.submit(query: "query", pageVisible: true, search: { _ in mixedResults },
                                  identifier: { $0 }, isAvailable: { available.contains($0) }) { destinations.append($0) })
precondition(presentation.resultsPresented && presentation.selectedID == nil && destinations == [2, 0, 1, 0],
             "an unavailable-only result list must show reasons without navigation or a selection")

precondition(matches("  \n ").isEmpty, "an empty query must preserve the ordinary workbench")
precondition(matches("无限金币").contains { $0.shortcut == .infiniteMoney && $0.section == .common })
precondition(matches(" INFINITE  GOLD ").contains { $0.shortcut == .infiniteMoney }, "English search must tolerate case and spacing")
precondition(matches("悟性").contains { $0.titleKey == "hades2.stat.grasp" && $0.section == .values })
precondition(matches("Grasp").contains { $0.titleKey == "hades2.stat.grasp" && $0.section == .values })
for key in ["hades2.stat.castRadius", "hades2.stat.castDuration", "hades2.stat.attackRange", "hades2.stat.specialRange",
            "hades2.stat.dashInterval", "hades2.stat.manaCost", "hades2.stat.enemyProjectileSpeed"] {
    precondition(resolve(key).count == 2)
    for label in resolve(key) {
        precondition(matches(label).contains { $0.titleKey == key && $0.section == .values })
    }
}
precondition(matches("花园瞬间成熟").contains { $0.shortcut == .matureGarden && $0.section == .resources })
precondition(matches("Chaos Gate").contains { $0.titleKey == "hades2.chaosGate.title" && $0.section == .rooms })
for key in ["hades2.traits.remainingUses", "hades2.traits.expireNow", "hades2.traits.chaos.cancelPair", "hades2.rarity.minimum"] {
    for label in resolve(key) {
        precondition(matches(label).contains { $0.searchKeys.contains(key) && $0.section == .boons },
                     "a visible non-shortcut function is absent from search: \(label)")
    }
}
for (id, key) in [("acquireExactBoon", "hades2.spawn.exactBoons"),
                  ("acquireChaosPair", "hades2.shortcut.acquireChaosPair")] {
    for label in resolve("hades2.shortcut." + id) + resolve(key) {
        precondition(matches(label).contains { $0.titleKey == key && $0.shortcut == nil && $0.section == .boons })
    }
    precondition(Hades2CheatCatalog.definition(id: id)?.shortcutID == nil)
}
precondition(matches("无法匹配的功能").isEmpty)
let entries = Hades2WorkbenchCatalog.entries
for metric in Hades2ExpandedMetric.order {
    precondition(entries.first { $0.id == metric.titleKey }?.icon == metric.icon)
}
for entry in entries {
    if let action = entry.shortcut { precondition(entry.icon == action.icon) }
}
precondition(Hades2BoonStat.attackRange.icon != Hades2BoonStat.specialRange.icon)
precondition(ShortcutAction.infiniteHealth.icon == Hades2CheatCatalog.definition(id: "health")!.icon)
precondition(ShortcutAction.infiniteHealth.icon != Hades2CheatCatalog.definition(id: "enemyHealth")!.icon)
let numericKeys = entries.filter { $0.section == .values }.map(\.titleKey)
precondition(numericKeys == ["hades2.vital.health", "hades2.vital.mana", "hades2.vital.armor", "hades2.vital.runGold"]
    + Hades2ExpandedMetric.order.map(\.titleKey), "search must follow the numeric card order")
let expandedStats = Hades2ExpandedMetric.order.compactMap { metric -> String? in
    if case let .stat(id) = metric { return id }
    return nil
}
precondition(Set(expandedStats) == Set(Hades2CheatCatalog.statDefinitions.map(\.id)),
             "every stat catalog entry must appear in Run Values")
precondition(Set(entries.map(\.id)).count == entries.count, "search destinations must be stable and unique")
precondition(Set(Hades2WorkbenchCatalog.orderedShortcutActions) == Set(ShortcutAction.allCases))
precondition(Hades2WorkbenchCatalog.orderedShortcutActions.count == ShortcutAction.allCases.count)
precondition(entries.contains { $0.titleKey == "hades2.feature.damageMultiplier" && $0.shortcut == nil && $0.section == .values })
precondition(!ShortcutAction.allCases.contains { $0.rawValue == "damageEnabled" })
for action in ShortcutAction.allCases {
    precondition(entries.filter { $0.searchKeys.contains(action.presentationKey) }.count == 1,
                 "a current shortcut action is absent or duplicated")
}
for entry in entries {
    precondition(labels[entry.titleKey]?.count == 2, "search must use shipped bilingual labels: \(entry.titleKey)")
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
    precondition(entry.titleKey == titleKey)
    for (index, label) in resolve(titleKey).enumerated() {
        let sameTitle = matches(label).filter { resolve($0.titleKey)[index] == label }
        precondition(sameTitle.map(\.id) == [entry.id], "duplicate destination for \(label)")
    }
    for alias in resolve(action.presentationKey) {
        precondition(matches(alias).contains { $0.id == entry.id }, "lost search alias \(alias)")
    }
}
precondition(ShortcutAction.allCases.allSatisfy { action in
    matches(resolve(action.presentationKey)[0]).contains { $0.searchKeys.contains(action.presentationKey) }
})
print("hades2_workbench_navigation_ok")
'''.replace('__LABELS__', json.dumps(labels, ensure_ascii=False))

with tempfile.TemporaryDirectory(prefix='mgt-workbench-navigation-') as temporary:
    main = Path(temporary)/'main.swift'
    binary = Path(temporary)/'search'
    main.write_text(HARNESS)
    # Portable: the Linux lane has no SwiftUI/AppKit, so this compiles only these
    # Foundation-level files.
    compile_swift_test(
        modules=[SwiftModule(SWIFT_CORE_MODULE, [ROOT/'Sources/Core/UI/TrainerSemanticIcon.swift',
                                                 ROOT/'Sources/Core/Cheats/TrainerCheatDefinition.swift',
                                                 ROOT/'Sources/Core/UI/TrainerWorkbenchSearch.swift']),
                 SwiftModule('Hades2', [ROOT/'Modules/hades2/frontend/Generated/Hades2Feature.generated.swift',
                                        ROOT/'Modules/hades2/frontend/Hades2Types.swift',
                                        ROOT/'Modules/hades2/frontend/Hades2Cheats.swift',
                                        ROOT/'Modules/hades2/frontend/Services/Hades2WorkbenchNavigation.swift'],
                             (SWIFT_CORE_MODULE,))],
        harness_sources=[main], output=binary, flags=(), swiftc=SWIFTC, cwd=ROOT,
    )
    subprocess.run([str(binary)], check=True)

workbench_view = (ROOT / "Modules/hades2/frontend/Views/Hades2RoomsSection.swift").read_text()
assert "specialSearch" not in workbench_view
assert "inline: true" in workbench_view
