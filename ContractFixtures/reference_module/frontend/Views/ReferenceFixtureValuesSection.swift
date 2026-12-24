import Foundation
import SwiftUI
import TrainerCore

struct ReferenceFixtureValuesSection: View {
    private enum MetricField: Hashable {
        case gold, profileCount
        case percent(ReferencePercent)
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
        let values = Dictionary(uniqueKeysWithValues: ReferencePercent.allCases.map { field in
            (MetricField.percent(field), model.percentObservations[field].map(field.field.editable) ?? "")
        }).merging([.gold: observed, .profileCount: String(model.profiles.count)]) { first, _ in first }
        TrainerSection(title: localization.string(section.titleKey), icon: section.item.icon) {
            TrainerMetricGrid {
                TrainerCounterMetricCard(
                    title: ReferenceFixtureCheats.gold.label.resolve(using: localization),
                    icon: ReferenceFixtureCheats.gold.icon, tint: theme.accent,
                    text: $metricDrafts.binding(.gold, default: observed),
                    focus: $focusedMetric, focusValue: .gold, detail: nil,
                    onCommit: { input in
                        let current = model.gold.map(String.init) ?? ""
                        guard input.changed, generation == model.editGeneration else { return current }
                        let bounds = ReferenceFixtureCommand.Gold.bounds
                        guard let value = Int(input.text.trimmingCharacters(in: .whitespacesAndNewlines)),
                              bounds.contains(value) else {
                            let arguments = [String(bounds.lowerBound), String(bounds.upperBound)]
                            return input.rejected(message: localization.string("referenceFixture.error.goldRange",
                                                                              arguments: arguments), restoring: current)
                        }
                        model.commitGoldEdit(value, generation: generation)
                        return current
                    },
                    editable: reason == nil || (focusedMetric == .gold && model.canKeepGoldDraft),
                    observed: model.gold != nil
                )
                .environment(\.trainerUnavailableFieldHelp, reason.map { localization.string($0) })
                ForEach(ReferencePercent.allCases, id: \.self) { field in
                    let key = MetricField.percent(field)
                    let current = values[key] ?? ""
                    let unavailable = model.percentUnavailableReason(field)
                    TrainerCheatMultiplierCard(definition: field.definition, text: $metricDrafts.binding(key, default: current),
                        focus: $focusedMetric, focusValue: key, field: field.field,
                        editable: unavailable == nil || (focusedMetric == key && model.canKeepPercentDraft(field)),
                        onCommit: { input in
                            let restored = model.percentObservations[field].map(field.field.editable) ?? ""
                            guard input.changed, generation == model.editGeneration else { return restored }
                            do {
                                let encoded = try field.field.parse(input.text)
                                model.editPercent(field, encoded: encoded, generation: generation)
                                return restored
                            } catch let error as TrainerPercentField.InputError {
                                return input.rejected(message: localization.string(field.field.rejection(error)), restoring: restored)
                            } catch {
                                return input.rejected(message: localization.string("referenceFixture.error.percentInvalid"), restoring: restored)
                            }
                        })
                        .environment(\.trainerUnavailableFieldHelp, unavailable.map { localization.string($0) })
                }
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
        .trainerObservedDrafts($metricDrafts, observed: values, releasingLostFocus: $focusedMetric)
        .trainerResetDrafts($metricDrafts, focus: $focusedMetric, on: generation, to: values)
    }
}
