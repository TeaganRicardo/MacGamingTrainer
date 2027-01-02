import Foundation
import XCTest
@testable import TrainerCore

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

    @MainActor
    func testWorkbenchSearchFindsLocalizedActionButtonsWithinTheirRows() throws {
        let data = Data("""
        {
          "workbenchVersion":1,"session":{"refresh":{"command":"refresh"}},
          "sections":[{"id":"tools","title":"tools","icon":"controls","groups":[{"kind":"rows","rows":[
            {"kind":"action","id":"first","title":"garden","button":"fixture.grow","icon":"sprout",
             "action":{"command":"first"},"searchTerms":["fixture.plants"]},
            {"kind":"action","id":"second","title":"field","button":"fixture.grow","icon":"sprout",
             "action":{"command":"second"}}
          ]}]}]
        }
        """.utf8)
        let workbench = try JSONDecoder().decode(GamePackWorkbench.self, from: data)
        let index = TrainerPackSearchIndex()
        let defaults = try XCTUnwrap(UserDefaults(suiteName: UUID().uuidString))
        let names = TrainerLocalizationStore(defaults: defaults)
        XCTAssertTrue(names.registerModulePresentation(prefix: "fixture.") { key, _, language in
            if key == "fixture.plants" { return language == .en ? "Plants" : "植物" }
            return language == .en ? "Mature Now" : "立即催熟"
        })
        func matches(_ query: String) -> [String] {
            TrainerPackSearchEntry.matches(query, workbench: workbench, index: index) { key in
                TrainerPresentationLanguage.allCases.map { names.string(key, language: $0) }
            }.map(\.id)
        }
        XCTAssertEqual(matches("Mature Now"), ["first", "second"])
        XCTAssertEqual(matches("立即催熟"), ["first", "second"])
        XCTAssertEqual(matches("植物 mature"), ["first"])
        XCTAssertEqual(matches("field 催熟"), ["second"])
        XCTAssertEqual(matches("立即催熟field"), ["second"], "a phrase without spaces joins the button and its title")
        XCTAssertTrue(matches("garden field").isEmpty)
        names.unregisterModulePresentation(prefix: "fixture.")
        XCTAssertTrue(matches("mature").isEmpty)
        XCTAssertTrue(names.registerModulePresentation(prefix: "fixture.") { _, _, language in
            language == .en ? "Harvest" : "收获"
        })
        XCTAssertTrue(matches("mature").isEmpty)
        XCTAssertEqual(matches("harvest 收获"), ["first", "second"])
    }

    func testWorkbenchSearchRanksTitlesAndIdentifiesEditorFields() throws {
        let data = Data("""
        {"workbenchVersion":1,"session":{"refresh":{"command":"refresh"}},
         "sections":[{"id":"progression","title":"Progression","icon":"controls","groups":[
          {"kind":"rows","rows":[{"kind":"toggle","id":"other","title":"Other","help":"Level",
            "icon":"shield","action":{"command":"other","valueParam":"value"}}]},
          {"kind":"editor","editor":{"id":"characters","title":"Characters","icon":"person",
            "inputs":[{"kind":"choice","id":"character","title":"Character","param":"character"},
                      {"kind":"number","id":"level","title":"Level","param":"level","count":{"minimum":1,"maximum":10}}],
            "actions":[{"id":"applyLevel","button":"Apply","subject":"character","inputIDs":["character","level"],
                        "changes":["level"],"action":{"command":"set_level"}}],
            "layout":{"rows":[["character"],["level","applyLevel"]]}}}
         ]}]}
        """.utf8)
        let workbench = try JSONDecoder().decode(GamePackWorkbench.self, from: data)
        let level = TrainerPackSearchEntry.matches("Level", workbench: workbench) { [$0] }
        XCTAssertEqual(level.map(\.id), ["level", "applyLevel", "other"])
        let action = try XCTUnwrap(level.first { $0.id == "applyLevel" })
        XCTAssertEqual(action.qualifiers, ["Level"])
        XCTAssertEqual(action.context, ["Progression", "Characters"])
        XCTAssertEqual(action.targetID, "applyLevel")
        XCTAssertEqual(action.fallbackID, "characters")
        let contextual = TrainerPackSearchEntry.matches("characters level", workbench: workbench) { [$0] }
        XCTAssertEqual(contextual.map(\.id), ["level", "applyLevel"])
    }

    func testCollapsedCardsContinueTheCardsBeforeThem() throws {
        func groups(_ json: String) throws -> [GamePackWorkbench.Group] {
            try JSONDecoder().decode(GamePackWorkbench.self, from: Data("""
            {"workbenchVersion":1,"session":{"refresh":{"command":"refresh"}},
             "sections":[{"id":"values","title":"Values","icon":"controls","groups":[\(json)]}]}
            """.utf8)).sections[0].groups
        }
        func cards(_ ids: [String], _ rest: String = "") -> String {
            let metrics = ids.map { #"{"id":"\#($0)","title":"\#($0)","icon":"shield"}"# }.joined(separator: ",")
            return #"{"kind":"metrics","metrics":[\#(metrics)]\#(rest)}"#
        }
        func shape(_ groups: [GamePackWorkbench.Group]) -> [String] {
            groups.map {
                guard case .metrics(let metrics, let collapsed, let columns) = $0 else { return "other" }
                return metrics.map(\.id).joined() + (collapsed ? " collapsed " : " ") + "\(columns)"
            }
        }
        let rows = #"{"kind":"management"}"#
        XCTAssertEqual(shape(try groups(cards(["a", "b"], #","columns":5"#) + "," + cards(["c"], #","collapsed":true"#))), ["abc collapsed 5"])
        XCTAssertEqual(shape(try groups(cards(["a"], #","collapsed":true"#))), ["a collapsed 4"])
        XCTAssertEqual(shape(try groups([cards(["a"], #","columns":5"#), cards(["b"], #","collapsed":true"#),
                                        cards(["c"], #","collapsed":true,"columns":3"#)].joined(separator: ","))), ["abc collapsed 5"])
        XCTAssertEqual(shape(try groups([cards(["a"], #","collapsed":true"#), cards(["b"], #","collapsed":true"#)].joined(separator: ","))), ["ab collapsed 4"])
        XCTAssertEqual(shape(try groups(cards(["a"]) + "," + cards(["b"]))), ["a 4", "b 4"])
        XCTAssertEqual(shape(try groups([cards(["a"]), rows, cards(["b"], #","collapsed":true"#)].joined(separator: ","))),
                       ["a 4", "other", "b collapsed 4"])
        // Nothing invalid may disappear into a valid group.
        XCTAssertEqual(shape(try groups(cards(["a"]) + "," + cards(["b"], #","collapsed":true,"columns":0"#))), ["a 4", "b collapsed 0"])
        XCTAssertEqual(shape(try groups(cards(["a"]) + "," + cards([], #","collapsed":true"#))), ["a 4", " collapsed 4"])
        XCTAssertEqual(shape(try groups([cards(["a"]), cards(["b"], #","collapsed":true,"columns":0"#),
                                        cards(["c"], #","collapsed":true"#)].joined(separator: ","))), ["a 4", "b collapsed 0", "c collapsed 4"])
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
        let index = TrainerPackSearchIndex()
        var names = ["editor": "Items", "section": "库存"]
        var reads: [String: Int] = [:]
        func matches(_ query: String) -> [String] {
            TrainerPackSearchEntry.resources(query, workbench: workbench, index: index, catalog: { _ in catalog }) { key in
                reads[key, default: 0] += 1
                return [names[key]!]
            }.map(\.item.id)
        }
        XCTAssertEqual(matches(" "), ["cod", "tuna"])
        XCTAssertTrue(reads.isEmpty)
        XCTAssertEqual(matches("items 库存 鱼"), ["cod", "tuna"])
        XCTAssertEqual(reads, ["editor": 1, "section": 1])
        XCTAssertTrue(matches("items 库存").isEmpty, "the editor title must not enumerate its entire catalogue")
        names["editor"] = "Stock"
        XCTAssertEqual(matches("stock 鳕鱼"), ["cod"])
        XCTAssertTrue(matches("items").isEmpty)
    }

    func testResourceSearchSharesOnlyCurrentDirectoryTextWithItsLocalFilter() throws {
        func directory(_ first: String, code: Int, reverse: Bool = false) throws -> GamePackWorkbench.ResourceCatalog {
            let entries = [
                #"{"id":"a","group":"g","names":{"en":"\#(first)","zh-CN":"以太"},"params":{"code":\#(code)}}"#,
                #"{"id":"b","group":"g","names":{"en":"Salt","zh-CN":"盐"},"params":{"bound":true}}"#
            ]
            let items = (reverse ? Array(entries.reversed()) : entries).joined(separator: ",")
            return try JSONDecoder().decode(GamePackWorkbench.ResourceCatalog.self, from: Data("""
            {"groups":[{"id":"g","names":{"en":"Group","zh-CN":"分组"}}],"items":[\(items)]}
            """.utf8))
        }
        let index = TrainerPackSearchIndex()
        var catalog: GamePackWorkbench.ResourceCatalog? = try directory("Éther", code: 17)
        func matches(_ query: String, globally: Bool = false) -> [String] {
            index.items(matching: .init(catalog: query), editorID: "same", catalog: catalog) {
                globally ? ["Storage", "背包"] : []
            }.map(\.id)
        }
        XCTAssertEqual(matches(" \n\u{200B}"), ["a", "b"])
        XCTAssertTrue(matches(" \u{301}").isEmpty)
        XCTAssertEqual(matches("背包 STORAGE", globally: true), ["a", "b"])
        XCTAssertEqual(matches("E\u{301}ther 背包 17 以太", globally: true), ["a"])
        XCTAssertTrue(matches("ether 背包").isEmpty, "global aliases leaked into the editor")
        XCTAssertEqual(matches("TRUE 盐"), ["b"])
        XCTAssertTrue(matches("ether salt").isEmpty)

        catalog = try directory("Éther", code: 38)
        XCTAssertTrue(matches("17").isEmpty)
        XCTAssertEqual(matches("38 ether"), ["a"])
        catalog = try directory("Oil", code: 38, reverse: true)
        XCTAssertTrue(matches("ether").isEmpty)
        XCTAssertTrue(matches("17").isEmpty)
        XCTAssertEqual(matches("38 oil"), ["a"])
        XCTAssertEqual(matches("storage", globally: true), ["b", "a"])
        catalog = nil
        XCTAssertTrue(matches("oil").isEmpty)
        catalog = try directory("Éther", code: 45)
        XCTAssertEqual(matches("45 ETHER"), ["a"])
        XCTAssertTrue(matches("oil").isEmpty)
    }

    func testWorkbenchSearchKeepsUnicodeCharacterBoundaries() {
        let terms = ["👩‍👧", "👩", "가", "가", "鱼", "Fish"]
        func matches(_ query: String) -> [Int] {
            TrainerWorkbenchSearch.matches(query, entries: Array(terms.indices)) { [terms[$0]] }
        }
        XCTAssertEqual(matches("👩"), [1])
        XCTAssertEqual(matches("가"), [2, 3])
        XCTAssertEqual(matches("鱼"), [4])
        XCTAssertEqual(matches("FÍSH"), [5])
        XCTAssertTrue(matches("\u{301}").isEmpty)
        let aliases = ["\u{301}", "Items"]
        let query = TrainerWorkbenchSearch.Query(catalog: "\u{301}").excludingMatches(in: aliases)
        XCTAssertFalse(query.matches(.init(["fish"])), "a leading combining mark belongs to the separator")
        let prefix = TrainerWorkbenchSearch.Query(catalog: "\u{0600}").excludingMatches(in: ["Items"])
        XCTAssertFalse(prefix.matches(.init(["fish\u{0600}"])), "a final prepend character belongs to the separator")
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

        let presentation = TrainerWorkbenchSearchPresentation<Int>()
        var destinations: [Int] = []
        func show(_ query: String, visible: Bool = true) {
            presentation.queryChanged(query, pageVisible: visible)
            presentation.resultsChanged(.init(query: query, ids: genericMatches(query)))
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
        presentation.resultsChanged(.init(query: "ether", ids: [2, 1]))
        XCTAssertTrue(presentation.selectedID == 1, "dynamic aliases reset a surviving result")
        presentation.resultsChanged(.init(query: "ether", ids: [2]))
        XCTAssertTrue(presentation.selectedID == 2, "removed selection did not fall back to the first current result")
        presentation.resultsChanged(.init(query: "ether", ids: []))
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
        presentation.queryChanged("query", pageVisible: true)
        presentation.resultsChanged(.init(query: "query", ids: mixedResults.filter { available.contains($0) }))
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

    func testArrowsUseOnlyTheDisplayedQueryAndOrder() {
        let presentation = TrainerWorkbenchSearchPresentation<Int>()
        var requests = 0
        func current() -> [Int] {
            requests += 1
            return [5, 6]
        }
        presentation.queryChanged("one", pageVisible: true)
        presentation.resultsChanged(.init(query: "one", ids: [1, 2, 3]))
        presentation.moveSelection(by: 1, query: "one", pageVisible: true, results: current())
        XCTAssertEqual(presentation.selectedID, 2)
        presentation.resultsChanged(.init(query: "one", ids: [2, 4, 1]))
        presentation.moveSelection(by: 1, query: "one", pageVisible: true, results: current())
        XCTAssertEqual(presentation.selectedID, 4)
        XCTAssertEqual(requests, 0)

        // The next key can precede both onChange callbacks.
        presentation.moveSelection(by: 1, query: "two", pageVisible: true, results: current())
        XCTAssertEqual(requests, 1)
        XCTAssertEqual(presentation.selectedID, 6)
        presentation.resultsChanged(.init(query: "two", ids: []))
        XCTAssertFalse(presentation.moveSelection(by: 1, query: "two", pageVisible: true, results: current()))
        XCTAssertEqual(requests, 1)
        presentation.resultsPresented = false
        presentation.resultsChanged(.init(query: "two", ids: [1, 2]))
        XCTAssertNil(presentation.selectedID)
        presentation.moveSelection(by: -1, query: "two", pageVisible: true, results: current())
        XCTAssertEqual(requests, 2)
        XCTAssertEqual(presentation.selectedID, 6)
        presentation.pageVisibilityChanged(false)
        XCTAssertFalse(presentation.moveSelection(by: 1, query: "two", pageVisible: false, results: current()))
        XCTAssertEqual(requests, 2)
    }

    private enum TestAction: String, CaseIterable, Hashable {
        case infiniteHealth, infiniteMoney, disableAll
    }

    /// Actions in page order. "speed" stands for the game speed row.
    private func workbench(_ page: [String], _ declared: String = "") throws -> GamePackWorkbench {
        let rows = page.map { id in
            id == "speed"
                ? #"{"kind":"speed","id":"speed","title":"speed","icon":"timer","action":{"command":"speed","valueParam":"value"}}"#
                : #"{"kind":"action","id":"\#(id)","title":"\#(id)","button":"go","icon":"sprout","shortcut":true,"action":{"command":"go"}}"#
        }.joined(separator: ",")
        return try JSONDecoder().decode(GamePackWorkbench.self, from: Data("""
        {"workbenchVersion":1,"session":{"refresh":{"command":"refresh"},"disableAll":{"command":"off"}},\(declared)
         "sections":[{"id":"tools","title":"tools","icon":"controls","groups":[{"kind":"rows","rows":[\(rows)]}]}]}
        """.utf8))
    }

    private func shortcuts(_ page: [String], _ declared: String = "") throws -> TrainerPackShortcuts {
        TrainerPackShortcuts(try workbench(page, declared))
    }

    private func keys(_ pack: TrainerPackShortcuts) -> [String] {
        pack.entries.map { $0.action.rawValue + " " + pack.store.chord($0.action).displayText }
    }

    func testDefaultKeysFollowThePageAlone() throws {
        // A released pack's own order, with a gap, has no effect.
        let released = #""shortcuts":{"slots":["third",null,"first","disableAll","second","increaseGameSpeed","decreaseGameSpeed"],"storageVersion":4},"#
        let expected = ["first ⌃⌥1", "decreaseGameSpeed ⌃⌥−", "increaseGameSpeed ⌃⌥+", "second ⌃⌥2", "third ⌃⌥3", "disableAll ⌃⌥⌫"]
        for declared in ["", released] {
            XCTAssertEqual(keys(try shortcuts(["first", "speed", "second", "third"], declared)), expected)
        }
        for page in [["first", "new", "second", "third"], ["first", "third"], ["third", "first", "second"]] {
            let expected = page.enumerated().map { "\($1) ⌃⌥\($0 + 1)" } + ["disableAll ⌃⌥⌫"]
            XCTAssertEqual(keys(try shortcuts(page)), expected)
        }
    }

    func testAssigningAKeyInUseSwapsTheTwoControlsOnly() throws {
        let page = ["first", "speed", "second", "third"]
        let own = HotkeyChord(keyCode: 5, modifiers: 0, keyLabel: "G"), another = HotkeyChord(keyCode: 4, modifiers: 0, keyLabel: "H")
        func key(_ number: Int) -> HotkeyChord { HotkeyChord.controlOptionDigit(number)! }
        func expect(_ pack: TrainerPackShortcuts, _ expected: [String], custom: Set<String>, line: UInt = #line) {
            // In page order: first, slower, faster, second, third.
            let chords = pack.entries.map { pack.store.chord($0.action) }
            XCTAssertEqual(chords.map(\.displayText), expected + ["⌃⌥⌫"], line: line)
            XCTAssertEqual(Set(chords.map(TrainerHotkeyLayout.identity)).count, pack.entries.count, "two controls share a key", line: line)
            XCTAssertEqual(Set(pack.store.payload().keys), custom.union(["_layoutVersion"]), line: line)
        }
        func assign(_ id: String, _ chord: HotkeyChord, _ pack: inout TrainerPackShortcuts) -> TrainerShortcutSetResult<TrainerPackShortcut> {
            pack.store.set(.init(rawValue: id), chord: chord)
        }

        // Two defaults, and back.
        var pack = try shortcuts(page)
        XCTAssertEqual(assign("first", key(2), &pack), .applied)
        expect(pack, ["⌃⌥2", "⌃⌥−", "⌃⌥+", "⌃⌥1", "⌃⌥3"], custom: ["first", "second"])
        // A saved Profile holds both sides, so a reset or an App restart loses neither.
        let saved = pack.store.payload()
        pack.store.reset()
        expect(pack, ["⌃⌥1", "⌃⌥−", "⌃⌥+", "⌃⌥2", "⌃⌥3"], custom: [])
        for start in try [pack, shortcuts(page)] {
            pack = start
            XCTAssertEqual(pack.applyProfile(saved), .applied)
            expect(pack, ["⌃⌥2", "⌃⌥−", "⌃⌥+", "⌃⌥1", "⌃⌥3"], custom: ["first", "second"])
        }
        XCTAssertEqual(assign("first", key(1), &pack), .applied)
        expect(pack, ["⌃⌥1", "⌃⌥−", "⌃⌥+", "⌃⌥2", "⌃⌥3"], custom: [])

        // A free key, a key the player chose, and a speed key.
        XCTAssertEqual(assign("first", own, &pack), .applied)
        expect(pack, ["G", "⌃⌥−", "⌃⌥+", "⌃⌥2", "⌃⌥3"], custom: ["first"])
        XCTAssertEqual(assign("second", own, &pack), .applied)
        expect(pack, ["⌃⌥2", "⌃⌥−", "⌃⌥+", "G", "⌃⌥3"], custom: ["first", "second"])
        XCTAssertEqual(assign("third", TrainerHotkeyLayout.decreaseSpeedChord, &pack), .applied)
        expect(pack, ["⌃⌥2", "⌃⌥3", "⌃⌥+", "G", "⌃⌥−"], custom: ["first", "second", "third", "decreaseGameSpeed"])

        // The same keys under another keyboard's label, and the fixed keys, change nothing.
        let current = pack.store.chords, disableAll = TrainerPackShortcut(rawValue: "disableAll")
        let fixed = TrainerHotkeyLayout.disableAllChord
        XCTAssertEqual(assign("second", .init(keyCode: own.keyCode, modifiers: own.modifiers, keyLabel: "Г"), &pack), .applied)
        XCTAssertEqual(assign("second", .init(keyCode: fixed.keyCode, modifiers: fixed.modifiers, keyLabel: "?"), &pack), .conflict(disableAll))
        XCTAssertEqual(assign("disableAll", own, &pack), .conflict(disableAll))
        XCTAssertEqual(assign("disableAll", fixed, &pack), .applied)
        XCTAssertEqual(pack.store.chords, current)

        // A Profile gives the third control the first one's default.
        func displaced() throws -> TrainerPackShortcuts {
            var pack = try shortcuts(page)
            XCTAssertEqual(pack.applyProfile(["_layoutVersion": 1, "third": key(1).payload]), .applied)
            expect(pack, ["⌃⌥3", "⌃⌥−", "⌃⌥+", "⌃⌥2", "⌃⌥1"], custom: ["third"])
            return pack
        }
        pack = try displaced()
        XCTAssertEqual(assign("first", key(3), &pack), .applied)
        expect(pack, ["⌃⌥3", "⌃⌥−", "⌃⌥+", "⌃⌥2", "⌃⌥1"], custom: ["third"])
        XCTAssertEqual(assign("second", key(3), &pack), .applied)
        expect(pack, ["⌃⌥2", "⌃⌥−", "⌃⌥+", "⌃⌥3", "⌃⌥1"], custom: ["first", "second", "third"])
        // It takes the first free key, and its default once that is free. A reloaded layout behaves the same.
        pack = try displaced()
        XCTAssertEqual(assign("second", own, &pack), .applied)
        let draft = TrainerShortcutDraft(payload: pack.store.payload())
        for start in try [pack, shortcuts(page), displaced(), TrainerPackShortcuts(workbench(page), draft: draft)] {
            var loaded = start
            XCTAssertEqual(loaded.applyProfile(pack.store.payload()), .applied)
            expect(loaded, ["⌃⌥2", "⌃⌥−", "⌃⌥+", "G", "⌃⌥1"], custom: ["second", "third"])
            XCTAssertEqual(assign("third", another, &loaded), .applied)
            expect(loaded, ["⌃⌥1", "⌃⌥−", "⌃⌥+", "G", "H"], custom: ["second", "third"])
        }
    }

    func testAnotherVersionKeepsTheSessionKeysByName() throws {
        let own = HotkeyChord(keyCode: 5, modifiers: 0, keyLabel: "G"), another = HotkeyChord(keyCode: 4, modifiers: 0, keyLabel: "H")
        let declared = #""shortcuts":{"aliases":{"oldFirst":"first"},"retired":["gone"]},"#
        for (draft, expected) in [(["oldFirst": own], own), (["oldFirst": own, "first": another], another)] {
            var pack = try shortcuts(["second", "first"], declared)
            let payload = draft.mapValues(\.payload).merging(["gone": another.payload]) { value, _ in value } as [String: Any]
            XCTAssertEqual(pack.applyProfile(payload.merging(["_layoutVersion": 1]) { value, _ in value }), .applied)
            XCTAssertEqual(pack.store.chord(.init(rawValue: "first")), expected)
            XCTAssertEqual(pack.store.chord(.init(rawValue: "second")).displayText, "⌃⌥1")
            XCTAssertEqual(Set(pack.store.payload().keys), ["first", "_layoutVersion"])
        }

        // Two accepted updates rename the control. The second knows only the name before it.
        let first = TrainerShortcutDraft(payload: ["_layoutVersion": 1, "oldFirst": own.payload])
        let rejected = TrainerShortcutDraft(payload: first.payload), accepted = TrainerShortcutDraft(payload: first.payload)
        _ = TrainerPackShortcuts(try workbench(["second"]), draft: rejected)
        XCTAssertEqual(Set(first.payload.keys), ["oldFirst", "_layoutVersion"], "a rejected version changed the session's keys")
        _ = TrainerPackShortcuts(try workbench(["second", "first"], declared), draft: accepted)
        let last = TrainerPackShortcuts(try workbench(["second", "newFirst"], #""shortcuts":{"aliases":{"first":"newFirst"}},"#), draft: accepted)
        XCTAssertEqual(last.store.chord(.init(rawValue: "newFirst")), own)
        XCTAssertEqual(Set(accepted.payload.keys), ["newFirst", "_layoutVersion"])
    }

    func testAnAliasNeverTakesTheChordOfALaterAction() {
        enum Action: String, CaseIterable, Hashable { case items, harpoon, disableAll }
        let fixed = [Action.disableAll: TrainerHotkeyLayout.disableAllChord]
        let layout = TrainerHotkeyLayout.defaultLayout(orderedActions: Action.allCases, dedicated: fixed)
        let aliases = ["battery": Action.items]
        let used = HotkeyChord(keyCode: 5, modifiers: 0, keyLabel: "G")
        let other = HotkeyChord(keyCode: 4, modifiers: 0, keyLabel: "H")
        let own = HotkeyChord(keyCode: 3, modifiers: 0, keyLabel: "F")
        func open() -> TrainerShortcutStore<Action> {
            TrainerShortcutStore(orderedActions: Action.allCases, defaultLayout: layout, lockedActions: fixed)
        }

        // A complete Profile replaces the current layout. A patch merges.
        let historical = layout[.items]!
        let profiles: [([String: Any], Bool)] = [
            (["_layoutVersion": 1], true),
            (["_layoutVersion": 1, "harpoon": other.payload], true),
            (["battery": historical.payload, "harpoon": other.payload], true),
            (["harpoon": other.payload], false),
        ]
        for (profile, complete) in profiles {
            var active = open()
            XCTAssertEqual(active.applyProfile(["_layoutVersion": 1, "items": own.payload, "harpoon": used.payload]), .applied)
            XCTAssertEqual(active.applyProfile(profile, legacyDefaultTables: [["battery": historical]],
                completeLegacyLayouts: [["battery", "harpoon"]], legacyActionAliases: aliases), .applied)
            XCTAssertEqual(active.chord(.items), complete ? historical : own)
            XCTAssertEqual(active.chord(.harpoon), profile["harpoon"] == nil ? layout[.harpoon]! : other)
        }

        // The alias belongs to an earlier action than the one that uses its chord.
        for values in [["_layoutVersion": 1], [:]] as [[String: Any]] {
            var profile = values
            profile["battery"] = used.payload
            profile["harpoon"] = used.payload
            var store = open()
            XCTAssertEqual(store.applyProfile(profile, legacyActionAliases: aliases), .applied)
            XCTAssertEqual(store.chord(.harpoon), used)
            XCTAssertEqual(store.chord(.items), layout[.items])
        }
    }

    func testProfileResolvesAliasesWithoutOverridingCanonicalKey() {
        let defaultLayout: [TestAction: HotkeyChord] = [
            .infiniteHealth: HotkeyChord(keyCode: 18, modifiers: HotkeyChord.controlModifier | HotkeyChord.optionModifier, keyLabel: "1"),
            .infiniteMoney: HotkeyChord(keyCode: 19, modifiers: HotkeyChord.controlModifier | HotkeyChord.optionModifier, keyLabel: "2"),
            .disableAll: TrainerHotkeyLayout.disableAllChord,
        ]
        var store = TrainerShortcutStore(
            orderedActions: [.infiniteHealth, .infiniteMoney, .disableAll],
            defaultLayout: defaultLayout,
            lockedActions: [.disableAll: TrainerHotkeyLayout.disableAllChord]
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
        let data = Data(#"""
        {"result":{"shortcuts":{
            "badKey":{"keyCode":true,"modifiers":0,"keyLabel":"X"},
            "badMask":{"keyCode":8,"modifiers":false,"keyLabel":"C"},
            "a":{"keyCode":0,"modifiers":0,"keyLabel":"A"},
            "s":{"keyCode":1,"modifiers":0,"keyLabel":"S"}
        }}}
        """#.utf8)
        let shortcuts = try XCTUnwrap(TrainerJSON.receipt(with: data)?.object("result")?["shortcuts"] as? [String: Any])
        var store = TrainerShortcutStore<Action>(orderedActions: Action.allCases, defaultLayout: layout)
        XCTAssertEqual(store.applyProfile(shortcuts), .applied)
        XCTAssertEqual(store.chord(.badKey), layout[.badKey])
        XCTAssertEqual(store.chord(.badMask), layout[.badMask])
        XCTAssertEqual(store.chord(.a), HotkeyChord(keyCode: 0, modifiers: 0, keyLabel: "A"))
        XCTAssertEqual(store.chord(.s), HotkeyChord(keyCode: 1, modifiers: 0, keyLabel: "S"))
    }

    func testUnreadableOrNewerProfileLayoutsChangeNoShortcut() throws {
        let custom = HotkeyChord(keyCode: 8, modifiers: HotkeyChord.commandModifier, keyLabel: "C")
        let alternate = HotkeyChord(keyCode: 11, modifiers: HotkeyChord.commandModifier, keyLabel: "B")
        var pack = try shortcuts(["alpha", "beta"])
        XCTAssertEqual(pack.applyProfile(["_layoutVersion": 1, "alpha": custom.payload]), .applied)
        let current = pack.store.chords
        // A present malformed Profile marker is not an unversioned legacy layout.
        for marker: Any in [NSNull(), NSNumber(value: true), NSNumber(value: 0), NSNumber(value: 1.5), "1"] {
            XCTAssertEqual(pack.applyProfile(["_layoutVersion": marker, "beta": alternate.payload]), .invalidLayoutVersion, "\(marker)")
        }
        XCTAssertEqual(pack.applyProfile(["_layoutVersion": 2, "beta": alternate.payload]), .unsupportedLayoutVersion(2))
        // A Profile saved without shortcuts keeps the current ones.
        XCTAssertEqual(pack.applyProfile([:]), .applied)
        XCTAssertEqual(pack.store.chords, current)
        XCTAssertEqual(pack.applyProfile(["beta": alternate.payload]), .applied)
        XCTAssertEqual(keys(pack), ["alpha ⌘C", "beta ⌘B", "disableAll ⌃⌥⌫"])
    }
}
