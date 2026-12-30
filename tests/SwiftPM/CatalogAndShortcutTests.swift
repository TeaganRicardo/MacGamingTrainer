import Foundation
import XCTest
@testable import TrainerCore

// Use in-memory defaults so the portable test does not create preference files.
private final class ShortcutMemoryDefaults: UserDefaults {
    private var values: [String: Any] = [:]
    override func object(forKey key: String) -> Any? { values[key] }
    override func integer(forKey key: String) -> Int { values[key] as? Int ?? 0 }
    override func set(_ value: Any?, forKey key: String) { values[key] = value }
    override func removeObject(forKey key: String) { values.removeValue(forKey: key) }
}

final class CatalogAndShortcutTests: XCTestCase {
    func testSharedEditorHeaderReaderFollowsTheSubject() throws {
        let data = Data("""
        {
          "id":"combined","title":"combined","icon":"controls",
          "inputs":[
            {"kind":"choice","id":"first","title":"first","param":"first"},
            {"kind":"choice","id":"second","title":"second","param":"second"},
            {"kind":"number","id":"shared","title":"quantity","param":"quantity","count":{"minimum":1,"maximum":10}},
            {"kind":"choice","id":"firstGrade","title":"grade","param":"grade","dependsOn":"first"},
            {"kind":"choice","id":"secondGrade","title":"grade","param":"grade","dependsOn":"second"}
          ],
          "actions":[
            {"id":"takeFirst","button":"take","subject":"first","inputIDs":["first","firstGrade","shared"],"action":{"command":"first"}},
            {"id":"takeSecond","button":"take","subject":"second","inputIDs":["second","secondGrade","shared"],"action":{"command":"second"}}
          ],
          "layout":{"header":["shared","firstGrade","secondGrade"],
                    "rows":[["first","takeFirst"],["second","takeSecond"]],"settingsSubject":"first"}
        }
        """.utf8)
        let editor = try JSONDecoder().decode(GamePackWorkbench.ChoiceEditor.self, from: data)
        func header(_ subject: String) -> [String] {
            editor.headerParts(for: subject).compactMap { part in
                if case .input(let input, let reader, _) = part { return "\(input.id):\(reader.id)" }
                return nil
            }
        }
        XCTAssertEqual(header("first"), ["shared:takeFirst", "firstGrade:takeFirst"])
        XCTAssertEqual(header("second"), ["shared:takeSecond", "secondGrade:takeSecond"])
        XCTAssertFalse(editor.layout.confirmSettingsChange)
    }

    func testWorkbenchSearchFindsLocalizedActionButtonsWithinTheirRows() throws {
        let data = Data("""
        {
          "workbenchVersion":1,"session":{"refresh":{"command":"refresh"}},
          "sections":[{"id":"tools","title":"tools","icon":"controls","groups":[{"kind":"rows","rows":[
            {"kind":"action","id":"first","title":"garden","button":"grow","icon":"sprout",
             "action":{"command":"first"},"searchTerms":["plants"]},
            {"kind":"action","id":"second","title":"field","button":"grow","icon":"sprout",
             "action":{"command":"second"}}
          ]}]}]
        }
        """.utf8)
        let workbench = try JSONDecoder().decode(GamePackWorkbench.self, from: data)
        let labels = ["grow": ["Mature Now", "立即催熟"], "plants": ["Plants", "植物"]]
        func matches(_ query: String) -> [String] {
            TrainerPackSearchEntry.matches(query, workbench: workbench) { labels[$0] ?? [$0] }.map(\.id)
        }
        XCTAssertEqual(matches("Mature Now"), ["first", "second"])
        XCTAssertEqual(matches("立即催熟"), ["first", "second"])
        XCTAssertEqual(matches("植物 mature"), ["first"])
        XCTAssertEqual(matches("field 催熟"), ["second"])
        XCTAssertTrue(matches("garden field").isEmpty)
    }

