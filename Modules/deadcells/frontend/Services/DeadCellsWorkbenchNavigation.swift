import Foundation
import TrainerCore

/// Sections run Values, Common Controls, Run Actions, Mutations, Equipment,
/// Progression, then Game Management. Section IDs follow
/// `<id>-workbench-<section>`.
enum DeadCellsWorkbenchSection: String, CaseIterable {
    case values
    case common
    case runActions
    case mutations
    case equipment
    case progression
    case management

    var id: String { "\(DeadCellsGameModule.descriptor.id)-workbench-\(rawValue)" }
    var titleKey: String { "deadcells.section.\(rawValue)" }

    var icon: String {
        switch self {
        case .values: TrainerSemanticIcon.Section.metrics
        case .common: TrainerSemanticIcon.Section.general
        case .runActions: TrainerSemanticIcon.Section.navigation
        case .mutations: TrainerSemanticIcon.Section.effects
        case .equipment: TrainerSemanticIcon.Section.inventory
        case .progression: DeadCellsIcon.progression
        case .management: TrainerSemanticIcon.Section.settings
        }
    }

    var item: TrainerWorkbenchSectionItem {
        TrainerWorkbenchSectionItem(
            id: id,
            titleKey: titleKey,
            icon: icon,
            separatedFromPrevious: self == .management
        )
    }
}
