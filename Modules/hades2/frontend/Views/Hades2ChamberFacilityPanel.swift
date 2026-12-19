import SwiftUI
import TrainerCore

/// The options and one-shot scope tokens come from the live native chamber
/// owner. The offline row remains visible, with no fabricated selectable props.
struct Hades2ChamberFacilityPanel: View {
    let model: Hades2TrainerModel
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @Environment(\.trainerTheme) private var theme

    private func text(_ key: String) -> String {
        localization.string(key)
    }

    private var emptyFacilityTitle: String {
        if let reason = model.rooms.facilityReason {
            let localized = text(reason)
            if localized != reason { return localized }
        }
        return text("hades2.facility.empty")
    }

    private func facilityLabel(_ facility: Hades2ChamberFacility) -> TrainerPopupLabel {
        let reason = facility.reason.map(text)
        return TrainerPopupLabel(
            primary: text(facility.labelKey),
            mutedSuffixes: reason.map { [" · " + $0] } ?? []
        )
    }

    var body: some View {
        let help = text(model.rooms.selectedFacility?.reason ?? "hades2.facility.help")
        TrainerLabeledControlRow(
            title: text("hades2.facility.title"),
            icon: ShortcutAction.generateChamberFacility.icon,
            tint: model.canGenerateFacility(for: .presentation) ? theme.accent : theme.inactive,
            emphasized: false,
            helpText: help,
            layout: .pickerAction
        ) {
            TrainerNestedPopupButton(
                title: model.rooms.selectedFacility.map(facilityLabel) ?? TrainerPopupLabel(primary: emptyFacilityTitle),
                entries: model.rooms.facilityOptions.map { facility in
                    .item(id: facility.id, label: facilityLabel(facility),
                          enabled: facility.scopeToken != nil, selected: facility.id == model.rooms.selectedFacilityID,
                          toolTip: Hades2Presentation.description(facility.officialDescription, using: localization))
                },
                accessibilityLabel: text("hades2.facility.title"),
                accessibilityIdentifier: "hades2.facility.selection",
                toolTip: model.rooms.selectedFacility.flatMap {
                    Hades2Presentation.description($0.officialDescription, using: localization)
                } ?? help
            ) { selection in
                if model.canSelectFacility { model.rooms.selectedFacilityID = selection }
            }
            .trainerPicker(
                .rowAction,
                state: model.canSelectFacility ? .interactive : .unavailable
            )
            TrainerShortcutBadgeSlot(text: model.shortcutText(.generateChamberFacility))
            TrainerSecondaryActionButton(
                title: text("hades2.facility.generate"),
                enabled: model.canGenerateFacility(for: .presentation),
                helpText: help,
                accessibilityLabel: text("hades2.facility.title")
            ) { _ = model.generateChamberFacility() }
        }
        .environment(\.trainerActionPause, model.settingPause)
        .trainerGroupedRows()
    }
}