    func testResourceSearchResolvesSharedLabelsOncePerEditorAndQuery() throws {
        let workbench = try JSONDecoder().decode(GamePackWorkbench.self, from: Data("""
        {
          "workbenchVersion":1,"session":{"refresh":{"command":"refresh"}},
          "sections":[{"id":"tools","title":"section","icon":"controls","groups":[
            {"kind":"resourceEditor","editor":{"id":"items","title":"editor","icon":"chest",
             "count":{"minimum":0,"maximum":10},"action":{"command":"set_item","valueParam":"count"}}}
          ]}]
        }
        """.utf8))
        let catalog = try JSONDecoder().decode(GamePackWorkbench.ResourceCatalog.self, from: Data("""
        {"groups":[{"id":"fish","names":{"en":"Fish","zh-CN":"鱼"}}],"items":[
          {"id":"cod","group":"fish","names":{"en":"Cod","zh-CN":"鳕鱼"},"params":{}},
          {"id":"tuna","group":"fish","names":{"en":"Tuna","zh-CN":"金枪鱼"},"params":{}}
        ]}
        """.utf8))
        var names = ["editor": "Items", "section": "库存"]
        var reads: [String: Int] = [:]
        func matches(_ query: String) -> [String] {
            TrainerPackSearchEntry.resources(query, workbench: workbench, catalog: { _ in catalog }) { key in
                reads[key, default: 0] += 1
                return [names[key]!]
            }.map(\.item.id)
        }
        XCTAssertEqual(matches(" "), ["cod", "tuna"])
        XCTAssertTrue(reads.isEmpty)
        XCTAssertEqual(matches("items 库存 鱼"), ["cod", "tuna"])
        XCTAssertEqual(reads, ["editor": 1, "section": 1])
        names["editor"] = "Stock"
        XCTAssertEqual(matches("stock 鳕鱼"), ["cod"])
        XCTAssertTrue(matches("items").isEmpty)
    }

    func testWorkbenchSearchPresentation() {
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
    }

    private enum TestAction: String, CaseIterable, Hashable {
        case infiniteHealth, infiniteMoney, disableAll
    }

    func testDeclaredShortcutMigrationPreservesCanonicalAndScopedDefaults() {
        let prefs = ShortcutMemoryDefaults()
        let actions = TestAction.allCases
        let fixed = [TestAction.disableAll: TrainerHotkeyLayout.disableAllChord]
        let physical = TrainerHotkeyLayout.explicitLayout(slots: [.infiniteHealth, nil, .infiniteMoney, .disableAll], dedicated: fixed)
        let canonical = HotkeyChord.defaultShortcut(index: 6)!
        let old = HotkeyChord.defaultShortcut(index: 7)!
        let foreign = HotkeyChord.defaultShortcut(index: 8)!
        prefs.set(5, forKey: "sample.shortcut.layoutVersion")
        prefs.set(canonical.payload, forKey: "sample.shortcut.infiniteHealth")
        prefs.set(old.payload, forKey: "sample.shortcut.oldHealth")
        prefs.set(old.payload, forKey: "sample.shortcut.oldMoney")
        prefs.set(foreign.payload, forKey: "sample.shortcut.retired")
        prefs.set(foreign.payload, forKey: "other.shortcut.oldMoney")
        prefs.set(foreign.payload, forKey: "shortcut.action.oldMoney")
        func open() -> TrainerShortcutStore<TestAction> {
            TrainerShortcutStore(orderedActions: actions, defaultLayout: physical, lockedActions: fixed,
                moduleID: "sample", defaults: prefs, storageVersion: 6, actionPrefix: "shortcut.",
                aliases: ["oldHealth": .infiniteHealth, "oldMoney": .infiniteMoney], retired: ["retired"])
        }
        var store = open()
        XCTAssertEqual(store.chord(.infiniteHealth), canonical)
        XCTAssertEqual(store.chord(.infiniteMoney), old)
        XCTAssertEqual(prefs.object(forKey: "sample.shortcut.layoutVersion") as? Int, 6)
        XCTAssertNil(prefs.object(forKey: "sample.shortcut.oldHealth"))
        XCTAssertNil(prefs.object(forKey: "sample.shortcut.retired"))
        XCTAssertNotNil(prefs.object(forKey: "other.shortcut.oldMoney"))
        XCTAssertNotNil(prefs.object(forKey: "shortcut.action.oldMoney"))
        XCTAssertTrue(store.reset())
        XCTAssertEqual(store.chord(.infiniteMoney), HotkeyChord.defaultShortcut(index: 2))
        prefs.set(7, forKey: "sample.shortcut.layoutVersion")
        prefs.set(old.payload, forKey: "sample.shortcut.oldHealth")
        store = open()
        XCTAssertFalse(store.canEdit)
        XCTAssertNotNil(prefs.object(forKey: "sample.shortcut.oldHealth"))
        XCTAssertFalse(store.reset())
        // Even an in-process caller that bypasses workbench validation may
        // not mistake the version record for an alias to remove.
        prefs.set(5, forKey: "sample.shortcut.layoutVersion")
        var colliding = TrainerShortcutStore(orderedActions: actions, defaultLayout: physical, lockedActions: fixed,
            moduleID: "sample", defaults: prefs, storageVersion: 6, actionPrefix: "shortcut.",
            aliases: ["layoutVersion": .infiniteHealth], retired: [])
        XCTAssertFalse(colliding.canEdit)
        XCTAssertFalse(colliding.reset())
        XCTAssertEqual(prefs.object(forKey: "sample.shortcut.layoutVersion") as? Int, 5)
    }

