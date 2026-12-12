import Foundation
import SwiftUI
import TrainerCore

struct ReferenceFixtureValuesSection: View {
    private enum MetricField: Hashable {
        case gold, profileCount
    }

    @EnvironmentObject private var localization: TrainerLocalizationStore
    @Environment(\.trainerTheme) private var theme
    let model: ReferenceFixtureModel
    @State private var focusedMetric: MetricField?
    @State private var metricDrafts = TrainerObservedDrafts<MetricField>([.profileCount: "0"])

    var body: some View {
        let section = ReferenceFixtureWorkbenchSection.values
        let generation = model.editGeneration
        let reason = model.goldUnavailableReason
        let observed = model.gold.map(String.init) ?? ""
        let values: [MetricField: String] = [.gold: observed, .profileCount: String(model.profiles.count)]
        TrainerSection(title: localization.string(section.titleKey), icon: section.item.icon) {
            TrainerMetricGrid {
                TrainerCounterMetricCard(
                    title: localization.string("referenceFixture.metric.gold"),
                    icon: ReferenceFixtureCheats.goldIcon, tint: theme.accent,
                    text: $metricDrafts.binding(.gold, default: observed),
                    focus: $focusedMetric, focusValue: .gold, detail: nil,
                    onCommit: { input in
                        let current = model.gold.map(String.init) ?? ""
                        guard input.changed, generation == model.editGeneration else { return current }
                        guard let value = Int(input.text.trimmingCharacters(in: .whitespacesAndNewlines)),
                              (0...9999).contains(value) else {
                            return input.rejected(message: localization.string("referenceFixture.error.goldRange"),
                                                  restoring: current)
                        }
                        model.commitGoldEdit(value, generation: generation)
                        return current
                    },
                    editable: reason == nil || (focusedMetric == .gold && model.canKeepGoldDraft),
                    observed: model.gold != nil
                )
                .environment(\.trainerUnavailableFieldHelp, reason.map { localization.string($0) })
                TrainerCounterMetricCard(
                    title: localization.string("referenceFixture.metric.profiles"),
                    icon: TrainerSemanticIcon.Tool.profiles, tint: theme.accent,
                    text: $metricDrafts.binding(.profileCount), focus: $focusedMetric,
                    focusValue: .profileCount, detail: localization.string("referenceFixture.metric.profilesDetail"),
                    editable: false
                )
            }
        }
        .trainerSectionTarget(section.id)
        .environment(\.trainerDraftGeneration, generation)
        .trainerObservedDrafts($metricDrafts, observed: values, focused: focusedMetric)
        .trainerResetDrafts($metricDrafts, focus: $focusedMetric, on: generation, to: values)
    }
}
