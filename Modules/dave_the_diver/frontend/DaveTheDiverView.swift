import SwiftUI
import TrainerCore

struct DaveTheDiverView: View {
    @Environment(\.trainerTheme) private var theme
    let model: DaveTheDiverModel

    var body: some View {
        VStack(alignment: .leading, spacing: theme.pageSpacing) {
            DaveTheDiverSaveSources(model: model)
            DaveTheDiverManagement()
        }
    }
}

private struct DaveTheDiverSaveSources: View {
    @EnvironmentObject private var localization: TrainerLocalizationStore
    let model: DaveTheDiverModel

    var body: some View {
        let section = DaveTheDiverGameModule.saves
        TrainerSection(title: localization.string(section.titleKey), icon: section.icon) {
            LabeledContent(localization.string(model.statusTitle), value: localization.string(model.connectionDetailText))
            if model.sources.isEmpty {
                Text(localization.string("daveTheDiver.saves.pending")).foregroundStyle(.secondary)
            }
            ForEach(model.sources) { source in
                LabeledContent(localization.string(source.name), value: localization.string(source.detail))
                    .monospacedDigit()
            }
            Text(localization.string("daveTheDiver.saves.scope"))
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .trainerSectionTarget(section.id)
    }
}

private struct DaveTheDiverManagement: View {
    @Environment(\.trainerManagementGroups) private var groups
    @EnvironmentObject private var localization: TrainerLocalizationStore

    var body: some View {
        let section = DaveTheDiverGameModule.management
        TrainerSection(title: localization.string(section.titleKey), icon: section.icon) {
            TrainerManagementGroups(groups: groups)
        }
        .trainerSectionTarget(section.id)
    }
}
