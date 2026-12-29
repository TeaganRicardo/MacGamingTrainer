import Foundation
import XCTest
@testable import TrainerCore

final class HadesHostTests: XCTestCase {
    func testAcquisitionHeaderSwitchesRequireReviewWhenSettingsChange() throws {
        let workbench = try declaredWorkbench()
        let editor = try XCTUnwrap(workbench.editors.first { $0.id == "exactAcquisition" })
        XCTAssertTrue(editor.layout.confirmSettingsChange)
        XCTAssertEqual(editor.layout.settingsSubject, "exactTrait")
        func inputs(_ subject: String) -> [String] {
            editor.headerParts(for: subject).compactMap { part in
                guard case .input(let input, let reader, _) = part, reader.subjectInput == subject else { return nil }
                XCTAssertEqual(reader.confirmAdjustment, "hades.acquisition.confirmAdjusted")
                return input.id
            }
        }
        XCTAssertEqual(inputs("exactTrait"), ["exactLevel", "exactRarity"])
        XCTAssertEqual(inputs("chaosBlessing"), ["chaosRarity"])
    }

    func testAdjustedValueShowsBothAmountsInEachLanguage() throws {
        let module = URL(fileURLWithPath: try XCTUnwrap(ProcessInfo.processInfo.environment["MGT_HADES_PACK_FIXTURE_ROOT"]))
        for language in TrainerPresentationLanguage.allCases {
            let path = module.appendingPathComponent("presentation/Localization/hades.\(language.rawValue).json")
            let entries = try XCTUnwrap(TrainerModuleStringTable.decodeTable(Data(contentsOf: path)))
            let table = TrainerModuleStringTable(tables: [language: entries])
            let message = table.string("hades.error.valueAdjusted", language: language, arguments: ["901", "123"])
            let requested = try XCTUnwrap(message.range(of: "901"))
            let observed = try XCTUnwrap(message.range(of: "123"))
            XCTAssertLessThanOrEqual(requested.upperBound, observed.lowerBound)
            XCTAssertFalse(message.contains("%@"))
        }
    }

    func testBilingualGlobalResourceSearchUsesActualDeclaredCatalog() throws {
        let module = URL(fileURLWithPath: try XCTUnwrap(ProcessInfo.processInfo.environment["MGT_HADES_PACK_FIXTURE_ROOT"]))
        let workbench = try declaredWorkbench()
        let editor = try XCTUnwrap(workbench.resourceEditors.first { $0.id == "permanentResources" })
        let catalog = try GamePackWorkbench.ResourceCatalog.validated(
            Data(contentsOf: module.appendingPathComponent(try XCTUnwrap(editor.catalog))), editor: editor)
        func matches(_ query: String, available: Bool = true) -> [TrainerPackSearchEntry.ResourceMatch] {
            TrainerPackSearchEntry.resources(query, workbench: workbench, catalog: { $0.id == editor.id && available ? catalog : nil },
                                             resolving: { [$0] })
        }
        let all = matches("")
        XCTAssertEqual(all.map { $0.item.id }, ["MetaPoints", "Gems", "LockKeys", "GiftPoints", "SuperGems", "SuperGiftPoints", "SuperLockKeys"])
        XCTAssertEqual(Set(all.map(\.id)).count, all.count)
        XCTAssertTrue(all.allSatisfy { $0.section.id == "resources" && $0.editor.id == editor.id })
        XCTAssertTrue(matches("钥匙").contains { $0.item.id == "LockKeys" })
        XCTAssertTrue(matches("Gem").contains { $0.item.id == "Gems" })
        XCTAssertEqual(matches("LockKeys 钥匙").first { $0.item.id == "LockKeys" }?.id,
                       all.first { $0.item.id == "LockKeys" }?.id)
        XCTAssertTrue(matches("钥匙", available: false).isEmpty)
    }

