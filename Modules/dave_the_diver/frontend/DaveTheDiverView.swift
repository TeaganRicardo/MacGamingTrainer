import SwiftUI
import TrainerCore

struct DaveTheDiverView: View {
    @Environment(\.trainerTheme) private var theme
    let model: DaveTheDiverModel

    var body: some View {
        VStack(alignment: .leading, spacing: theme.pageSpacing) {
            DaveTheDiverLive(model: model)
            DaveTheDiverSaveSources(model: model)
            DaveTheDiverManagement()
        }
    }
}

private struct DaveTheDiverLive: View {
    @Environment(\.trainerTheme) private var theme
    @EnvironmentObject private var localization: TrainerLocalizationStore
    let model: DaveTheDiverModel

    var body: some View {
        let section = DaveTheDiverGameModule.live
        TrainerSection(title: localization.string(section.titleKey), icon: section.icon) {
            LabeledContent(localization.string(model.statusTitle), value: localization.string(model.connectionDetailText))
            ForEach(DaveTheDiverGameModule.features) { feature in
                let issue = model.featureReason(feature.id)
                let enabled = model.active.contains(feature.id)
                let presentation = TrainerFeaturePresentation(
                    enabled: enabled, supported: true, connected: model.connected, active: enabled,
                    dormant: false, activationPending: false, canActivate: issue == nil,
                    canEditDesired: issue == nil, unavailableReason: issue
                )
                TrainerCheatToggleRow(
                    definition: feature, state: presentation.trainerControlState(using: theme, localization: localization)
                ) { model.toggle(feature) }
            }
            Text(localization.string(model.connected ? "daveTheDiver.live.scope" : "daveTheDiver.live.setup"))
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .trainerSectionTarget(section.id)
    }
}

private struct DaveTheDiverSaveSources: View {
    @EnvironmentObject private var localization: TrainerLocalizationStore
    let model: DaveTheDiverModel

    var body: some View {
        let section = DaveTheDiverGameModule.saves
        TrainerSection(title: localization.string(section.titleKey), icon: section.icon) {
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
