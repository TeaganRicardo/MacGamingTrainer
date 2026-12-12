import Foundation
import TrainerCore

enum DeadCellsShortcutAction: String, CaseIterable {
    case infiniteHealth
    case decreaseGameSpeed
    case increaseGameSpeed
    case disableAll
    case freezeTimer
    case invincibility
    case noSkillCooldowns
    case noKnockback
    case oneHitKills
    case invisible
    case rapidFire
    case infiniteGold
    case infiniteCells
    case infiniteAmmo
    case infiniteFlasks
    case noMalaise
    case unlimitedJumps
    case revealHidden
    case freeMovement
    case ignoreDoorConditions
    case refillFlasks
    case addScroll
    case liftCurse
    case clearMalaise
    case revealMap
    case activateTeleporters
    case refreshShop
    case teleportToExit
    case restockShop

    var labelKey: String {
        switch self {
        case .disableAll: "host.disableAll"
        case .decreaseGameSpeed, .increaseGameSpeed: "deadcells.shortcut.\(rawValue)"
        default: DeadCellsCheats.catalog.definition(id: rawValue)!.label.rawKey
        }
    }

    var icon: TrainerSemanticIcon {
        switch self {
        case .decreaseGameSpeed, .increaseGameSpeed: DeadCellsCheats.gameSpeed.icon
        case .disableAll: TrainerSemanticIcon.Tool.disableAll
        default: DeadCellsCheats.catalog.definition(id: rawValue)!.icon
        }
    }

    var isEditable: Bool {
        self != .disableAll
    }
}

struct DeadCellsShortcutStore {
    /// Only implemented actions enter storage and global registration.
    static let orderedActions = DeadCellsShortcutAction.allCases
    private var core: TrainerShortcutStore<DeadCellsShortcutAction>

    private static let common = DeadCellsCheats.commonToggles.compactMap(\.shortcutID)
    private static let run = (DeadCellsCheats.runToggles + DeadCellsCheats.runActions).compactMap(\.shortcutID)
    static let displayOrder: [DeadCellsShortcutAction] = common.map { DeadCellsShortcutAction(rawValue: $0)! }
        + [.decreaseGameSpeed, .increaseGameSpeed] + run.map { DeadCellsShortcutAction(rawValue: $0)! } + [.disableAll]

    private static let defaultsByID: [String: HotkeyChord] = {
        let modifiers = HotkeyChord.controlModifier | HotkeyChord.optionModifier
        return TrainerHotkeyLayout.defaultLayout(
            orderedActions: common + run,
            dedicated: [
                DeadCellsShortcutAction.decreaseGameSpeed.rawValue: HotkeyChord(keyCode: 27, modifiers: modifiers, keyLabel: "−"),
                DeadCellsShortcutAction.increaseGameSpeed.rawValue: HotkeyChord(keyCode: 24, modifiers: modifiers, keyLabel: "+"),
                DeadCellsShortcutAction.disableAll.rawValue: TrainerHotkeyLayout.disableAllChord,
            ]
        )
    }()

    static func defaultLayout() -> [DeadCellsShortcutAction: HotkeyChord] {
        orderedActions.reduce(into: [:]) { layout, action in
            layout[action] = defaultsByID[action.rawValue]
        }
    }

    init(defaults: UserDefaults = .standard) {
        self.core = TrainerShortcutStore(
            orderedActions: Self.orderedActions,
            defaultLayout: Self.defaultLayout(),
            lockedActions: [.disableAll: TrainerHotkeyLayout.disableAllChord],
            storage: TrainerShortcutStorage(
                moduleID: DeadCellsGameModule.descriptor.id,
                defaults: defaults
            )
        )
    }

    func chord(_ action: DeadCellsShortcutAction) -> HotkeyChord {
        core.chord(action)
    }

    mutating func set(
        _ action: DeadCellsShortcutAction,
        chord proposed: HotkeyChord
    ) -> TrainerShortcutSetResult<DeadCellsShortcutAction> {
        core.set(action, chord: proposed)
    }

    var canEdit: Bool { core.canEdit }

    @discardableResult
    mutating func reset() -> Bool {
        core.reset()
    }

    func payload() -> [String: Any] {
        core.payload()
    }

    @discardableResult
    mutating func applyProfile(_ values: [String: Any]) -> TrainerShortcutProfileApplyResult {
        core.applyProfile(values)
    }
}