    func testReleasedDaveAliasMigratesAtTheSameVersionOnlyWhenOwned() {
        enum DaveAction: String, CaseIterable, Hashable { case infiniteItems, autoHarpoon, disableAll }
        let defaults = ShortcutMemoryDefaults()
        let fixed = [DaveAction.disableAll: TrainerHotkeyLayout.disableAllChord]
        let layout = TrainerHotkeyLayout.explicitLayout(slots: [.infiniteItems, nil, .autoHarpoon, .disableAll], dedicated: fixed)
        let prefix = "dave_the_diver.shortcut.", version = prefix + "layoutVersion"
        let legacy = prefix + "infiniteBattery", canonical = prefix + "infiniteItems"
        let old = HotkeyChord(keyCode: 5, modifiers: 0, keyLabel: "G")
        let preferred = HotkeyChord(keyCode: 4, modifiers: 0, keyLabel: "H")
        // v0.6.1 already wrote layoutVersion=1 and can leave only the battery key.
        defaults.set(1, forKey: version)
        defaults.set(old.payload, forKey: legacy)
        func open(_ storageVersion: Int = 1, allowed: Bool = true, storageAllowed: Bool = true) -> TrainerShortcutStore<DaveAction> {
            TrainerShortcutStore(orderedActions: DaveAction.allCases, defaultLayout: layout, lockedActions: fixed,
                moduleID: "dave_the_diver", defaults: defaults, storageVersion: storageVersion,
                actionPrefix: "shortcut.", aliases: ["infiniteBattery": .infiniteItems], retired: [],
                storageAllowed: storageAllowed, allowPersistence: allowed)
        }
        for allow in [false, true] {
            let protected = open(2, allowed: allow, storageAllowed: false)
            XCTAssertFalse(protected.canEdit)
            XCTAssertNotEqual(protected.chord(.infiniteItems), old)
            XCTAssertEqual(defaults.integer(forKey: version), 1)
            XCTAssertEqual(defaults.object(forKey: legacy).flatMap { HotkeyChord(payload: $0) }, old)
            XCTAssertNil(defaults.object(forKey: canonical))
        }
        var trial = open(2, allowed: false)
        XCTAssertEqual(trial.chord(.infiniteItems), old)
        XCTAssertFalse(trial.canEdit)
        XCTAssertEqual(trial.set(.infiniteItems, chord: preferred), .storageUnavailable)
        XCTAssertFalse(trial.reset())
        XCTAssertEqual(defaults.integer(forKey: version), 1)
        XCTAssertEqual(defaults.object(forKey: legacy).flatMap { HotkeyChord(payload: $0) }, old)
        XCTAssertNil(defaults.object(forKey: canonical))
        // Returning to the existing accepted release performs its own real in-place alias migration.
        XCTAssertEqual(open().chord(.infiniteItems), old)
        XCTAssertEqual(defaults.integer(forKey: version), 1)
        XCTAssertNil(defaults.object(forKey: legacy))
        XCTAssertEqual(defaults.object(forKey: canonical).flatMap { HotkeyChord(payload: $0) }, old)
        defaults.set(preferred.payload, forKey: canonical)
        defaults.set(old.payload, forKey: legacy)
        XCTAssertEqual(open().chord(.infiniteItems), preferred)
        XCTAssertNil(defaults.object(forKey: legacy))
        XCTAssertEqual(open().chord(.infiniteItems), preferred)

        // An accepted newer layout commits; the older pack cannot touch it.
        XCTAssertEqual(open(2).chord(.infiniteItems), preferred)
        XCTAssertEqual(defaults.integer(forKey: version), 2)
        defaults.set(old.payload, forKey: legacy)
        XCTAssertFalse(open().canEdit)
        XCTAssertEqual(defaults.object(forKey: legacy).flatMap { HotkeyChord(payload: $0) }, old)
        XCTAssertEqual(defaults.object(forKey: canonical).flatMap { HotkeyChord(payload: $0) }, preferred)
        XCTAssertEqual(defaults.integer(forKey: version), 2)

        // A workbench without an explicit layout also cannot initialize
        // version one or clean up an unversioned binding while on trial.
        let unversioned = ShortcutMemoryDefaults()
        unversioned.set(old.payload, forKey: canonical)
        func inferred(allowPersistence: Bool, storageAllowed: Bool = true) -> TrainerShortcutStore<DaveAction> {
            TrainerShortcutStore(orderedActions: DaveAction.allCases, defaultLayout: layout, lockedActions: fixed,
                storage: TrainerShortcutStorage(moduleID: "dave_the_diver", defaults: unversioned,
                                                storageAllowed: storageAllowed, allowPersistence: allowPersistence))
        }
        for allow in [false, true] {
            let protected = inferred(allowPersistence: allow, storageAllowed: false)
            XCTAssertFalse(protected.canEdit)
            XCTAssertNotEqual(protected.chord(.infiniteItems), old)
            XCTAssertNil(unversioned.object(forKey: version))
            XCTAssertEqual(unversioned.object(forKey: canonical).flatMap { HotkeyChord(payload: $0) }, old)
        }
        XCTAssertEqual(inferred(allowPersistence: false).chord(.infiniteItems), old)
        XCTAssertFalse(inferred(allowPersistence: false).canEdit)
        XCTAssertNil(unversioned.object(forKey: version))
        XCTAssertEqual(unversioned.object(forKey: canonical).flatMap { HotkeyChord(payload: $0) }, old)
        XCTAssertTrue(inferred(allowPersistence: true).canEdit)
        XCTAssertEqual(unversioned.integer(forKey: version), 1)
    }

