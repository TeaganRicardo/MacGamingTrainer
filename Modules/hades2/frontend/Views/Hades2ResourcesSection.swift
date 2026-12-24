import SwiftUI
import TrainerCore

struct Hades2ResourcesSection: View {
    private enum EditField: Hashable {
        case material, moneyMultiplier, resourceMultiplier
    }

    private static let moneyPercent = Hades2WorkbenchPercent.factors[.moneyMultiplier]!
    private static let resourcePercent = Hades2WorkbenchPercent.factors[.resourceMultiplier]!

    private struct GainMultipliers: Equatable {
        let money: Double
        let resource: Double

        var draftValues: [EditField: String] {
            [
                .moneyMultiplier: moneyPercent.editable(money),
                .resourceMultiplier: resourcePercent.editable(resource),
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
        .moneyMultiplier: Self.moneyPercent.editable(Hades2MultiplierKey.moneyMultiplier.defaultValue),
        .resourceMultiplier: Self.resourcePercent.editable(Hades2MultiplierKey.resourceMultiplier.defaultValue),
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
                    enabled: model.canMatureGarden(for: .presentation),
                    accessibilityLabel: text("hades2.garden.title") + ", " + text("hades2.garden.matureNow")) {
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
        model.materials.display.matching(search, connected: model.connected, observed: model.materials.resources)
    }

    private var material: MaterialResource? {
        guard model.connected, filtered.contains(where: { $0.id == selectedMaterial }) else { return nil }
        return model.materials.resources.first { $0.id == selectedMaterial }
    }

    private func resourceGroups(_ options: [MaterialResource.Definition]) -> [TrainerPickerSection<MaterialResource.Definition>] {
        model.materials.display.groups(options, language: localization.language,
                                     fallback: text("hades2.resource.sectionDefault")).enumerated().map { index, group in
            TrainerPickerSection(id: index, title: group.title, items: group.items)
        }
    }

    private var gainMultipliers: GainMultipliers {
        GainMultipliers(money: model.settings.moneyMultiplier, resource: model.settings.resourceMultiplier)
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
        let observations = model.connected ? model.materials.resources : []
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
                    let feature: Hades2MultiplierKey = isMoney ? .moneyMultiplier : .resourceMultiplier
                    let enabled = isMoney ? model.settings.moneyMultiplierEnabled : model.settings.resourceMultiplierEnabled
                    let field: EditField = isMoney ? .moneyMultiplier : .resourceMultiplier
                    if let toggle = Hades2FeatureKey(rawValue: definition.id) {
                        let shortcut = ShortcutAction(rawValue: definition.shortcutID ?? definition.id)
                        TrainerCheatMultiplierRow(
                            definition: definition,
                            valueDefinition: Hades2CheatCatalog.definition(id: feature.rawValue)!,
                            field: isMoney ? Self.moneyPercent : Self.resourcePercent, preset: feature.defaultValue,
                            state: model.featurePresentation(toggle, enabled: enabled)
                                .trainerControlState(using: theme, localization: localization),
                            text: draft(field),
                            onCommit: model.textCompletion(.multiplier(feature.rawValue), localization: localization),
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
