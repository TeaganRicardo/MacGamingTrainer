import SwiftUI
import TrainerCore

struct DeadCellsEquipmentSection: View {
    @Bindable var model: DeadCellsModel
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @Environment(\.trainerTheme) private var theme
    @State private var selectedSlot: String?

    var body: some View {
        let section = DeadCellsWorkbenchSection.equipment
        let planned = DeadCellsPlannedFunctions.self
        TrainerSection(title: text(section.titleKey), icon: section.icon) {
            VStack(spacing: 1) {
                equippedSlot
                TrainerEmptyState(text: text("deadcells.feature.equipment.equippedUnavailable"))
                DeadCellsPlannedActionRow(model: model, function: planned.gearLevel) {
                    levelField(id: "equipment.edit.level", reason: reason(planned.gearLevel))
                }
                editChoice(planned.quality, labelKey: planned.quality.titleKey)
                DeadCellsPlannedActionRow(model: model, function: planned.makeLegendary)
                editChoice(planned.setModifier, labelKey: "deadcells.feature.modifier")
                DeadCellsPlannedActionRow(model: model, function: planned.reforge)
            }
            .trainerGroupedRows()
            replacementPanel
            VStack(spacing: 1) {
                editChoice(planned.wearOutfit, labelKey: planned.wearOutfit.titleKey)
                editChoice(planned.wearHead, labelKey: planned.wearHead.titleKey)
            }
            .trainerGroupedRows()
        }
        .trainerSectionTarget(section.id)
    }

    private var slotTitle: String {
        selectedSlot.map { text($0) } ?? text("deadcells.feature.equipment.chooseSlot")
    }

    private var equippedSlot: some View {
        let title = text("deadcells.feature.equipment.equippedSlot")
        return TrainerLabeledControlRow(
            title: title, icon: TrainerSemanticIcon.Section.inventory, tint: theme.accent, emphasized: true
        ) {
            TrainerNestedPopupButton(
                title: TrainerPopupLabel(primary: slotTitle),
                entries: DeadCellsPlannedFunctions.slots.map { key in
                    .item(id: key, label: TrainerPopupLabel(primary: text(key)),
                          enabled: true, selected: key == selectedSlot)
                },
                accessibilityLabel: title,
                accessibilityIdentifier: "deadcells.equipment.equippedSlot"
            ) { selectedSlot = $0 }
            .trainerPicker(.rowValue)
        }
    }

    private var replacementPanel: some View {
        let planned = DeadCellsPlannedFunctions.self
        let function = planned.acquireEquipment
        let detail = reason(function)
        return TrainerAcquisitionPanel(
            title: text(function.titleKey), icon: function.icon, search: $model.equipmentSearch,
            searchPlaceholder: text("deadcells.feature.acquireEquipment.search"),
            clearLabel: localization.localized("host.search.clear")
        ) {
            EmptyView()
        } rows: {
            VStack(alignment: .leading, spacing: theme.sectionSpacing) {
                TrainerEmptyState(text: text("deadcells.feature.acquireEquipment.empty"))
                    .help(detail)
                VStack(spacing: 1) {
                    replacementRow(planned.gearLevel.titleKey, icon: planned.gearLevel.icon, detail: detail) {
                        levelField(id: "acquireEquipment.level", reason: detail)
                    }
                    replacementRow(planned.quality.titleKey, icon: planned.quality.icon, detail: detail) {
                        DeadCellsPlannedPicker(labelKey: planned.quality.titleKey,
                            identifier: "acquireEquipment.quality", role: .rowValue, reason: detail, emptyTitle: "—")
                    }
                    replacementRow("deadcells.feature.modifier", icon: planned.setModifier.icon, detail: detail) {
                        DeadCellsPlannedPicker(labelKey: "deadcells.feature.modifier",
                            identifier: "acquireEquipment.modifier", role: .rowValue, reason: detail, emptyTitle: "—")
                    }
                    replacementRow("deadcells.feature.equipment.replaceIn", icon: function.icon, detail: detail) {
                        Text(slotTitle).foregroundStyle(.secondary)
                        TrainerSecondaryActionButton(
                            title: text("deadcells.feature.equipment.replace"), enabled: false,
                            helpText: detail, accessibilityLabel: text(function.titleKey)
                        ) {}
                    }
                }
                .trainerGroupedRows()
            }
        }
    }

    private func replacementRow<Control: View>(
        _ key: String, icon: String, detail: String, @ViewBuilder control: () -> Control
    ) -> some View {
        TrainerLabeledControlRow(title: text(key), icon: icon, tint: theme.inactive,
                                 emphasized: false, helpText: detail, controls: control)
    }

    private func editChoice(_ function: DeadCellsPlannedFunction, labelKey: String) -> some View {
        DeadCellsPlannedActionRow(model: model, function: function) {
            DeadCellsPlannedPicker(labelKey: labelKey, identifier: "\(function.id).choice",
                                   role: .rowAction, reason: reason(function), emptyTitle: "—")
        }
    }

    private func levelField(id: String, reason: String) -> some View {
        TrainerNumberField(text: .constant(""), placeholder: "—",
                           accessibilityLabel: text(DeadCellsPlannedFunctions.gearLevel.titleKey),
                           accessibilityIdentifier: "deadcells.\(id)", width: theme.inlineFieldWidth,
                           enabled: false)
            .help(reason)
    }

    private func reason(_ function: DeadCellsPlannedFunction) -> String { localization.string(function.reason) }
    private func text(_ key: String) -> String { localization.string(key) }
}