    func testAnAliasNeverTakesTheChordOfALaterAction() {
        enum DaveAction: String, CaseIterable, Hashable { case infiniteItems, autoHarpoon, disableAll }
        let fixed = [DaveAction.disableAll: TrainerHotkeyLayout.disableAllChord]
        let layout = TrainerHotkeyLayout.explicitLayout(slots: [.infiniteItems, nil, .autoHarpoon, .disableAll], dedicated: fixed)
        let aliases = ["infiniteBattery": DaveAction.infiniteItems]
        let prefix = "dave_the_diver.shortcut.", legacy = prefix + "infiniteBattery"
        let used = HotkeyChord(keyCode: 5, modifiers: 0, keyLabel: "G")
        let other = HotkeyChord(keyCode: 4, modifiers: 0, keyLabel: "H")
        func stored(_ key: String, in defaults: ShortcutMemoryDefaults) -> HotkeyChord? {
            defaults.object(forKey: key).flatMap { HotkeyChord(payload: $0) }
        }
        func open(_ defaults: ShortcutMemoryDefaults, version: Int) -> TrainerShortcutStore<DaveAction> {
            TrainerShortcutStore(orderedActions: DaveAction.allCases, defaultLayout: layout, lockedActions: fixed,
                moduleID: "dave_the_diver", defaults: defaults, storageVersion: version,
                actionPrefix: "shortcut.", aliases: aliases, retired: [])
        }
        // The alias belongs to an earlier action than the one that uses its chord,
        // both at the released version and while the version changes.
        for version in [1, 2] {
            let defaults = ShortcutMemoryDefaults()
            defaults.set(1, forKey: prefix + "layoutVersion")
            defaults.set(used.payload, forKey: legacy)
            defaults.set(used.payload, forKey: prefix + "autoHarpoon")
            for _ in 0..<2 {
                let store = open(defaults, version: version)
                XCTAssertEqual(store.chord(.autoHarpoon), used)
                XCTAssertEqual(store.chord(.infiniteItems), layout[.infiniteItems])
                XCTAssertEqual(stored(prefix + "autoHarpoon", in: defaults), used)
                XCTAssertEqual(stored(legacy, in: defaults), used)
            }
            // Once the chord is free, the next start imports it.
            var store = open(defaults, version: version)
            XCTAssertEqual(store.set(.autoHarpoon, chord: other), .applied)
            XCTAssertEqual(stored(legacy, in: defaults), used)
            store = open(defaults, version: version)
            XCTAssertEqual(store.chord(.infiniteItems), used)
            XCTAssertEqual(store.chord(.autoHarpoon), other)
            XCTAssertNil(defaults.object(forKey: legacy))
        }

        // A reset is final. The old name does not come back at the next start.
        let defaults = ShortcutMemoryDefaults()
        defaults.set(1, forKey: prefix + "layoutVersion")
        defaults.set(used.payload, forKey: legacy)
        defaults.set(used.payload, forKey: prefix + "autoHarpoon")
        var store = open(defaults, version: 1)
        XCTAssertTrue(store.reset())
        XCTAssertNil(defaults.object(forKey: legacy))
        XCTAssertEqual(open(defaults, version: 1).chord(.infiniteItems), layout[.infiniteItems])

        // A complete profile replaces the local layout, including a dormant
        // alias that the preceding layout could not use. A patch still merges.
        let historical = layout[.infiniteItems]!
        let profiles: [([String: Any], Bool)] = [
            (["_layoutVersion": 1], true),
            (["_layoutVersion": 1, "autoHarpoon": other.payload], true),
            (["infiniteBattery": historical.payload, "autoHarpoon": other.payload], true),
            (["autoHarpoon": other.payload], false),
        ]
        for (profile, complete) in profiles {
            let local = ShortcutMemoryDefaults()
            local.set(1, forKey: prefix + "layoutVersion")
            local.set(used.payload, forKey: legacy)
            local.set(used.payload, forKey: prefix + "autoHarpoon")
            var active = open(local, version: 1)
            XCTAssertEqual(stored(legacy, in: local), used)
            XCTAssertEqual(active.applyProfile(profile, legacyDefaultTables: [["infiniteBattery": historical]],
                completeLegacyLayouts: [["infiniteBattery", "autoHarpoon"]], legacyActionAliases: aliases), .applied)
            XCTAssertEqual(active.chord(.infiniteItems), historical)
            XCTAssertEqual(active.chord(.autoHarpoon), profile["autoHarpoon"] == nil ? layout[.autoHarpoon]! : other)
            XCTAssertEqual(stored(legacy, in: local), complete ? nil : used)
            let reopened = open(local, version: 1)
            XCTAssertEqual(reopened.chord(.autoHarpoon), active.chord(.autoHarpoon))
            XCTAssertEqual(reopened.chord(.infiniteItems), complete ? historical : used)
        }

        // Profiles follow the same order, with and without a layout version.
        for values in [["_layoutVersion": 1], [:]] as [[String: Any]] {
            var profile = values
            profile["infiniteBattery"] = used.payload
            profile["autoHarpoon"] = used.payload
            store = open(ShortcutMemoryDefaults(), version: 1)
            XCTAssertEqual(store.applyProfile(profile, legacyActionAliases: aliases), .applied)
            XCTAssertEqual(store.chord(.autoHarpoon), used)
            XCTAssertEqual(store.chord(.infiniteItems), layout[.infiniteItems])
        }
    }

