import SwiftUI
import TrainerCore

struct Hades2ElementsPanel: View {
    private enum EditField: Hashable {
        case element(String)
    }

    let model: Hades2TrainerModel
    @Environment(\.trainerTheme) private var theme
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @State private var focusedField: EditField?
    @State private var drafts = TrainerObservedDrafts<EditField>()
    @State private var elementsInitialized = false

    var body: some View {
        TrainerMetricGrid(columns: ElementCount.ids.count) {
            ForEach(model.values.elements) { element in
                elementMetric(element)
            }
        }
        .environment(\.trainerDraftGeneration, model.editGeneration)
        .onChange(of: model.values.elements, initial: true) { _, values in
            syncElementInputs(values)
        }
        .onChange(of: model.editGeneration) { _, _ in
            focusedField = nil
            elementsInitialized = false
            drafts.reset()
            syncElementInputs(model.values.elements)
        }
    }

    private func elementLabel(_ element: ElementCount) -> String {
        let key = "hades2.element.\(element.id)"
        // Prefer the registry's localized element name; an id the table does not
        // know falls back to the official name the backend supplied. The argument
        // is text, not a key, so it is passed as-is.
        let localized = localization.string(key)
        return localization.string(
            "hades2.element.generic",
            arguments: [localized == key ? element.name : localized]
        )
    }

    private func syncElementInputs(_ values: [ElementCount]) {
        let observed = Dictionary(uniqueKeysWithValues: values.map { element in
            (EditField.element(element.id), element.count.map { Hades2DraftText.number($0) } ?? "")
        })
        let preservedFocus = focusedField.flatMap { observed[$0] == "" ? nil : $0 }
        drafts.observe(observed, focused: preservedFocus, force: !elementsInitialized)
        elementsInitialized = true
    }

    private func elementMetric(_ element: ElementCount) -> some View {
        let hasObservation = model.connected && element.count != nil
        let binding = hasObservation
            ? $drafts.binding(.element(element.id), default: Hades2DraftText.number(element.count))
            : .constant("")
        let style = elementStyle(element.id)
        return TrainerAmountMetricCard(
            title: elementLabel(element),
            icon: style.icon,
            tint: style.tint,
            text: binding,
            focus: $focusedField,
            focusValue: .element(element.id),
            locked: hasObservation && element.locked,
            editable: hasObservation && model.canSetElements,
            onLock: { model.lockElement(element.id, locked: !element.locked) },
            onCommit: model.textCompletion(.element(element.id), localization: localization)
        )
        .environment(
            \.trainerUnavailableFieldHelp,
            model.resourceEditUnavailableReason.map { localization.string($0) }
                ?? localization.string("hades2.workbench.unavailable")
        )
    }

    private func elementStyle(_ id: String) -> (icon: TrainerSemanticIcon, tint: Color) {
        switch id {
        case "Fire": return (.flame, theme.metricTint(.impact))
        case "Water": return (.water, theme.metricTint(.reach))
        case "Earth": return (.mountain, theme.metricTint(.stability))
        case "Air": return (.wind, theme.metricTint(.mobility))
        case "Aether": return (.spark, theme.metricTint(.charge))
        default: return (.crystal, theme.accent)
        }
    }
}
