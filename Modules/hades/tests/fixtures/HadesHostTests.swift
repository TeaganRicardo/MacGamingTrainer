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

    func testSavedProfileWithRenamedAndRetiredShortcutsLoadsOnDeclaredPack() throws {
        let workbench = try declaredWorkbench()
        XCTAssertEqual(workbench.sections.map(\.id), ["values", "common", "boons", "resources", "rooms", "management"])
        var shortcuts = TrainerPackShortcuts(workbench)
        func chord(_ id: String) -> HotkeyChord { shortcuts.store.chord(.init(rawValue: id)) }
        let money = chord("infiniteMoney")
        let custom = HotkeyChord(keyCode: 99, modifiers: HotkeyChord.controlModifier | HotkeyChord.commandModifier, keyLabel: "F3")
        let other = HotkeyChord(keyCode: 98, modifiers: HotkeyChord.commandModifier, keyLabel: "F4")
        // Current names come first, then the first control that an old name gives a chord.
        XCTAssertEqual(shortcuts.applyProfile([
            "heal": other.payload, "fullHealth": custom.payload, "moneyNoDecrease": custom.payload,
            "rerollsNoDecrease": custom.payload, "infiniteRerolls": other.payload, "disableAll": custom.payload,
        ]), .applied)
        XCTAssertEqual(chord("infiniteHealth"), custom)
        XCTAssertEqual(chord("infiniteMoney"), money)
        XCTAssertEqual(chord("infiniteRerolls"), other)
        XCTAssertEqual(chord("disableAll"), TrainerHotkeyLayout.disableAllChord)
        XCTAssertEqual(shortcuts.store.payload().keys.sorted(), ["_layoutVersion", "infiniteHealth", "infiniteRerolls"])
    }
}
