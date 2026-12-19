import SwiftUI
import TrainerCore

struct HadesResourcesSection: View {
    let model: HadesTrainerModel
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @Environment(\.trainerTheme) private var theme
    private enum EditField: Hashable {
        case resource(String), feature(HadesFeature)
    }

    @State private var resourceSearch = ""
    @State private var selectedResource = "MetaPoints"
    @State private var focusedField: EditField?
    @State private var drafts = TrainerObservedDrafts<EditField>()

    private static let economyMultipliers: [(HadesFeature, HadesFeature, HadesShortcutAction)] = [
        (.moneyMultiplierEnabled, .moneyMultiplier, .moneyMultiplierEnabled),
        (.resourceMultiplierEnabled, .resourceMultiplier, .resourceMultiplierEnabled),
    ]

    private func text(_ key: String) -> String { localization.string(key) }

    private func featureState(_ feature: HadesFeature) -> TrainerFeatureControlState {
        model.featurePresentation(feature).trainerControlState(using: theme, localization: localization)
    }

    private static let currencyResourceIDs: Set<String> = ["MetaPoints", "Gems", "LockKeys", "GiftPoints"]

    private var filteredResources: [HadesResourceDefinition] {
        model.workbenchDisplay.matchingResources(resourceSearch)
    }

    private func resourceGroups(_ options: [HadesResourceDefinition]) -> [TrainerPickerSection<HadesResourceDefinition>] {
        let currencies = options.filter { Self.currencyResourceIDs.contains($0.id) }
        let bounties = options.filter { !Self.currencyResourceIDs.contains($0.id) }
        var sections: [TrainerPickerSection<HadesResourceDefinition>] = []
        if !currencies.isEmpty {
            sections.append(TrainerPickerSection(id: 0, title: text("hades.resource.group.currencies"), items: currencies))
        }
        if !bounties.isEmpty {
            sections.append(TrainerPickerSection(id: 1, title: text("hades.resource.group.bounties"), items: bounties))
        }
        return sections
    }

    private func repairSelectedResource() {
        if filteredResources.contains(where: { $0.id == selectedResource })
            && (model.balances.resources.isEmpty || model.balances.resources[selectedResource] != nil) {
            return
        }
        selectedResource = filteredResources.first(where: { model.balances.resources[$0.id] != nil })?.id
            ?? filteredResources.first?.id
            ?? ""
    }

    var body: some View {
        TrainerSection(title: text(HadesWorkbenchSection.resources.titleKey),
                       icon: HadesWorkbenchSection.resources.icon) {
            VStack(spacing: 1) {
                ForEach(Self.economyMultipliers, id: \.0.id) { toggle, multiplier, shortcut in
                    TrainerCheatMultiplierRow(
                        definition: toggle.cheatDefinition,
                        valueDefinition: multiplier.cheatDefinition,
                        field: HadesWorkbenchPercent.fields[multiplier.rawValue]!, preset: multiplier.neutralValue,
                        reset: model.workbenchMultiplierReset(multiplier, editing: focusedField != nil, localization: localization),
                        state: featureState(toggle),
                        text: draft(.feature(multiplier)),
                        onCommit: model.workbenchCompletion(.feature(multiplier), localization: localization),
                        onEditingChanged: TrainerTextField.editingTracker(
                            $focusedField, equals: .feature(multiplier)
                        ),
                        shortcutText: model.shortcutText(shortcut)
                    ) {
                        model.setFeature(toggle, value: !model.settings.isEnabled(toggle))
                    }
                    .environment(\.trainerDraftGeneration, model.profileDraftGeneration)
                    .environment(\.trainerUnavailableFieldHelp,
                        model.intentUnavailableReason.map { localization.string($0) })
                }
            }
            .trainerShortcutBadgeLane(Self.economyMultipliers.map { model.shortcutText($0.2) })
            .trainerGroupedRows()

            let observedLocks = model.resourcesReady ? model.balances.resourceLocks : [:]
            let selectedLocked = observedLocks[selectedResource] != nil
            TrainerResourceEditor(
                title: text("hades.resources"),
                icon: HadesResourceIcon.icon(for: selectedResource),
                search: $resourceSearch,
                selection: $selectedResource,
                amount: draft(.resource(selectedResource)),
                sections: resourceGroups(filteredResources),
                enabled: model.resourceEditorPresentationReason == nil,
                preserveDisabledDraft: model.preservesResourceDraft,
                lock: TrainerResourceLock(locked: selectedLocked) {
                    guard !selectedResource.isEmpty else { return }
                    model.lockResource(selectedResource, locked: !selectedLocked)
                },
                itemLabel: { $0.name(language: localization.language.rawValue) },
                popupItemLabel: { resource in
                    let countText = model.balances.resources[resource.id].map { " · \(HadesTrainerModel.displayText($0))" } ?? ""
                    let lockText = observedLocks[resource.id] != nil ? " · " + text("hades.vital.lockedSuffix") : ""
                    return TrainerPopupLabel(primary: resource.name(language: localization.language.rawValue), mutedSuffixes: [countText, lockText])
                },
                itemDescription: { HadesDescription.tooltip($0.descriptions, using: localization) },
                onEditingChanged: TrainerTextField.editingTracker(
                    $focusedField, equals: .resource(selectedResource)
                ),
                onCommit: model.workbenchCompletion(.resource(selectedResource), localization: localization)
            )
            .environment(\.trainerUnavailableFieldHelp,
                localization.string(model.resourceEditorPresentationReason ?? HadesTrainerModel.workbenchUnavailable))
            .environment(\.trainerDraftGeneration, runtimeDraftGeneration)
            .environment(\.trainerActionPause, model.settingPause)
            .trainerPanel()
            .onAppear { repairSelectedResource() }
            .onChange(of: resourceSearch) { _, _ in repairSelectedResource() }
            .onChange(of: model.balances.resources.keys.sorted()) { _, _ in repairSelectedResource() }

            // Hades I's resource-gain action remains game-owned and visible.
            HadesGatheringPanel(model: model)
        }
        .trainerSectionTarget(HadesWorkbenchSection.resources.id)
        .trainerObservedDrafts($drafts, observed: observedRuntimeDrafts, focused: model.connected && model.resourcesReady ? focusedField : nil)
        .trainerObservedDrafts($drafts, observed: observedFeatureDrafts, focused: focusedField)
        .trainerResetDrafts($drafts, focus: $focusedField, on: resourceDraftGeneration, to: observedRuntimeDrafts) {
            if case .feature = $0 { return true }
            return false
        }
        .trainerResetDrafts(
            $drafts, focus: $focusedField, on: model.profileDraftGeneration,
            to: observedRuntimeDrafts.merging(observedFeatureDrafts) { _, feature in feature }
        )
    }

    private var observedRuntimeDrafts: [EditField: String] {
        guard !selectedResource.isEmpty else { return [:] }
        return [.resource(selectedResource): model.balances.resources[selectedResource].map(HadesTrainerModel.displayText) ?? ""]
    }

    private var observedFeatureDrafts: [EditField: String] {
        Dictionary(uniqueKeysWithValues: Self.economyMultipliers.map { _, feature, _ in
            (.feature(feature), HadesWorkbenchPercent.fields[feature.rawValue]!.editable(model.settings.number(feature)))
        })
    }

    private var resourceDraftGeneration: UInt64 {
        model.resourceDraftGeneration(for: selectedResource)
    }

    private var runtimeDraftGeneration: UInt64 {
        resourceDraftGeneration &+ model.profileDraftGeneration
    }

    private func draft(_ field: EditField) -> Binding<String> {
        $drafts.binding(field)
    }
}
