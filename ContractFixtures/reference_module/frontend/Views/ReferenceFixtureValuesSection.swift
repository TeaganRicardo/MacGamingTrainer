import Foundation
import SwiftUI
import TrainerCore

struct ReferenceFixtureValuesSection: View {
    private enum MetricField: Hashable {
        case profileCount
    }

    @EnvironmentObject private var localization: TrainerLocalizationStore
    @Environment(\.trainerTheme) private var theme
    let model: ReferenceFixtureModel
    @State private var focusedMetric: MetricField?
    @State private var metricDrafts = TrainerObservedDrafts<MetricField>([.profileCount: "0"])

    var body: some View {
        TrainerMetricGrid {
            TrainerCounterMetricCard(
                title: localization.string("referenceFixture.metric.profiles"),
                icon: TrainerSemanticIcon.Tool.profiles,
                tint: theme.accent,
                text: $metricDrafts.binding(.profileCount),
                focus: $focusedMetric,
                focusValue: .profileCount,
                detail: localization.string("referenceFixture.metric.profilesDetail"),
                editable: false
            )
        }
        .trainerSectionTarget(ReferenceFixtureWorkbenchSection.values.id)
        .trainerObservedDrafts(
            $metricDrafts,
            observed: [.profileCount: String(model.profiles.count)],
            focused: focusedMetric
        )
    }
}