    func testValidCatalogResolvesAliasesAndKeepsOrder() throws {
        let valid = try TrainerCheatCatalog.validated(definitions: [
            TrainerCheatDefinition(
                id: "alpha",
                kind: .toggle,
                label: .key("host.alpha"),
                icon: .bolt,
                action: TrainerCheatActionSpec(command: "set_feature", valueParam: "value"),
                shortcutID: "alpha",
                aliases: ["oldAlpha"]
            ),
            TrainerCheatDefinition(id: "speed", kind: .value, label: .key("host.speed"), icon: .bolt,
                                   action: TrainerCheatActionSpec(command: "set_value", valueParam: "value")),
            TrainerCheatDefinition(id: "healthLock", kind: .lock, label: .key("host.health"), icon: .bolt,
                                   action: TrainerCheatActionSpec(command: "set_lock", valueParam: "locked")),
            TrainerCheatDefinition(id: "disable", kind: .oneShot, label: .key("host.disable"), icon: .bolt,
                                   action: TrainerCheatActionSpec(command: "disable_all")),
        ], retiredIDs: ["oldRetired"])
        XCTAssertTrue(valid.resolveID("oldAlpha") == "alpha", "alias did not resolve")
        XCTAssertTrue(valid.resolveShortcutID("oldAlpha") == "alpha", "shortcut alias did not resolve")
        XCTAssertTrue(valid.definitions.map(\.id) == ["alpha", "speed", "healthLock", "disable"], "catalog order changed")
        XCTAssertTrue(valid.definitions(ofKind: .toggle).map(\.id) == ["alpha"], "toggle filtering changed")
        XCTAssertTrue(valid.definition(id: "oldAlpha")?.id == "alpha", "alias definition lookup did not resolve")
        XCTAssertTrue(valid.resolveID("oldRetired") == nil && valid.resolveShortcutID("oldRetired") == nil,
              "retired identity resolved as active")
        XCTAssertTrue(valid.legacyAliasMap() == ["oldAlpha": "alpha"], "legacy mappings include unknown IDs")
        XCTAssertTrue(TrainerCheatKind(rawValue: "invalid") == nil && TrainerCheatKind.oneShot.rawValue == "one_shot",
              "wire kind acceptance changed")
    }

