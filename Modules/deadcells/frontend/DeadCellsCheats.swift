import Foundation
import TrainerCore

/// The module's standard cheats, declared once and drawn by Core's cheat
/// renderers. The backend declares the same entries in `cheats.py`.
enum DeadCellsCheats {
    static let infiniteHealth = TrainerCheatDefinition(
        id: "infiniteHealth",
        kind: .toggle,
        label: .key("deadcells.feature.infiniteHealth"),
        icon: TrainerSemanticIcon.Concept.vitality,
        action: TrainerCheatActionSpec(command: DeadCellsCommand.setDesired.rawValue, valueParam: "value"),
        shortcutID: DeadCellsShortcutAction.infiniteHealth.rawValue
    )

    static let gameSpeed = TrainerCheatDefinition(
        id: "gameSpeed",
        kind: .value,
        label: .key("deadcells.feature.gameSpeed"),
        help: .key("deadcells.feature.gameSpeed.help"),
        icon: TrainerSemanticIcon.Concept.timeScale,
        action: TrainerCheatActionSpec(command: DeadCellsCommand.setDesired.rawValue, valueParam: "value")
    )

    static let catalog = TrainerCheatCatalog(definitions: [infiniteHealth, gameSpeed])
}
