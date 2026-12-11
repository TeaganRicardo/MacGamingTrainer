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
    case freeMovement
    case refillFlasks
    case addScroll
    case liftCurse
    case clearMalaise
    case revealMap
    case refreshShop
    case teleportToExit
    case restockShop

    var labelKey: String {
        switch self {
        case .infiniteHealth: DeadCellsCheats.infiniteHealth.label.rawKey
        case .disableAll: "host.disableAll"
        case .decreaseGameSpeed, .increaseGameSpeed: "deadcells.shortcut.\(rawValue)"
        case .invincibility, .noSkillCooldowns, .noKnockback, .oneHitKills, .invisible, .rapidFire, .infiniteGold, .infiniteCells,
             .infiniteAmmo, .infiniteFlasks, .noMalaise, .unlimitedJumps, .freeMovement, .freezeTimer, .refillFlasks, .liftCurse, .clearMalaise, .addScroll, .revealMap, .refreshShop,
             .teleportToExit, .restockShop:
            "deadcells.feature.\(rawValue)"
        }
    }

    var icon: String {
        switch self {
        case .infiniteHealth: DeadCellsCheats.infiniteHealth.icon
        case .decreaseGameSpeed, .increaseGameSpeed: TrainerSemanticIcon.Concept.timeScale
        case .disableAll: TrainerSemanticIcon.Tool.disableAll
        case .freezeTimer: DeadCellsIcon.freezeTimer
        case .invincibility: TrainerSemanticIcon.Concept.protection
        case .noSkillCooldowns: TrainerSemanticIcon.Concept.timer
        case .noKnockback: DeadCellsIcon.noKnockback
        case .oneHitKills: TrainerSemanticIcon.Concept.impact
        case .invisible: DeadCellsIcon.invisible
        case .rapidFire: TrainerSemanticIcon.Concept.actionSpeed
        case .infiniteGold: TrainerSemanticIcon.Concept.currency
        case .infiniteCells: TrainerSemanticIcon.Concept.item
        case .infiniteAmmo: DeadCellsIcon.ammo
        case .infiniteFlasks: DeadCellsIcon.flask
        case .noMalaise: DeadCellsIcon.malaise
        case .unlimitedJumps: TrainerSemanticIcon.Concept.movement
        case .freeMovement: DeadCellsIcon.freeMovement
        case .refillFlasks: DeadCellsIcon.flask
        case .addScroll: DeadCellsIcon.scroll
        case .liftCurse: DeadCellsIcon.curse
        case .clearMalaise: DeadCellsIcon.malaise
        case .revealMap: DeadCellsIcon.map
        case .refreshShop, .restockShop: TrainerSemanticIcon.Concept.refresh
        case .teleportToExit: DeadCellsIcon.teleportToExit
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

    static let runShortcutActions = DeadCellsPlannedFunctions.runToggles + DeadCellsPlannedFunctions.runActions

    private static let defaultsByID: [String: HotkeyChord] = {
        let modifiers = HotkeyChord.controlModifier | HotkeyChord.optionModifier
        return TrainerHotkeyLayout.defaultLayout(
            orderedActions: DeadCellsPlannedFunctions.commonToggles.map(\.id) + runShortcutActions.map(\.id),
            dedicated: [
                DeadCellsShortcutAction.decreaseGameSpeed.rawValue: HotkeyChord(keyCode: 27, modifiers: modifiers, keyLabel: "−"),
                DeadCellsShortcutAction.increaseGameSpeed.rawValue: HotkeyChord(keyCode: 24, modifiers: modifiers, keyLabel: "+"),
                DeadCellsShortcutAction.disableAll.rawValue: TrainerHotkeyLayout.disableAllChord,
            ]
        )
    }()

    static func plannedShortcutText(_ function: DeadCellsPlannedFunction) -> String? {
        defaultsByID[function.id]?.displayText
    }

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
