import SwiftUI
import TrainerCore

struct DaveTheDiverFarmSection: View {
    @Environment(\.trainerTheme) private var theme
    @EnvironmentObject private var localization: TrainerLocalizationStore
    let model: DaveTheDiverModel

    var body: some View {
        let section = DaveTheDiverGameModule.farm
        TrainerSection(title: localization.string(section.titleKey), icon: section.icon) {
            VStack(spacing: 1) {
                ForEach(DaveTheDiverCheats.farmActions) { action in
                    row(action)
                }
            }
            .trainerGroupedRows()
            DaveToggleGroup(model: model, definitions: DaveTheDiverCheats.farmToggles)
        }
        .trainerSectionTarget(section.id)
    }

    private func row(_ action: TrainerCheatDefinition) -> some View {
        let issue = model.actionReason(action)
        return TrainerCheatOneShotRow(definition: action, tint: issue == nil ? theme.accent : theme.inactive) {
            EmptyView()
        } actionButton: {
            TrainerSecondaryActionButton(
                title: localization.string(action.label.rawKey + ".action"), enabled: issue == nil,
                helpText: issue.map { localization.string($0) } ?? action.help?.resolve(using: localization) ?? "",
                accessibilityLabel: action.label.resolve(using: localization)
            ) { model.run(action) }
            .accessibilityIdentifier("daveTheDiver.\(action.id).action")
        }
    }
}
