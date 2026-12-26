import Foundation
import XCTest
@testable import TrainerCore

/// Independent released IDs, not a second product implementation.
enum ShortcutAction: String, CaseIterable {
    case invincibility, infiniteHealth, infiniteMana, infiniteMoney, infiniteRerolls
    case forceEnableRerolls, instantCastCooldown, hexAlwaysReady, infiniteAmmo, autoMiniGames
    case decreaseGameSpeed, increaseGameSpeed
    case boonRarityEnabled, openSellTraits
    case moneyMultiplierEnabled, resourceMultiplierEnabled
    case generateFlora, generateMining, generateDigging, generateShades, generateFishing, matureGarden
    case applyWorldExit, applyNextOccurrence, generateChamberFacility, generateChaosGate
    case spawnOlympian, spawnPickup, spawnSpecial, disableAll

    var actual: TrainerPackShortcut { .init(rawValue:rawValue) }
}

struct DeclaredHades2Shortcuts {
    static let workbench: GamePackWorkbench = try! JSONDecoder().decode(GamePackWorkbench.self, from: Data(contentsOf:
        URL(fileURLWithPath: ProcessInfo.processInfo.environment["MGT_XCTEST_WORKBENCH"]!)))
    static let currentLayoutVersion = 9
    static let layoutVersionKey = "hades2.shortcut.layoutVersion"

    private var actual: TrainerPackShortcuts
    init(defaults: UserDefaults) {
        let protected = TrainerProductMigrations.prepareShortcutStorage(defaults:defaults)
        actual = .init(Self.workbench,gameID:"hades2",defaults:defaults,storageAllowed: !protected.contains("hades2"))
    }
    var canEdit: Bool { actual.store.canEdit }
    static var ordered: [ShortcutAction] {
        let fixture = Self(defaults:InMemoryDefaults())
        return fixture.actual.entries.map { ShortcutAction(rawValue:$0.action.rawValue)! }
    }
    static func defaultLayout() -> [ShortcutAction:HotkeyChord] {
        let fixture = Self(defaults:InMemoryDefaults())
        return Dictionary(uniqueKeysWithValues:fixture.actual.entries.map {
            (ShortcutAction(rawValue:$0.action.rawValue)!,fixture.actual.store.chord($0.action))
        })
    }
    // Frozen expected v4 data, independently authored from physical key codes.
    static func controlOptionDefault(index: Int) -> HotkeyChord? {
        let keys: [(UInt32,String)] = [(18,"1"),(19,"2"),(20,"3"),(21,"4"),(23,"5"),(22,"6"),(26,"7"),(28,"8"),(25,"9"),
            (0,"A"),(11,"B"),(8,"C"),(2,"D"),(14,"E"),(3,"F"),(5,"G"),(4,"H"),(34,"I"),(38,"J"),(40,"K"),(37,"L"),
            (46,"M"),(45,"N"),(31,"O"),(35,"P"),(12,"Q"),(15,"R"),(1,"S"),(17,"T"),(32,"U"),(9,"V"),(13,"W"),(7,"X"),(16,"Y"),(6,"Z")]
        guard keys.indices.contains(index) else { return nil }
        return .init(keyCode:keys[index].0,modifiers:HotkeyChord.controlModifier | HotkeyChord.optionModifier,keyLabel:keys[index].1)
    }
    func chord(_ action: ShortcutAction) -> HotkeyChord { actual.store.chord(action.actual) }
    func payload() -> [String:Any] { actual.store.payload() }
    @discardableResult mutating func resetToDefaults() -> Bool { actual.store.reset() }
    @discardableResult mutating func set(_ action: ShortcutAction, chord: HotkeyChord) -> TrainerShortcutSetResult<ShortcutAction> {
        switch actual.store.set(action.actual,chord:chord) {
        case .applied: return .applied
        case .storageUnavailable: return .storageUnavailable
        case .conflict(let other): return .conflict(ShortcutAction(rawValue:other.rawValue)!)
        }
    }
    @discardableResult mutating func applyProfile(_ values:[String:Any]) -> TrainerShortcutProfileApplyResult { actual.applyProfile(values) }
}