    func testCatalogReportsInvalidDeclarations() {
        let invalidDefs = [
            TrainerCheatDefinition(
                id: "",
                kind: .toggle,
                label: .key(""),
                icon: .bolt,
                action: TrainerCheatActionSpec(command: " "),
                shortcutID: "",
                aliases: ["dupAlias", "dupAlias", "collision", "oldRetired"]
            ),
            TrainerCheatDefinition(
                id: "collision",
                kind: .value,
                label: .key("host.value"),
                icon: .bolt,
                action: TrainerCheatActionSpec(command: "set_value"),
                shortcutID: "sameShortcut",
                aliases: ["sharedAlias"]
            ),
            TrainerCheatDefinition(
                id: "collision",
                kind: .lock,
                label: .key(" "),
                icon: .bolt,
                action: TrainerCheatActionSpec(command: "lock_vital"),
                shortcutID: "sameShortcut",
                aliases: ["sharedAlias"]
            ),
        ]
        let issues = TrainerCheatCatalog.validationErrors(definitions: invalidDefs, retiredIDs: ["oldRetired"])
        XCTAssertTrue(issues.contains(.emptyID), "missing emptyID issue")
        XCTAssertTrue(issues.contains(.emptyCommand("")) && issues.contains(.emptyShortcutID("")), "missing command/shortcut validation")
        XCTAssertTrue(issues.contains(.emptyLabel("")), "missing empty label issue")
        XCTAssertTrue(issues.contains(.emptyLabel("collision")), "missing whitespace-only label issue")
        XCTAssertTrue(issues.contains(.duplicateID("collision")), "missing duplicateID issue")
        XCTAssertTrue(issues.contains(.duplicateShortcutID("sameShortcut")), "missing duplicateShortcutID issue")
        XCTAssertTrue(issues.contains(.aliasCollidesWithCanonicalID("collision")), "missing canonical alias collision")
        XCTAssertTrue(issues.contains(.retiredIDCollision("oldRetired")), "missing retired collision")
        XCTAssertTrue(issues.contains(.duplicateAlias("sharedAlias")), "missing duplicate alias issue")
    }

    func testProfileResolvesAliasesWithoutOverridingCanonicalKey() {
        let defaults = ShortcutMemoryDefaults()
        let defaultLayout: [TestAction: HotkeyChord] = [
            .infiniteHealth: HotkeyChord(keyCode: 18, modifiers: HotkeyChord.controlModifier | HotkeyChord.optionModifier, keyLabel: "1"),
            .infiniteMoney: HotkeyChord(keyCode: 19, modifiers: HotkeyChord.controlModifier | HotkeyChord.optionModifier, keyLabel: "2"),
            .disableAll: TrainerHotkeyLayout.disableAllChord,
        ]
        var store = TrainerShortcutStore(
            orderedActions: [.infiniteHealth, .infiniteMoney, .disableAll],
            defaultLayout: defaultLayout,
            lockedActions: [.disableAll: TrainerHotkeyLayout.disableAllChord],
            storage: TrainerShortcutStorage(moduleID: "testmod", defaults: defaults)
        )
        let custom1 = HotkeyChord(keyCode: 99, modifiers: HotkeyChord.controlModifier | HotkeyChord.optionModifier, keyLabel: "F3")
        let custom2 = HotkeyChord(keyCode: 98, modifiers: HotkeyChord.controlModifier | HotkeyChord.optionModifier, keyLabel: "F5")
        let result = store.applyProfile(
            ["_layoutVersion": 1, "fullHealth": custom1.payload, "moneyNoDecrease": custom2.payload],
            legacyActionAliases: ["fullHealth": .infiniteHealth, "moneyNoDecrease": .infiniteMoney]
        )
        XCTAssertTrue(result == .applied, "valid legacy alias profile failed to apply")
        XCTAssertTrue(store.chord(.infiniteHealth) == custom1, "legacy shortcut alias did not apply")
        XCTAssertTrue(store.chord(.infiniteMoney) == custom2, "second legacy shortcut alias did not apply")
        let custom3 = HotkeyChord(keyCode: 97, modifiers: HotkeyChord.controlModifier | HotkeyChord.optionModifier, keyLabel: "F6")
        _ = store.applyProfile(
            ["_layoutVersion": 1, "moneyNoDecrease": custom2.payload, "infiniteMoney": custom3.payload],
            legacyActionAliases: ["fullHealth": .infiniteHealth, "moneyNoDecrease": .infiniteMoney]
        )
        XCTAssertTrue(store.chord(.infiniteMoney) == custom3, "canonical key did not beat legacy alias on profile import")
        XCTAssertTrue(store.applyProfile(["_layoutVersion": 99]) == .unsupportedLayoutVersion(99), "unsupported layout accepted")
    }

    func testDefaultChordBanksAreUniqueAndBounded() {
        XCTAssertTrue(HotkeyChord.defaultShortcut(index: 9)?.displayText == "⌃⌥0")
        XCTAssertTrue(HotkeyChord.defaultShortcut(index: 10)?.displayText == "⌃⌥Q")
        XCTAssertTrue(HotkeyChord.defaultShortcut(index: 35)?.displayText == "⌃⌥M")
        XCTAssertTrue(HotkeyChord.defaultShortcut(index: 36)?.displayText == "⌃⌥⇧1")
        XCTAssertTrue(HotkeyChord.defaultShortcut(index: 72)?.displayText == "⌃⌥⌘1")
        XCTAssertTrue(HotkeyChord.defaultShortcut(index: 108)?.displayText == "⌃⌥⇧⌘1")
        XCTAssertTrue(HotkeyChord.defaultShortcut(index: HotkeyChord.defaultShortcutCapacity - 1)?.displayText == "⌃⌥⇧⌘M")
        XCTAssertTrue(HotkeyChord.defaultShortcut(index: HotkeyChord.defaultShortcutCapacity) == nil)
        let generatedDefaults = (0..<HotkeyChord.defaultShortcutCapacity).compactMap(HotkeyChord.defaultShortcut(index:))
        XCTAssertTrue(Set(generatedDefaults.map { "\($0.keyCode):\($0.modifiers)" }).count == HotkeyChord.defaultShortcutCapacity)
    }

