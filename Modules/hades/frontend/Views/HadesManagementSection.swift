import SwiftUI
import TrainerCore

struct HadesManagementSection: View {
    @EnvironmentObject private var localization: TrainerLocalizationStore

    private func text(_ key: String) -> String { localization.string(key) }

    var body: some View {
        TrainerSection(title: text(HadesWorkbenchSection.management.titleKey),
                       icon: HadesWorkbenchSection.management.icon) {
            HadesManagementUtilities()
        }
        .trainerSectionTarget(HadesWorkbenchSection.management.id)
    }
}