    func testReleasedShortcutSlotsConflictsAndPersistenceOnDeclaredPack() throws {
        let workbench = try declaredWorkbench()
        let defaults = InMemoryDefaults()
        defaults.set(1, forKey: "hades.shortcut.heal")
        var shortcuts = TrainerPackShortcuts(workbench, gameID: "hades", defaults: defaults)
        let ordered = ["invincibility", "infiniteHealth", "infiniteMoney", "infiniteRerolls", "fullGodGauge",
            "infiniteAmmo", "forceEnableRerolls", "autoFishing", "freezeTightDeadline", "decreaseGameSpeed",
            "increaseGameSpeed", "boonRarityEnabled", "openSellTraits", "moneyMultiplierEnabled",
            "resourceMultiplierEnabled", "generateFishing", "applyWorldExit", "applyWorldOccurrence",
            "generateChamberObject", "generateChaosGate", "spawnOlympian", "spawnPickup", "spawnSpecial", "disableAll"]
        XCTAssertEqual(shortcuts.entries.map { $0.action.rawValue }, ordered)
        XCTAssertEqual(workbench.sections.map(\.id), ["values", "common", "boons", "resources", "rooms", "management"])
        func action(_ id: String) -> TrainerPackShortcut { .init(rawValue: id) }
        let invincibility = action("invincibility"), health = action("infiniteHealth"), disable = action("disableAll")
        XCTAssertNil(defaults.object(forKey: "hades.shortcut.heal"))
        XCTAssertEqual(shortcuts.store.chord(action("spawnOlympian")).displayText, "⌃⌥A")
        XCTAssertEqual(shortcuts.store.chord(action("spawnPickup")).displayText, "⌃⌥S")
        XCTAssertEqual(shortcuts.store.chord(action("spawnSpecial")).displayText, "⌃⌥D")
        let clash = shortcuts.store.chord(health)
        let original = shortcuts.store.chord(invincibility)
        XCTAssertEqual(shortcuts.store.set(invincibility, chord: HotkeyChord(keyCode: clash.keyCode,
            modifiers: clash.modifiers, keyLabel: "different")), .conflict(health))
        let custom = HotkeyChord(keyCode: 99, modifiers: HotkeyChord.controlModifier | HotkeyChord.commandModifier, keyLabel: "F3")
        XCTAssertEqual(shortcuts.store.set(invincibility, chord: custom), .applied)
        XCTAssertEqual(TrainerPackShortcuts(workbench, gameID: "hades", defaults: defaults).store.chord(invincibility), custom)
        let panic = TrainerHotkeyLayout.disableAllChord
        XCTAssertEqual(shortcuts.store.chord(disable), panic)
        XCTAssertEqual(shortcuts.store.set(disable, chord: custom), .conflict(disable))
        XCTAssertEqual(shortcuts.store.set(disable, chord: panic), .applied)
        let altPanic = HotkeyChord(keyCode: 51, modifiers: panic.modifiers, keyLabel: "Backspace")
        XCTAssertEqual(shortcuts.store.set(health, chord: altPanic), .conflict(disable))
        let saved = InMemoryDefaults()
        saved.set(HotkeyChord(keyCode: 98, modifiers: HotkeyChord.commandModifier, keyLabel: "F4").payload, forKey: "hades.shortcut.disableAll")
        saved.set(altPanic.payload, forKey: "hades.shortcut.infiniteHealth")
        saved.set(custom.payload, forKey: "hades.shortcut.invincibility")
        let reloaded = TrainerPackShortcuts(workbench, gameID: "hades", defaults: saved)
        XCTAssertEqual(reloaded.store.chord(disable), panic)
        XCTAssertEqual(reloaded.store.chord(invincibility), custom)
        XCTAssertEqual(reloaded.store.chord(health), clash)
        XCTAssertNil(saved.object(forKey: "hades.shortcut.disableAll"))
        XCTAssertNil(saved.object(forKey: "hades.shortcut.infiniteHealth"))
        let identities = ordered.map { TrainerHotkeyLayout.identity(reloaded.store.chord(action($0))) }
        XCTAssertEqual(Set(identities).count, identities.count)
        XCTAssertTrue(shortcuts.store.reset())
        XCTAssertEqual(TrainerPackShortcuts(workbench, gameID: "hades", defaults: defaults).store.chord(invincibility), original)
    }
}
