import SwiftUI
import TrainerCore

/// The options and one-shot scope tokens come from the live native chamber
/// owner. The offline row remains visible, with no fabricated selectable props.
struct Hades2ChamberFacilityPanel: View {
    @ObservedObject var model: Hades2TrainerModel
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @Environment(\.trainerTheme) private var theme

    private func text(_ key: String) -> String {
        localization.string(key)
    }

    private var emptyFacilityTitle: String {
        if let reason = model.facilityReason {
            let localized = text(reason)
            if localized != reason { return localized }
        }
        return text("hades2.facility.empty")
    }

    var body: some View {
        let help = text(model.selectedFacility?.reason ?? "hades2.facility.help")
        TrainerLabeledControlRow(
            title: text("hades2.facility.title"),
            icon: TrainerSemanticIcon.Action.generate,
            tint: model.canGenerateFacility ? theme.accent : theme.inactive,
            emphasized: false,
            helpText: help,
            layout: .pickerAction
        ) {
            Picker(text("hades2.facility.title"), selection: $model.selectedFacilityID) {
                if model.facilityOptions.isEmpty {
                    Text(emptyFacilityTitle).tag("")
                }
                ForEach(model.facilityOptions) { facility in
                    Text(text(facility.labelKey)).tag(facility.id)
                }
            }
            .labelsHidden()
            .trainerPicker(
                .rowAction,
                state: model.connected && !model.facilityOptions.isEmpty ? .interactive : .unavailable
            )
            .help(help)
            .accessibilityIdentifier("hades2.facility.selection")
            TrainerShortcutBadgeSlot(text: model.shortcutText(.generateChamberFacility))
            TrainerSecondaryActionButton(
                title: text("hades2.facility.generate"),
                enabled: model.canGenerateFacility,
                helpText: help,
                accessibilityLabel: text("hades2.facility.title")
            ) { _ = model.generateChamberFacility() }
        }
        .trainerGroupedRows()
    }
}
