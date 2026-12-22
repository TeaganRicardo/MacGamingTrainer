import SwiftUI
import TrainerCore

struct DaveTheDiverItemsSection: View {
    private enum Field: Hashable {
        case rate(DaveGain), item(String)

        var durable: Bool { if case .rate = self { true } else { false } }
    }

    @Environment(\.trainerTheme) private var theme
    @EnvironmentObject private var localization: TrainerLocalizationStore
    let model: DaveTheDiverModel
    @State private var focused: Field?
    @State private var drafts = TrainerObservedDrafts<Field>()
    @State private var selection = ""

    var body: some View {
        let section = DaveTheDiverGameModule.items
        TrainerSection(title: localization.string(section.titleKey), icon: section.icon) {
            VStack(spacing: 1) {
                ForEach(DaveGain.allCases, id: \.self, content: gainRow)
                TrainerCheatToggleRow(
                    definition: DaveTheDiverCheats.keepMaterials, state: state(DaveTheDiverCheats.keepMaterials),
                    shortcutText: model.shortcutText(DaveTheDiverCheats.keepMaterials.id)
                ) { model.toggle(DaveTheDiverCheats.keepMaterials) }
            }
            .trainerShortcutBadgeLane((DaveGain.allCases.map(\.rawValue) + [DaveTheDiverCheats.keepMaterials.id])
                .map { model.shortcutText($0) })
            .trainerGroupedRows()
            editor
        }
        .trainerSectionTarget(section.id)
        .onChange(of: matching.map(\.id), initial: true) { _, visible in
            if !visible.contains(selection) { selection = visible.first ?? "" }
        }
        .trainerObservedDrafts($drafts, observed: readings, focused: focused)
        .trainerResetDrafts($drafts, focus: $focused, on: model.editGeneration, to: readings, preserving: \.durable)
    }

    private var catalog: DaveItem.Catalog? { try? DaveItem.shipped.get() }

    private var matching: [DaveItem] { catalog?.items.filter { $0.matches(model.itemSearch) } ?? [] }

    private var selected: DaveItem? { catalog?.items.first { $0.id == selection } }

    private var readings: [Field: String] {
        var result = [Field: String]()
        for gain in DaveGain.allCases { result[.rate(gain)] = DaveWorkbenchPercent.field(gain).editable(model.rate(gain)) }
        if let selected { result[.item(selected.id)] = model.itemCount(selected).map(String.init) ?? "" }
        return result
    }

    private func state(_ feature: TrainerCheatDefinition) -> TrainerFeatureControlState {
        model.featurePresentation(feature).trainerControlState(using: theme, localization: localization)
    }

    private func gainRow(_ gain: DaveGain) -> some View {
        let feature = DaveTheDiverCheats.gainToggles[gain]!
        let field = DaveWorkbenchPercent.field(gain)
        return TrainerCheatMultiplierRow(
            definition: feature, valueDefinition: gain.rate, field: field, preset: 2, state: state(feature),
            text: $drafts.binding(.rate(gain), default: field.editable(model.rate(gain))),
            onCommit: { model.finishRate(gain, input: $0, localization: localization) },
            onEditingChanged: TrainerTextField.editingTracker($focused, equals: .rate(gain)),
            shortcutText: model.shortcutText(feature.id)
        ) { model.toggle(feature) }
        .environment(\.trainerUnavailableFieldHelp, model.featureReason(feature.id).map { localization.string($0) })
    }

    private var editor: some View {
        let item = selected
        let issue = item.map(model.itemReason) ?? model.storageReason
        let generation = model.editGeneration
        let field = Field.item(item?.id ?? "")
        return TrainerResourceEditor(
            title: localization.string("daveTheDiver.metric.ownedItems"),
            icon: DaveTheDiverGameModule.items.icon,
            search: Bindable(model).itemSearch,
            selection: $selection,
            amount: $drafts.binding(field, default: item.flatMap(model.itemCount).map(String.init) ?? ""),
            sections: sections,
            enabled: item != nil && issue == nil,
            lock: nil,
            itemLabel: { label($0).plainText },
            popupItemLabel: label,
            itemDescription: { "\(groupName($0.group)) · \($0.itemID)" },
            onEditingChanged: TrainerTextField.editingTracker($focused, equals: field),
            onCommit: { input in
                guard let item else { return "" }
                return model.finishItem(item, generation: generation, input: input, localization: localization)
            }
        )
        .environment(\.trainerActionPause, model.hostActionPause)
        .environment(\.trainerDraftGeneration, generation)
        .environment(\.trainerUnavailableFieldHelp, issue.map { localization.string($0) })
        .trainerPanel()
    }

    private var sections: [TrainerPickerSection<DaveItem>] {
        let members = Dictionary(grouping: matching, by: \.group)
        return (catalog?.groups ?? []).enumerated().compactMap { index, group in
            members[group.id].map {
                TrainerPickerSection(id: index, title: DaveItem.name(group.names, localization.language), items: $0)
            }
        }
    }

    private func groupName(_ id: String) -> String {
        catalog?.groups.first { $0.id == id }.map { DaveItem.name($0.names, localization.language) } ?? ""
    }

    private func label(_ item: DaveItem) -> TrainerPopupLabel {
        TrainerPopupLabel(primary: DaveItem.name(item.names, localization.language),
                          mutedSuffixes: [model.itemCount(item).map { " · \($0)" } ?? ""])
    }
}
