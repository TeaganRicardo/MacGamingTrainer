import SwiftUI
import TrainerCore

struct Hades2ResourcesSection: View {
    private enum EditField: Hashable {
        case material, moneyMultiplier, resourceMultiplier
    }

    private struct GainMultipliers: Equatable {
        let money: Double
        let resource: Double

        var draftValues: [EditField: String] {
            [
                .moneyMultiplier: Hades2DraftText.compactNumber(money),
                .resourceMultiplier: Hades2DraftText.compactNumber(resource),
            ]
        }
    }

    private struct MaterialSnapshot: Equatable {
        let id: String?
        let count: Double?
        let filteredIDs: [String]
    }

    let model: Hades2TrainerModel
    @Environment(\.trainerTheme) private var theme
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @State private var focusedField: EditField?
    @State private var drafts = TrainerObservedDrafts<EditField>([
        .moneyMultiplier: Hades2DraftText.compactNumber(Hades2MultiplierKey.moneyMultiplier.defaultValue),
        .resourceMultiplier: Hades2DraftText.compactNumber(Hades2MultiplierKey.resourceMultiplier.defaultValue),
    ])
    @State private var selectedMaterial = ""
    @State private var search = ""

    var body: some View {
        TrainerSection(title: text("hades2.section.resourcesAndGathering"), icon: Hades2WorkbenchSection.resources.icon) {
            resourcePanel
            Hades2GatheringPanel(model: model)
            TrainerCheatOneShotRow(
                definition: Hades2CheatCatalog.definition(id: "matureGarden")!,
                tint: model.canMatureGarden(for: .presentation) ? theme.accent : theme.inactive,
                emphasized: model.canMatureGarden(for: .presentation)
            ) {
                TrainerShortcutBadgeSlot(text: model.shortcutText(.matureGarden))
            } actionButton: {
                TrainerSecondaryActionButton(title: text("hades2.garden.matureNow"),
                    enabled: model.canMatureGarden(for: .presentation)) {
                    _ = model.matureGarden()
                }
                .help(text(model.canMatureGarden(for: .presentation) ? "hades2.garden.help" : "hades2.garden.unavailable"))
            }
            .environment(\.trainerActionPause, model.settingPause)
            .trainerGroupedRows()
        }
        .trainerSectionTarget(Hades2WorkbenchSection.resources.id)
        .onChange(of: gainMultipliers, initial: true) { _, values in
            drafts.observe(values.draftValues, focused: focusedField)
        }
        .onChange(of: materialSnapshot, initial: true) { previous, current in
            applyMaterialChanges(from: previous, to: current)
        }
        .onChange(of: model.editGeneration) { _, _ in
            focusedField = nil
            var restored = TrainerObservedDrafts<EditField>(gainMultipliers.draftValues)
            if model.connected { restored[.material] = material.map { Hades2DraftText.number($0.count) } ?? "" }
            if drafts != restored { drafts = restored }
        }
    }

    private func text(_ key: String) -> String {
        localization.string(key)
    }

    private func draft(_ field: EditField) -> Binding<String> {
        $drafts.binding(field)
    }

    private func tracking(_ field: EditField) -> (Bool) -> Void {
        TrainerTextField.editingTracker($focusedField, equals: field)
    }

    private var filtered: [MaterialResource.Definition] {
        model.materialDefinitions.filter {
            $0.id != "Money" && (search.isEmpty || $0.name.localizedCaseInsensitiveContains(search)
                || $0.englishName.localizedCaseInsensitiveContains(search) || $0.id.localizedCaseInsensitiveContains(search))
        }
    }

    private var material: MaterialResource? {
        guard model.connected, filtered.contains(where: { $0.id == selectedMaterial }) else { return nil }
        return model.resources.first { $0.id == selectedMaterial }
    }

    private func resourceGroups(_ options: [MaterialResource.Definition]) -> [TrainerPickerSection<MaterialResource.Definition>] {
        var order: [String] = []
        var groups: [String: [MaterialResource.Definition]] = [:]
        for item in options.sorted(by: { $0.sortOrder < $1.sortOrder }) {
            if groups[item.sectionID] == nil { order.append(item.sectionID) }
            groups[item.sectionID, default: []].append(item)
        }
        return order.enumerated().compactMap { index, id in
            guard let items = groups[id], let item = items.first else { return nil }
            let localizedSection = localization.language == .en ? item.englishSectionTitle : item.sectionTitle
            let title = localizedSection.isEmpty ? text("hades2.resource.sectionDefault") : localizedSection
            return TrainerPickerSection(id: index, title: title, items: items)
        }
    }

