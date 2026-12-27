import Foundation
import SwiftUI
import TrainerCore

/// The Host builds these groups and redraws them when its own state changes.
struct ReferenceFixtureManagementSection: View {
    @Environment(\.trainerManagementGroups) private var managementGroups
    @EnvironmentObject private var localization: TrainerLocalizationStore

    var body: some View {
        let section = ReferenceFixtureWorkbenchSection.management
        TrainerSection(title: localization.string(section.titleKey), icon: section.item.icon) {
            TrainerManagementGroups(groups: managementGroups)
        }
        .trainerSectionTarget(section.id)
    }
}