    func testProfileBooleanFieldsCannotClaimAnUnmodifiedKey() throws {
        enum Action: String, CaseIterable { case badKey, badMask, a, s }
        let layout = TrainerHotkeyLayout.defaultLayout(orderedActions: Action.allCases, dedicated: [:])
        let defaults = ShortcutMemoryDefaults()
        func open() -> TrainerShortcutStore<Action> {
            TrainerShortcutStore(orderedActions: Action.allCases, defaultLayout: layout, lockedActions: [:],
                                 storage: TrainerShortcutStorage(moduleID: "sample", defaults: defaults))
        }
        let data = Data(#"""
        {"result":{"shortcuts":{
            "badKey":{"keyCode":true,"modifiers":0,"keyLabel":"X"},
            "badMask":{"keyCode":8,"modifiers":false,"keyLabel":"C"},
            "a":{"keyCode":0,"modifiers":0,"keyLabel":"A"},
            "s":{"keyCode":1,"modifiers":0,"keyLabel":"S"}
        }}}
        """#.utf8)
        let shortcuts = try XCTUnwrap(TrainerJSON.receipt(with: data)?.object("result")?["shortcuts"] as? [String: Any])
        var store = open()
        XCTAssertEqual(store.applyProfile(shortcuts), .applied)
        for current in [store, open()] {
            XCTAssertEqual(current.chord(.badKey), layout[.badKey])
            XCTAssertEqual(current.chord(.badMask), layout[.badMask])
            XCTAssertEqual(current.chord(.a), HotkeyChord(keyCode: 0, modifiers: 0, keyLabel: "A"))
            XCTAssertEqual(current.chord(.s), HotkeyChord(keyCode: 1, modifiers: 0, keyLabel: "S"))
        }
    }

    func testShortcutOverridesAndLayoutVersionIsolation() {
        enum SampleShortcutAction: String, CaseIterable, Hashable {
            case alpha, beta, disableAll
        }

        let sampleDefaultsLayout = TrainerHotkeyLayout.defaultLayout(
            orderedActions: SampleShortcutAction.allCases,
            dedicated: [.disableAll: TrainerHotkeyLayout.disableAllChord]
        )
        let samplePrefs = ShortcutMemoryDefaults()
        var sampleStore = TrainerShortcutStore<SampleShortcutAction>(
            orderedActions: SampleShortcutAction.allCases,
            defaultLayout: sampleDefaultsLayout,
            lockedActions: [.disableAll: TrainerHotkeyLayout.disableAllChord],
            storage: TrainerShortcutStorage(
                moduleID: "sample",
                defaults: samplePrefs
            )
        )
        let custom = HotkeyChord(keyCode: 8, modifiers: HotkeyChord.commandModifier, keyLabel: "C")
        XCTAssertTrue(sampleStore.set(.alpha, chord: custom) == .applied)
        XCTAssertTrue(samplePrefs.object(forKey: "sample.shortcut.alpha") != nil)
        XCTAssertTrue(sampleStore.set(.beta, chord: custom) == .conflict(.alpha))
        XCTAssertTrue(sampleStore.set(.alpha, chord: sampleDefaultsLayout[.alpha]!) == .applied)
        XCTAssertTrue(samplePrefs.object(forKey: "sample.shortcut.alpha") == nil, "setting default chord should elide override")
        XCTAssertTrue(sampleStore.set(.beta, chord: TrainerHotkeyLayout.disableAllChord) == .conflict(.disableAll),
                     "locked disable-all chord must remain reserved")
        XCTAssertTrue(sampleStore.chord(.disableAll) == TrainerHotkeyLayout.disableAllChord)

        // A present malformed Profile marker is not an unversioned legacy layout.
        let alternate = HotkeyChord(keyCode: 11, modifiers: HotkeyChord.commandModifier, keyLabel: "B")
        XCTAssertTrue(sampleStore.set(.alpha, chord: custom) == .applied)
        for marker: Any in [NSNull(), NSNumber(value: true), NSNumber(value: 0), NSNumber(value: 1.5), "1"] {
            XCTAssertTrue(sampleStore.applyProfile(["_layoutVersion": marker, "beta": alternate.payload]) != .applied,
                         "an unreadable Profile marker imported shortcuts")
            XCTAssertTrue(sampleStore.chord(.alpha) == custom)
            XCTAssertTrue(samplePrefs.object(forKey: "sample.shortcut.beta") == nil)
        }
        XCTAssertTrue(sampleStore.applyProfile(["_layoutVersion": 2, "beta": alternate.payload]) == .unsupportedLayoutVersion(2))
        XCTAssertTrue(sampleStore.chord(.alpha) == custom)
        XCTAssertTrue(sampleStore.applyProfile(["beta": alternate.payload]) == .applied)
        XCTAssertTrue(sampleStore.chord(.alpha) == custom && sampleStore.chord(.beta) == alternate)

        // Only a non-negative integer is a layout version; absent reads as 0.
        // Two module namespaces can share the same defaults without sharing permissions.
        let gatedPrefs = samplePrefs
        XCTAssertTrue(samplePrefs.integer(forKey: "sample.shortcut.layoutVersion") == 1)
        let gatedVersionKey = "gated.shortcut.layoutVersion"
        XCTAssertTrue(TrainerHotkeyLayout.storedLayoutVersion(in: gatedPrefs, forKey: gatedVersionKey) == 0)
        let versionCases: [(Any, Int?)] = [
            (NSNumber(value: 2), 2), (NSNumber(value: true), nil), (NSNumber(value: 1.5), nil),
            (NSNumber(value: -1), nil), ("3" as NSString, nil),
        ]
        for (value, expected) in versionCases {
            gatedPrefs.set(value, forKey: gatedVersionKey)
            XCTAssertTrue(TrainerHotkeyLayout.storedLayoutVersion(in: gatedPrefs, forKey: gatedVersionKey) == expected, "\(value)")
        }

        // The default policy protects both startup cleanup and subsequent edits.
        func openGatedStore() -> TrainerShortcutStore<SampleShortcutAction> {
            TrainerShortcutStore(
                orderedActions: SampleShortcutAction.allCases,
                defaultLayout: sampleDefaultsLayout,
                lockedActions: [.disableAll: TrainerHotkeyLayout.disableAllChord],
                storage: TrainerShortcutStorage(moduleID: "gated", defaults: gatedPrefs)
            )
        }
        let bindingKey = "gated.shortcut.alpha"
        let lockedKey = "gated.shortcut.disableAll"
        gatedPrefs.set(alternate.payload, forKey: bindingKey)
        gatedPrefs.set(custom.payload, forKey: lockedKey)
        func layoutBytes() -> Data {
            // Binary plist dictionary ordering varies on Linux. Compare every key,
            // value and marker type in a deterministic order.
            let bindings = [bindingKey, lockedKey].map { key -> [[Any]] in
                let payload = gatedPrefs.object(forKey: key) as! [String: Any]
                return payload.keys.sorted().map { [$0, payload[$0]!] }
            }
            let values: [Any] = [gatedPrefs.object(forKey: gatedVersionKey)!, bindings]
            return try! PropertyListSerialization.data(fromPropertyList: values, format: .binary, options: 0)
        }
        for marker: Any in [true, false, 0.5, 1.0, "1", -1, 2] {
            gatedPrefs.set(marker, forKey: gatedVersionKey)
            let original = layoutBytes()
            var store = openGatedStore()
            XCTAssertTrue(!store.canEdit && store.chord(.alpha) == sampleDefaultsLayout[.alpha]!,
                         "unsupported or unreadable shortcut layout became editable")
            XCTAssertTrue(store.set(.alpha, chord: custom) == .storageUnavailable)
            XCTAssertTrue(!store.reset())
            XCTAssertTrue(store.applyProfile(sampleStore.payload()) == .storageUnavailable)
            XCTAssertTrue(store.chord(.alpha) == sampleDefaultsLayout[.alpha]!)
            XCTAssertTrue(layoutBytes() == original, "unreadable layout changed")
            XCTAssertTrue(sampleStore.canEdit && sampleStore.chord(.alpha) == custom)
        }

        gatedPrefs.removeObject(forKey: gatedVersionKey)
        var migrated = openGatedStore()
        XCTAssertTrue(migrated.canEdit && migrated.chord(.alpha) == alternate)
        XCTAssertTrue(gatedPrefs.integer(forKey: gatedVersionKey) == 1)
        XCTAssertTrue(gatedPrefs.object(forKey: lockedKey) == nil)
        XCTAssertTrue(openGatedStore().chord(.alpha) == alternate)
        gatedPrefs.set(2, forKey: gatedVersionKey)
        XCTAssertTrue(!migrated.reset(), "the store cached permission across a version change")
        XCTAssertTrue(HotkeyChord(payload: gatedPrefs.object(forKey: bindingKey)!) == alternate)
    }
}