    private var gainMultipliers: GainMultipliers {
        GainMultipliers(money: model.moneyMultiplier, resource: model.resourceMultiplier)
    }

    private var materialSnapshot: MaterialSnapshot {
        MaterialSnapshot(id: material?.id, count: material?.count, filteredIDs: filtered.map(\.id))
    }

    private func applyMaterialChanges(from previous: MaterialSnapshot, to current: MaterialSnapshot) {
        if previous.id != current.id {
            drafts[.material] = current.count.map { Hades2DraftText.number($0) } ?? ""
        } else if previous.count != current.count {
            drafts.observe(.material, value: current.count.map { Hades2DraftText.number($0) } ?? "", focused: focusedField)
        }
        if !current.filteredIDs.contains(selectedMaterial) {
            selectedMaterial = search.isEmpty && current.filteredIDs.contains("MetaCurrency")
                ? "MetaCurrency" : (current.filteredIDs.first ?? "")
        }
    }

    private func resourcePopupLabel(_ resource: MaterialResource.Definition, observation: MaterialResource?) -> TrainerPopupLabel {
        let primary = Hades2Presentation.catalogName(
            zhCN: resource.name, en: resource.englishName, language: localization.language,
            fallback: text("hades2.resource.unnamed")
        )
        var suffixes = observation.map { [" · " + Hades2DraftText.number($0.count)] } ?? []
        if observation?.locked == true {
            suffixes.append(" · " + text("hades2.vital.lockedSuffix"))
        }
        return TrainerPopupLabel(primary: primary, mutedSuffixes: suffixes)
    }

    private var resourcePanel: some View {
        let observations = model.connected ? model.resources : []
        let byID = observations.reduce(into: [String: MaterialResource]()) { $0[$1.id] = $1 }
        let label: (MaterialResource.Definition) -> TrainerPopupLabel = {
            resourcePopupLabel($0, observation: byID[$0.id])
        }
        return VStack(alignment: .leading, spacing: theme.sectionSpacing) {
            VStack(spacing: 1) {
                // The two gain multipliers are one family; keep them adjacent so the
                // shared "gain" meaning is visible instead of split around the editor.
                ForEach(Hades2CheatCatalog.multiplierToggleDefinitions) { definition in
                    let isMoney = definition.id == "moneyMultiplierEnabled"
                    let feature = isMoney ? "moneyMultiplier" : "resourceMultiplier"
                    let enabled = isMoney ? model.moneyMultiplierEnabled : model.resourceMultiplierEnabled
                    let field: EditField = isMoney ? .moneyMultiplier : .resourceMultiplier
                    if let toggle = Hades2FeatureKey(rawValue: definition.id) {
                        let shortcut = ShortcutAction(rawValue: definition.shortcutID ?? definition.id)
                        TrainerCheatMultiplierRow(
                            definition: definition,
                            state: model.featurePresentation(toggle, enabled: enabled)
                                .trainerControlState(using: theme, localization: localization),
                            text: draft(field),
                            onCommit: model.textCompletion(.multiplier(feature), localization: localization),
                            onEditingChanged: tracking(field),
                            shortcutText: shortcut.map { model.shortcutText($0) }
                        ) {
                            model.feature(toggle, value: !enabled)
                        }
                    }
                }
            }
            .trainerShortcutBadgeLane(Hades2CheatCatalog.multiplierToggleDefinitions.map { definition in
                definition.shortcutID.flatMap(ShortcutAction.init(rawValue:)).flatMap(model.shortcutText)
            })
            .trainerGroupedRows()
            TrainerResourceEditor(
                title: text("hades2.resource.materials"),
                icon: .crystal,
                search: $search,
                selection: $selectedMaterial,
                amount: draft(.material),
                sections: resourceGroups(filtered),
                enabled: model.presentsMaterialEditor && material != nil,
                preserveDisabledDraft: model.preservesMaterialDraft,
                lock: TrainerResourceLock(locked: material?.locked ?? false) {
                    guard let material else { return }
                    model.lockResource(material.id, locked: !material.locked)
                },
                itemLabel: { label($0).plainText },
                popupItemLabel: label,
                itemDescription: { Hades2Presentation.description($0.officialDescription, using: localization) },
                onEditingChanged: tracking(.material),
                onCommit: model.textCompletion(.resource(selectedMaterial), localization: localization)
            )
            .environment(\.trainerActionPause, model.idlePause)
            .environment(\.trainerUnavailableFieldHelp, model.resourceEditUnavailableReason.map { localization.string($0) })
            .trainerPanel()
        }
        .environment(\.trainerDraftGeneration, model.editGeneration)
    }
}
