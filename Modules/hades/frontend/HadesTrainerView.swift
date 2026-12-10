import AppKit
import SwiftUI
import TrainerCore

struct HadesTrainerView: View {
    private enum EditField: Hashable {
        case value(HadesHeroValue)
        case feature(HadesFeature)
        case resource(String)

        var isRuntimeOwned: Bool {
            switch self {
            case .value, .resource: true
            case .feature: false
            }
        }
    }

    @ObservedObject var model: HadesTrainerModel
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @Environment(\.trainerTheme) private var theme
    @State private var gameSpeedInput = "1.0"
    @State private var gameSpeedPreview: Double?
    @State private var gameSpeedEditing = false
    @State private var resourceSearch = ""
    @State private var selectedResource = "MetaPoints"
    @State private var focusedField: EditField?
    @State private var drafts = TrainerObservedDrafts<EditField>()

    private static let heroValues: [HadesHeroValue] = [.health, .maxHealth, .money, .rerolls, .godGauge]
    private static let multipliers = HadesFeature.allCases.filter {
        !$0.isToggle && $0 != .gameSpeed && $0 != .moneyMultiplier && $0 != .resourceMultiplier
    }
    private static let economyMultipliers: [(HadesFeature, HadesFeature, HadesShortcutAction)] = [
        (.moneyMultiplierEnabled, .moneyMultiplier, .moneyMultiplierEnabled),
        (.resourceMultiplierEnabled, .resourceMultiplier, .resourceMultiplierEnabled),
    ]

    private func text(_ key: String) -> String { localization.string(key) }

    private func featureState(_ feature: HadesFeature) -> TrainerFeatureControlState {
        model.featurePresentation(feature).trainerControlState(using: theme, localization: localization)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: theme.pageSpacing) {
            runDataSection.trainerSectionTarget(HadesWorkbenchSection.values.id)
            commonSection.trainerSectionTarget(HadesWorkbenchSection.common.id)
            boonsSection.trainerSectionTarget(HadesWorkbenchSection.boons.id)
            resourcesSection.trainerSectionTarget(HadesWorkbenchSection.resources.id)
            HadesRoomsPanel(model: model).trainerSectionTarget(HadesWorkbenchSection.rooms.id)
            managementSection.trainerSectionTarget(HadesWorkbenchSection.management.id)
        }
        .sheet(isPresented: $model.shortcutSettingsPresented) { HadesShortcutSettingsView(model: model) }
        .sheet(isPresented: $model.profilesPresented) { HadesProfileManagerView(model: model) }
        .sheet(isPresented: $model.diagnosticsPresented) { HadesDiagnosticsView(model: model) }
        .background {
            TrainerGamePageVisibilityObserver { visible in
                if !visible {
                    // Unchanged writes would still redraw the whole page.
                    if model.shortcutSettingsPresented { model.shortcutSettingsPresented = false }
                    if model.profilesPresented { model.profilesPresented = false }
                    if model.diagnosticsPresented { model.diagnosticsPresented = false }
                }
            }
        }
        .trainerObservedDrafts($drafts, observed: observedRuntimeDrafts, focused: focusedRuntimeDraft)
        .trainerObservedDrafts($drafts, observed: observedFeatureDrafts, focused: focusedField)
        .onChange(of: model.runtimeOwnerGeneration) { _, _ in
            // Native retirement ends the editor, not the text it already wrote
            // to its binding. Reproject live text even if the observation is equal.
            var next = observedRuntimeDrafts
            for (field, text) in drafts.values where !field.isRuntimeOwned {
                next[field] = text
            }
            drafts.reset(to: next)
            if focusedField?.isRuntimeOwned == true { focusedField = nil }
        }
        .onChange(of: model.profileDraftGeneration) { _, _ in
            drafts.reset(to: observedRuntimeDrafts.merging(observedFeatureDrafts) { _, feature in feature })
            focusedField = nil
        }
    }

    private var runtimeDraftGeneration: UInt64 {
        model.runtimeOwnerGeneration &+ model.profileDraftGeneration
    }

    private var focusedRuntimeDraft: EditField? {
        switch focusedField {
        case .value:
            return model.connected && model.heroReady ? focusedField : nil
        case .resource:
            return model.connected && model.resourcesReady ? focusedField : nil
        case .feature, nil:
            return nil
        }
    }

    private var observedRuntimeDrafts: [EditField: String] {
        var observed: [EditField: String] = [:]
        for value in Self.heroValues {
            observed[.value(value)] = model.observed(value).map(HadesTrainerModel.displayText) ?? ""
        }
        if !selectedResource.isEmpty {
            observed[.resource(selectedResource)] = model.resources[selectedResource].map(HadesTrainerModel.displayText) ?? ""
        }
        return observed
    }

    private var observedFeatureDrafts: [EditField: String] {
        var observed: [EditField: String] = [:]
        for feature in HadesFeature.allCases where !feature.isToggle && feature != .gameSpeed {
            observed[.feature(feature)] = HadesTrainerModel.displayText(model.number(feature))
        }
        return observed
    }

    private func draft(_ field: EditField) -> Binding<String> {
        $drafts.binding(field)
    }

    /// Hero-owned value edits retain the Hero observed when editing began.
    /// Permanent resource edits commit against the loaded save. Both kinds of
    /// live draft expire when the runtime retires those owners, even at the same PID.
    private func completing(_ edit: HadesTextEdit) -> (TrainerTextField.Completion) -> String {
        let target = model.target
        let generation = model.runtimeOwnerGeneration
        let profileGeneration = model.profileDraftGeneration
        return { draft in
            model.completeTextEdit(edit, text: draft.text, changed: draft.changed, target: target,
                                   runtimeOwnerGeneration: generation,
                                   profileDraftGeneration: profileGeneration) { key in
                _ = draft.rejected(message: text(key))
            }
        }
    }

    private var runDataSection: some View {
        TrainerSection(
            title: text(HadesWorkbenchSection.values.titleKey),
            icon: HadesWorkbenchSection.values.icon
        ) {
            TrainerDisclosureButton(isExpanded: $model.numericControlsExpanded,
                expandTitle: text("hades.section.expand"), collapseTitle: text("hades.section.collapse"))
                .accessibilityIdentifier("hades.numericDisclosure")
        } content: {
            let observesHero = model.connected && model.heroReady
            VStack(spacing: 0) {
                TrainerMetricGrid {
                    TrainerVitalMetricCard(
                        title: text("hades.health"), icon: TrainerSemanticIcon.Concept.vitality, tint: .pink,
                        current: draft(.value(.health)), maximum: draft(.value(.maxHealth)),
                        focus: $focusedField, currentField: .value(.health),
                        onCurrentCommit: completing(.value(.health)),
                        onMaximumCommit: completing(.value(.maxHealth)),
                        maximumField: .value(.maxHealth),
                        locked: observesHero && model.healthLocked, editable: model.canMutate,
                        onLock: { model.lockHealth(!model.healthLocked) }
                    )
                    TrainerAmountMetricCard(
                        title: text("hades.money"), icon: TrainerSemanticIcon.Concept.currency, tint: .yellow,
                        text: draft(.value(.money)), focus: $focusedField, focusValue: .value(.money),
                        locked: observesHero && model.moneyLocked, editable: model.canMutate,
                        lockEnabled: !model.isEnabled(.infiniteMoney),
                        onLock: { model.lockMoney(!model.moneyLocked) },
                        onCommit: completing(.value(.money))
                    )
                    TrainerAmountMetricCard(
                        title: text("hades.rerolls"), icon: TrainerSemanticIcon.Concept.randomize, tint: theme.accent,
                        text: draft(.value(.rerolls)), focus: $focusedField, focusValue: .value(.rerolls),
                        locked: observesHero && model.rerollsLocked, editable: model.canMutate,
                        lockEnabled: !model.isEnabled(.infiniteRerolls),
                        onLock: { model.lockRerolls(!model.rerollsLocked) },
                        onCommit: completing(.value(.rerolls))
                    )
                    // God Gauge has no fixed lock: Full God Gauge covers it.
                    TrainerCounterMetricCard(
                        title: text("hades.godGauge"), icon: HadesWorkbenchIcon.godGauge, tint: theme.accent,
                        text: draft(.value(.godGauge)), focus: $focusedField, focusValue: .value(.godGauge),
                        detail: nil, onCommit: completing(.value(.godGauge)), editable: model.canMutate
                    )
                }
                .environment(\.trainerDraftGeneration, runtimeDraftGeneration)
                .environment(\.trainerUnavailableFieldHelp, model.liveEditUnavailableReason.map { localization.string($0) })
                TrainerDisclosure(isExpanded: model.numericControlsExpanded) {
                    TrainerMetricGrid {
                        ForEach(Self.multipliers) { feature in
                            // Native units: multipliers are ×, additional dashes a count.
                            TrainerCheatMultiplierCard(
                                definition: feature.cheatDefinition,
                                text: draft(.feature(feature)), focus: $focusedField, focusValue: .feature(feature),
                                suffix: feature == .dashBonus ? "" : "×", editable: model.canEditIntent,
                                onCommit: completing(.feature(feature))
                            )
                            .environment(\.trainerUnavailableFieldHelp,
                                model.intentUnavailableReason.map { localization.string($0) })
                        }
                    }
                    .environment(\.trainerDraftGeneration, model.profileDraftGeneration)
                    .padding(.top, 12)
                }
            }
        }
    }

    private var commonSection: some View {
        TrainerSection(title: text(HadesWorkbenchSection.common.titleKey),
                       icon: HadesWorkbenchSection.common.icon) {
            VStack(spacing: 1) {
                ForEach(HadesFeature.allCases.filter {
                    $0.isToggle && $0 != .boonRarityEnabled
                        && $0 != .moneyMultiplierEnabled && $0 != .resourceMultiplierEnabled
                }) { feature in
                    TrainerCheatToggleRow(
                        definition: feature.cheatDefinition,
                        state: featureState(feature),
                        shortcutText: HadesShortcutAction(rawValue: feature.rawValue).map(model.shortcutText)
                    ) {
                        model.setFeature(feature, value: !model.isEnabled(feature))
                    }
                }
            }
            .trainerGroupedRows()
            gameSpeedPanel
        }
    }

    private var gameSpeedMapping: TrainerSliderMapping {
        TrainerTimeWarpRow.defaultMapping
    }

    private func speedNumber(_ value: Double) -> String { String(format: "%.1f", value) }

    private var gameSpeedInputBinding: Binding<String> {
        let generation = model.gameSpeedDraftGeneration
        return Binding(
            get: { gameSpeedPreview.map(speedNumber) ?? gameSpeedInput },
            set: { value in
                guard generation == model.gameSpeedDraftGeneration else { return }
                gameSpeedPreview = nil
                gameSpeedInput = value
            }
        )
    }

    var gameSpeedSliderValue: Binding<Double> {
        let generation = model.gameSpeedDraftGeneration
        return Binding(
            get: {
                guard let value = Double(gameSpeedInput), value.isFinite else {
                    return model.number(.gameSpeed)
                }
                return value
            },
            set: { value in
                // A gesture that ends before the old row is dismantled still
                // belongs to the profile and process it started with.
                guard generation == model.gameSpeedDraftGeneration else { return }
                gameSpeedPreview = nil
                gameSpeedInput = speedNumber(value)
                model.setFeature(.gameSpeed, value: (value * 10).rounded() / 10)
            }
        )
    }

    private var gameSpeedPanel: some View {
        let definition = HadesFeature.gameSpeed.cheatDefinition
        let title = definition.label.resolve(using: localization)
        let generation = model.gameSpeedDraftGeneration
        let unavailableHelp = model.intentUnavailableReason.map { localization.string($0) }
        let help = unavailableHelp ?? localization.localized("host.timeWarp.hint")
        return TrainerTimeWarpRow(
            title: title,
            icon: definition.icon,
            helpText: help,
            input: gameSpeedInputBinding,
            sliderValue: gameSpeedSliderValue,
            mapping: gameSpeedMapping,
            placeholder: "1.0",
            accessibilityLabel: title,
            accessibilityHint: help,
            enabled: model.canEditIntent,
            emphasized: model.canEditIntent,
            decreaseShortcut: model.shortcutText(.decreaseGameSpeed),
            increaseShortcut: model.shortcutText(.increaseGameSpeed),
            onEditingChanged: { active in
                guard generation == model.gameSpeedDraftGeneration else { return }
                gameSpeedEditing = active
                if !active { gameSpeedPreview = nil }
            },
            onCommit: { completed in
                guard completed.changed else { return completed.text }
                guard generation == model.gameSpeedDraftGeneration else {
                    return speedNumber(model.number(.gameSpeed))
                }
                guard let value = Double(completed.text), value.isFinite, (0...10).contains(value) else {
                    model.rejectInvalidValue()
                    return completed.rejected(message: text("hades.error.invalidValue"))
                }
                let normalized = speedNumber((value * 10).rounded() / 10)
                gameSpeedInput = normalized
                model.setFeature(.gameSpeed, value: (value * 10).rounded() / 10)
                return normalized
            },
            onPreviewValue: { preview in
                guard generation == model.gameSpeedDraftGeneration else { return }
                gameSpeedPreview = preview
                if preview == nil && !gameSpeedEditing {
                    gameSpeedInput = speedNumber(model.number(.gameSpeed))
                }
            }
        )
        .id(generation)
        .environment(\.trainerDraftGeneration, generation)
        .onChange(of: generation) { _, _ in
            gameSpeedEditing = false
            gameSpeedPreview = nil
            gameSpeedInput = speedNumber(model.number(.gameSpeed))
        }
        .environment(\.trainerUnavailableFieldHelp, unavailableHelp)
        .onChange(of: model.number(.gameSpeed), initial: true) { _, value in
            if !gameSpeedEditing && gameSpeedPreview == nil { gameSpeedInput = speedNumber(value) }
        }
    }

    private var boonRarityPanel: some View {
        let definition = HadesFeature.boonRarityEnabled.cheatDefinition
        let title = definition.label.resolve(using: localization)
        let controlState = featureState(.boonRarityEnabled)
        let forceReason = model.forcedRarityUnavailableReason
        let forceHelp = forceReason.map { localization.string($0) } ?? ""
        return TrainerLabeledControlRow(
            title: title,
            icon: definition.icon,
            tint: controlState.indicatorColor,
            emphasized: controlState.isOn,
            opacity: controlState.opacity,
            helpText: definition.help?.resolve(using: localization) ?? ""
        ) {
            HStack(spacing: 8) {
                TrainerCheckboxControl(
                    title: text("hades.rarity.forceLegendary"),
                    isOn: model.effectiveBoonForceLegendary,
                    enabled: forceReason == nil,
                    onChange: model.setBoonForceLegendary
                )
                .help(forceHelp)
                .fixedSize(horizontal: true, vertical: false)
                .accessibilityIdentifier("hades.feature.forceLegendary")
                TrainerCheckboxControl(
                    title: text("hades.rarity.forceDuo"),
                    isOn: model.effectiveBoonForceDuo,
                    enabled: forceReason == nil,
                    onChange: model.setBoonForceDuo
                )
                .help(forceHelp)
                .fixedSize(horizontal: true, vertical: false)
                .accessibilityIdentifier("hades.feature.forceDuo")
            }
            Picker(text("hades.minimumRarity"), selection: Binding(
                get: { model.effectiveBoonRarityTarget },
                set: model.setBoonRarityTarget
            )) {
                ForEach(["Common", "Rare", "Epic", "Heroic"], id: \.self) { rarity in
                    Text(text("hades.rarity.\(rarity)")).tag(rarity)
                }
            }
            .labelsHidden()
            .trainerPicker(.compactValue, state: model.canEditIntent ? .interactive : .unavailable)
            .help(model.intentUnavailableReason.map { localization.string($0) } ?? "")
            TrainerShortcutBadgeSlot(text: model.shortcutText(.boonRarityEnabled))
            TrainerToggleControl(
                title: title,
                isOn: model.isEnabled(.boonRarityEnabled),
                enabled: controlState.isInteractive,
                helpText: controlState.helpText,
                tint: controlState.indicatorColor,
                onChange: { model.setFeature(.boonRarityEnabled, value: $0) }
            )
        }
        .trainerGroupedRows()
    }

    private var boonsSection: some View {
        TrainerSection(title: text(HadesWorkbenchSection.boons.titleKey),
                       icon: HadesWorkbenchSection.boons.icon) {
            boonRarityPanel
            HadesCurrentTraitsPanel(model: model)
            TrainerLabeledControlRow(
                title: text("hades.purgingPool"),
                icon: HadesWorkbenchIcon.purge,
                tint: model.canOpenSellTraitsAction ? theme.accent : theme.inactive,
                emphasized: model.canOpenSellTraitsAction
            ) {
                TrainerShortcutBadgeSlot(text: model.shortcutText(.openSellTraits))
                TrainerSecondaryActionButton(
                    title: text("hades.open"),
                    enabled: model.canOpenSellTraitsAction,
                    widthRole: .compactRow,
                    helpText: model.shortcutUnavailableReason(.openSellTraits).map { localization.string($0) }
                ) { _ = model.openSellTraits() }
            }
            .trainerGroupedRows()
            HadesCatalogView(model: model)
        }
    }

    /// Permanent resource identities and official bilingual labels, copied from
    /// the supported Hades I catalog for the brief interval before it loads.
    /// Once loaded, the catalog itself remains the terminology authority.
    private static let permanentResourceFallbacks: [HadesResourceDefinition] = [
        .init(id: "MetaPoints", names: ["zh-CN": "黑暗", "en": "Darkness"]),
        .init(id: "Gems", names: ["zh-CN": "宝石", "en": "Gemstones"]),
        .init(id: "LockKeys", names: ["zh-CN": "冥府钥匙", "en": "Chthonic Key"]),
        .init(id: "GiftPoints", names: ["zh-CN": "蜜露", "en": "Nectar"]),
        .init(id: "SuperGems", names: ["zh-CN": "钻石", "en": "Diamonds"]),
        .init(id: "SuperGiftPoints", names: ["zh-CN": "仙酒", "en": "Ambrosia"]),
        .init(id: "SuperLockKeys", names: ["zh-CN": "泰坦之血", "en": "Titan Blood"]),
    ]

    /// All seven native resources always have independently visible edit rows.
    /// The catalog may arrive after the disconnected UI was first rendered.
    private static let currencyResourceIDs: Set<String> = ["MetaPoints", "Gems", "LockKeys", "GiftPoints"]

    private var permanentResources: [HadesResourceDefinition] {
        let loaded = model.resourceCatalog.reduce(into: [String: HadesResourceDefinition]()) { result, entry in
            result[entry.id] = entry
        }
        return Self.permanentResourceFallbacks.map { loaded[$0.id] ?? $0 }
    }

    private var filteredResources: [HadesResourceDefinition] {
        permanentResources.filter { resource in
            resourceSearch.isEmpty
                || resource.id.localizedCaseInsensitiveContains(resourceSearch)
                || resource.names.values.contains { $0.localizedCaseInsensitiveContains(resourceSearch) }
        }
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
            && (model.resources.isEmpty || model.resources[selectedResource] != nil) {
            return
        }
        selectedResource = filteredResources.first(where: { model.resources[$0.id] != nil })?.id
            ?? filteredResources.first?.id
            ?? ""
    }

    private var resourcesSection: some View {
        TrainerSection(title: text(HadesWorkbenchSection.resources.titleKey),
                       icon: HadesWorkbenchSection.resources.icon) {
            VStack(spacing: 1) {
                ForEach(Self.economyMultipliers, id: \.0.id) { toggle, multiplier, shortcut in
                    TrainerCheatMultiplierRow(
                        definition: toggle.cheatDefinition,
                        state: featureState(toggle),
                        text: draft(.feature(multiplier)),
                        onCommit: completing(.feature(multiplier)),
                        onEditingChanged: TrainerTextField.editingTracker(
                            $focusedField, equals: .feature(multiplier)
                        ),
                        shortcutText: model.shortcutText(shortcut)
                    ) {
                        model.setFeature(toggle, value: !model.isEnabled(toggle))
                    }
                    .environment(\.trainerDraftGeneration, model.profileDraftGeneration)
                    .environment(\.trainerUnavailableFieldHelp,
                        model.intentUnavailableReason.map { localization.string($0) })
                }
            }
            .trainerShortcutBadgeLane(Self.economyMultipliers.map { model.shortcutText($0.2) })
            .trainerGroupedRows()

            let observedLocks = model.resourcesReady ? model.resourceLocks : [:]
            let selectedLocked = observedLocks[selectedResource] != nil
            TrainerResourceEditor(
                title: text("hades.resources"),
                icon: TrainerSemanticIcon.Concept.item,
                search: $resourceSearch,
                selection: $selectedResource,
                amount: draft(.resource(selectedResource)),
                sections: resourceGroups(filteredResources),
                enabled: model.resourceEditorUnavailableReason == nil,
                preserveDisabledDraft: model.preservesResourceDraft,
                lock: TrainerResourceLock(locked: selectedLocked) {
                    guard !selectedResource.isEmpty else { return }
                    model.lockResource(selectedResource, locked: !selectedLocked)
                },
                itemLabel: { $0.name(language: localization.language.rawValue) },
                popupItemLabel: { resource in
                    let countText = model.resources[resource.id].map { " · \(HadesTrainerModel.displayText($0))" } ?? ""
                    let lockText = observedLocks[resource.id] != nil ? " · " + text("hades.vital.lockedSuffix") : ""
                    return TrainerPopupLabel(primary: resource.name(language: localization.language.rawValue), mutedSuffixes: [countText, lockText])
                },
                itemDescription: { HadesDescription.tooltip($0.descriptions, using: localization) },
                onEditingChanged: TrainerTextField.editingTracker(
                    $focusedField, equals: .resource(selectedResource)
                ),
                onCommit: completing(.resource(selectedResource))
            )
            .environment(\.trainerUnavailableFieldHelp,
                model.resourceEditorUnavailableReason.map { localization.string($0) })
            .environment(\.trainerDraftGeneration, runtimeDraftGeneration)
            .trainerPanel()
            .onAppear { repairSelectedResource() }
            .onChange(of: resourceSearch) { _, _ in repairSelectedResource() }
            .onChange(of: model.resources.keys.sorted()) { _, _ in repairSelectedResource() }

            // Hades I's resource-gain action remains game-owned and visible.
            HadesGatheringPanel(model: model)
        }
    }

    private var managementSection: some View {
        TrainerSection(title: text(HadesWorkbenchSection.management.titleKey),
                       icon: HadesWorkbenchSection.management.icon) {
            HadesManagementUtilities()
        }
    }
}

private struct HadesCatalogView: View {
    @ObservedObject var model: HadesTrainerModel
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @Environment(\.trainerTheme) private var theme
    @State private var source = ""

    private struct SourceGroup: Identifiable {
        let id: String
        let kind: String
        let entries: [HadesCatalogEntry]
    }

    private var sourceGroups: [SourceGroup] {
        let kinds = ["boon", "hammer", "temporary", "special", "keepsake", "companion"]
        return Dictionary(grouping: model.filteredExactAcquisitionTraits, by: \.presentationSourceID).map { id, entries in
            SourceGroup(id: id, kind: entries[0].kind, entries: entries)
        }.sorted { lhs, rhs in
            let left = kinds.firstIndex(of: lhs.kind) ?? kinds.count
            let right = kinds.firstIndex(of: rhs.kind) ?? kinds.count
            if left != right { return left < right }
            return lhs.id.localizedStandardCompare(rhs.id) == .orderedAscending
        }
    }

    private var selectedGroup: SourceGroup? {
        let groups = sourceGroups
        return groups.first { group in group.entries.contains { $0.id == model.selectedExactTrait } }
            ?? groups.first { $0.id == source }
            ?? groups.first
    }
    private var selectedEntries: [HadesCatalogEntry] { selectedGroup?.entries ?? [] }
    private var selected: HadesCatalogEntry? {
        selectedEntries.first { $0.id == model.selectedExactTrait }
    }
    private var chaosBlessings: [HadesCatalogEntry] {
        model.catalog.filter { $0.kind == "chaos" }
    }
    private var chaosCurses: [HadesCatalogEntry] {
        model.catalog.filter { $0.kind == "curse" }
    }
    private func text(_ key: String) -> String {
        localization.string(key)
    }

    private func sourceTitle(_ group: SourceGroup) -> String {
        let entry = group.entries[0]
        let source = entry.sourceGroup(language: localization.language.rawValue)
        return source.isEmpty ? entry.name(language: localization.language.rawValue) : source
    }

    private func selectExactSource(_ sourceID: String) {
        guard let group = sourceGroups.first(where: { $0.id == sourceID }) else { return }
        source = sourceID
        if !group.entries.contains(where: { $0.id == model.selectedExactTrait }) {
            model.selectedExactTrait = ""
        }
    }
    private func initializeSelection() {
        // Once initialized, filtering only projects a visible group. It must
        // never assign a substitute trait, even when the original source is hidden.
        guard source.isEmpty, model.exactAcquisitionQuery.isEmpty, let group = selectedGroup else { return }
        source = group.id
        if model.selectedExactTrait.isEmpty { model.selectedExactTrait = group.entries.first?.id ?? "" }
    }

    private var acquisitionRarityAdjustmentHelp: String {
        guard model.acquisitionRarityAdjustment != .none else { return "" }
        return model.acquisitionAllowsCallerRarity
            ? text("hades.acquisition.rarityAdjusted") + " " + text("hades.rarity.\(model.acquisitionRarity)")
            : text("hades.acquisition.gameControlledHint")
    }

    private var acquisitionSettingsRow: some View {
        HStack(spacing: TrainerTheme.inlineGroupSpacing) {
            HStack(spacing: TrainerTheme.inlinePairSpacing) {
                Text(text("hades.level"))
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: true, vertical: false)
                TrainerNumberField(
                    text: $model.acquisitionLevel,
                    accessibilityLabel: text("hades.level"),
                    accessibilityIdentifier: "hades.acquisition.level",
                    width: theme.inlineFieldWidth,
                    enabled: model.acquisitionSupportsLevel,
                    onCommit: { completion in
                        guard completion.changed else { return completion.text }
                        guard let level = Int(completion.text), (1...100).contains(level) else {
                            return completion.rejected(message: text("hades.error.invalidValue"))
                        }
                        return String(level)
                    }
                )
                .id(model.acquisitionTarget.rawValue + "|" +
                    (model.acquisitionTarget == .exact ? model.selectedExactTrait : model.selectedChaosBlessing))
            }

            HStack(spacing: TrainerTheme.inlinePairSpacing) {
                Text(text("hades.rarity"))
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: true, vertical: false)
                Picker(text("hades.rarity"), selection: Binding(
                    get: { model.acquisitionAllowsCallerRarity ? model.acquisitionRarity : "" },
                    set: { model.selectAcquisitionRarity($0) }
                )) {
                    if !model.acquisitionAllowsCallerRarity {
                        Text(text("hades.acquisition.gameControlled")).tag("")
                    }
                    ForEach(model.acquisitionRarityOptions, id: \.self) { rarity in
                        Text(text("hades.rarity.\(rarity)")).tag(rarity)
                    }
                }
                .labelsHidden()
                .trainerPicker(.compactValue, state: model.acquisitionAllowsCallerRarity ? .interactive : .unavailable)
                .help(acquisitionRarityAdjustmentHelp)
            }
        }
    }

    private static let exactBoonCaptionKeys = [
        "hades.chaosBlessing", "hades.chaosCurse",
        "hades.exactSource", "hades.selectTrait",
    ]

    /// Each dual-picker row splits what its two captions leave between its
    /// pickers. Sizing every caption to the widest of the four, in the current
    /// language, keeps all four pickers the same width and aligned.
    private func exactBoonCaption(_ key: String) -> some View {
        ZStack(alignment: .leading) {
            ForEach(Self.exactBoonCaptionKeys, id: \.self) { Text(text($0)).hidden() }
            Text(text(key))
        }
        .font(.caption).foregroundStyle(.secondary)
        .fixedSize(horizontal: true, vertical: false)
    }

    private func rewardPicker(
        _ key: String, selection: Binding<String>, entries: [HadesCatalogEntry],
        placeholder: String = "hades.emptyCatalog"
    ) -> some View {
        let language = localization.language.rawValue
        // Search can hide a sibling without changing what a named variant is.
        let variants = entries.contains { $0.bouldyVariantKey != nil }
            ? model.catalog.filter { $0.bouldyVariantKey != nil } : []
        let titleCounts = variants.reduce(into: [String: Int]()) {
            $0[$1.name(language: language), default: 0] += 1
        }
        return HadesDescriptionPopup(
            label: text(key), selection: selection,
            groups: [.init(options: entries.map { entry in
                let title = entry.name(language: language)
                let suffixes = entry.bouldyVariantKey.flatMap { key in
                    titleCounts[title, default: 0] > 1 ? [" · " + text(key)] : nil
                } ?? []
                return .init(
                    id: entry.id, label: TrainerPopupLabel(primary: title, mutedSuffixes: suffixes),
                    description: HadesDescription.tooltip(entry.descriptions, using: localization)
                )
            })],
            placeholder: text(placeholder), width: .layoutAllocated, enabled: !entries.isEmpty
        )
    }

    private func exactBoonShortcut(_ action: HadesShortcutAction) -> some View {
        ZStack(alignment: .leading) {
            TrainerShortcutBadgeSlot(text: model.shortcutText(.acquireChaosPair)).hidden()
            TrainerShortcutBadgeSlot(text: model.shortcutText(.acquireExactBoon)).hidden()
            TrainerShortcutBadgeSlot(text: model.shortcutText(action))
        }
    }

    private var chaosRow: some View {
        VStack(alignment: .leading, spacing: theme.compactControlSpacing) {
            TrainerDualInlinePickerLayout(
            minimumPickerWidth: 144,
            maximumPickerWidth: theme.pickerActionMaxWidth,
            minimumShortcutWidth: theme.shortcutBadgeMinimumWidth,
            minimumActionWidth: theme.compactActionWidth
        ) {
            exactBoonCaption("hades.chaosBlessing")
            rewardPicker("hades.chaosBlessing", selection: $model.selectedChaosBlessing, entries: chaosBlessings)

            exactBoonCaption("hades.chaosCurse")
            rewardPicker("hades.chaosCurse", selection: $model.selectedChaosCurse, entries: chaosCurses)

            exactBoonShortcut(.acquireChaosPair)
            TrainerSecondaryActionButton(
                title: text("hades.acquire"),
                enabled: model.shortcutUnavailableReason(.acquireChaosPair) == nil,
                widthRole: .compactRow,
                helpText: model.shortcutUnavailableReason(.acquireChaosPair).map { localization.string($0) }
            ) {
                _ = model.acquireSelectedChaosPair()
            }
            }

            if model.acquisitionTarget == .chaos {
                HStack(spacing: TrainerTheme.inlinePairSpacing) {
                    Text(text("hades.chaosEncounters"))
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: true, vertical: false)
                    TrainerNumberField(
                        text: $model.acquisitionEncounters,
                        accessibilityLabel: text("hades.chaosEncounters"),
                        accessibilityIdentifier: "hades.acquisition.encounters",
                        width: theme.inlineFieldWidth,
                        enabled: true,
                        onCommit: { completion in
                            guard completion.changed else { return completion.text }
                            guard let count = Int(completion.text), (1...100).contains(count) else {
                                return completion.rejected(message: text("hades.error.invalidValue"))
                            }
                            return String(count)
                        }
                    )
                }
                .accessibilityIdentifier("hades.acquisition.chaosSettings")
            }
        }
    }

    private var exactRow: some View {
        TrainerDualInlinePickerLayout(
            minimumPickerWidth: 144,
            maximumPickerWidth: theme.pickerActionMaxWidth,
            minimumShortcutWidth: theme.shortcutBadgeMinimumWidth,
            minimumActionWidth: theme.compactActionWidth
        ) {
            exactBoonCaption("hades.exactSource")
            Picker(
                text("hades.exactSource"),
                selection: Binding(
                    get: { selectedGroup?.id ?? "" },
                    set: { selectExactSource($0) }
                )
            ) {
                if sourceGroups.isEmpty { Text(text("hades.emptyCatalog")).tag("") }
                ForEach(sourceGroups) { group in
                    Text(sourceTitle(group)).tag(group.id)
                }
            }
            .labelsHidden()
            .trainerPicker(.layoutAllocated, state: sourceGroups.isEmpty ? .unavailable : .interactive)

            exactBoonCaption("hades.selectTrait")
            rewardPicker(
                "hades.selectTrait", selection: $model.selectedExactTrait, entries: selectedEntries,
                placeholder: selectedEntries.isEmpty ? "hades.emptyCatalog" : "hades.selectTraitPlaceholder"
            )

            exactBoonShortcut(.acquireExactBoon)
            TrainerSecondaryActionButton(
                title: text("hades.acquire"),
                enabled: selected != nil && model.shortcutUnavailableReason(.acquireExactBoon) == nil,
                widthRole: .compactRow,
                helpText: model.shortcutUnavailableReason(.acquireExactBoon).map { localization.string($0) }
            ) {
                _ = model.acquireSelectedTrait()
            }
            .accessibilityIdentifier("hades.acquisition.acquireExact")
        }
    }

    var body: some View {
        TrainerAcquisitionPanel(
            title: text("hades.catalog"),
            icon: HadesWorkbenchIcon.catalog,
            search: $model.exactAcquisitionQuery,
            searchPlaceholder: text("hades.search"),
            clearLabel: localization.localized("host.search.clear")
        ) {
            acquisitionSettingsRow
        } rows: {
            VStack(alignment: .leading, spacing: theme.sectionSpacing) {
                chaosRow
                exactRow
            }
        }
        .onChange(of: model.filteredExactAcquisitionTraits.map(\.id), initial: true) { _, _ in initializeSelection() }
        .onChange(of: model.selectedExactTrait) { _, id in
            if let entry = model.filteredExactAcquisitionTraits.first(where: { $0.id == id }) {
                source = entry.presentationSourceID
            }
            model.activateAcquisition(.exact)
        }
        .onChange(of: model.selectedChaosBlessing) { _, _ in model.activateAcquisition(.chaos) }
        .onChange(of: model.selectedChaosCurse) { _, _ in model.activateAcquisition(.chaos) }
        .onChange(of: model.catalog) { _, _ in model.activateAcquisition(model.acquisitionTarget) }
    }
}

private struct HadesCurrentTraitsPanel: View {
    @ObservedObject var model: HadesTrainerModel
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @Environment(\.trainerTheme) private var theme
    @State private var search = ""
    @State private var selection = ""
    @State private var selectedTraitName = ""

    private func text(_ key: String) -> String {
        localization.string(key)
    }

    private func catalogEntry(_ trait: HadesCurrentTrait) -> HadesCatalogEntry? {
        model.catalog.first { $0.id == trait.name }
    }

    private func sourceLabel(_ trait: HadesCurrentTrait, language: TrainerPresentationLanguage) -> String {
        guard let entry = catalogEntry(trait) else {
            return model.traitName(trait, language: language)
        }
        let source = entry.sourceGroup(language: language.rawValue)
        return source.isEmpty ? model.traitName(trait, language: language) : source
    }

    private var matches: [HadesCurrentTrait] {
        let words = search.lowercased().split(whereSeparator: \.isWhitespace)
        let rows = words.isEmpty ? model.traits : model.traits.filter { trait in
            var searchable = [trait.name]
            for language in TrainerPresentationLanguage.allCases {
                searchable.append(model.traitName(trait, language: language))
                searchable.append(sourceLabel(trait, language: language))
                if let entry = catalogEntry(trait) {
                    searchable.append(entry.source(language: language.rawValue))
                }
            }
            let haystack = searchable.joined(separator: " ").lowercased()
            return words.allSatisfy { haystack.contains($0) }
        }
        return rows.sorted {
            let leftSource = sourceLabel($0, language: localization.language)
            let rightSource = sourceLabel($1, language: localization.language)
            if leftSource != rightSource {
                return leftSource.localizedStandardCompare(rightSource) == .orderedAscending
            }
            return model.traitName($0, language: localization.language)
                .localizedStandardCompare(model.traitName($1, language: localization.language))
                == .orderedAscending
        }
    }

    private var pickerSections: [TrainerPickerSection<HadesCurrentTrait>] {
        var order: [String] = []
        var titles: [String: String] = [:]
        var buckets: [String: [HadesCurrentTrait]] = [:]
        for trait in matches {
            let groupID = catalogEntry(trait)?.presentationSourceID ?? "trait:\(trait.name)"
            if buckets[groupID] == nil {
                order.append(groupID)
                titles[groupID] = sourceLabel(trait, language: localization.language)
                buckets[groupID] = []
            }
            buckets[groupID, default: []].append(trait)
        }
        return order.enumerated().map { index, groupID in
            TrainerPickerSection(id: index, title: titles[groupID] ?? "", items: buckets[groupID] ?? [])
        }
    }

    private var selected: HadesCurrentTrait? {
        matches.first { $0.instanceId == selection }
    }

    private func pickerLabel(_ trait: HadesCurrentTrait) -> TrainerPopupLabel {
        TrainerPopupLabel(primary: model.traitName(trait, language: localization.language), mutedSuffixes: [
            " · " + text("hades.level") + " " + String(trait.level),
            " · " + text("hades.rarity.\(trait.rarity)"),
        ])
    }

    var body: some View {
        VStack(alignment: .leading, spacing: theme.sectionSpacing) {
            HStack(spacing: TrainerManagedRowLayout.rowSpacing) {
                TrainerIconLabel(
                    title: text("hades.currentTraits"),
                    icon: TrainerSemanticIcon.Concept.controls,
                    tint: model.canMutate ? theme.accent : theme.inactive,
                    emphasized: model.canMutate
                )
                .fixedSize()

                HadesDescriptionPopup(
                    label: text("hades.currentTraits"), selection: $selection,
                    groups: pickerSections.map { section in
                        .init(title: section.title, options: section.items.map { trait in
                            let text = catalogEntry(trait)?.descriptions ?? model.traitDescriptions[trait.name]
                            return .init(id: trait.instanceId, label: pickerLabel(trait),
                                         description: HadesDescription.tooltip(text, using: localization))
                        })
                    },
                    placeholder: text("hades.emptyTraits"), width: .expanding, enabled: !matches.isEmpty
                )

                TrainerSearchField(
                    text: $search,
                    placeholder: text("hades.search"),
                    clearLabel: localization.localized("host.search.clear")
                )
                .frame(width: TrainerManagedRowLayout.searchWidth)
            }

            if let selected {
                HadesCurrentTraitRow(model: model, trait: selected)
                    .id(selected.instanceId)
            } else {
                HadesCurrentTraitPlaceholderRow(
                    unavailableHelp: model.traitActionUnavailableReason.map { localization.string($0) }
                )
            }
        }
        .trainerPanel()
        .onChange(of: matches.map(\.instanceId), initial: true) { _, ids in
            guard !ids.contains(selection) else { return }
            let replacement = matches.first { $0.name == selectedTraitName } ?? matches.first
            selection = replacement?.instanceId ?? ""
        }
        .onChange(of: selection, initial: true) { _, identifier in
            if let trait = matches.first(where: { $0.instanceId == identifier }) {
                selectedTraitName = trait.name
            }
        }
    }
}

private struct HadesCurrentTraitPlaceholderRow: View {
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @Environment(\.trainerTheme) private var theme
    let unavailableHelp: String?

    private func text(_ key: String) -> String {
        localization.string(key)
    }

    var body: some View {
        HStack(spacing: TrainerManagedRowLayout.rowSpacing) {
            HStack(spacing: TrainerTheme.inlinePairSpacing) {
                Text(text("hades.level"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .frame(width: 42, alignment: .trailing)
                TrainerNumberField(
                    text: .constant(""),
                    placeholder: "—",
                    accessibilityLabel: text("hades.level"),
                    width: theme.inlineFieldWidth,
                    enabled: false,
                    onCommit: { $0.text }
                )
                .environment(\.trainerUnavailableFieldHelp, unavailableHelp)
                TrainerSecondaryActionButton(
                    title: text("hades.setLevel"),
                    enabled: false,
                    widthRole: .compactRow,
                    helpText: unavailableHelp,
                    action: {}
                )
            }
            .frame(
                width: TrainerManagedRowLayout.numericAdjustmentWidth(
                    compactActionWidth: theme.compactActionWidth,
                    fieldWidth: theme.inlineFieldWidth
                ),
                alignment: .trailing
            )

            HStack(spacing: TrainerTheme.inlinePairSpacing) {
                Text(text("hades.rarity"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .frame(width: 48, alignment: .trailing)
                Picker(text("hades.rarity"), selection: .constant("")) {
                    Text("—").tag("")
                }
                .labelsHidden()
                .trainerPicker(.compactValue, state: .unavailable)
                TrainerSecondaryActionButton(
                    title: text("hades.setRarity"),
                    enabled: false,
                    widthRole: .compactRow,
                    helpText: unavailableHelp,
                    action: {}
                )
            }
            .frame(
                width: TrainerManagedRowLayout.pickerAdjustmentWidth(
                    compactActionWidth: theme.compactActionWidth,
                    pickerWidth: theme.pickerCompactWidth
                ),
                alignment: .trailing
            )

            Button(role: .destructive) {
            } label: {
                Label(text("hades.remove"), systemImage: TrainerSemanticIcon.Action.remove)
                    .lineLimit(2)
                    .minimumScaleFactor(0.85)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .frame(width: TrainerManagedRowLayout.trailingActionWidth)
            .disabled(true)
            .help(unavailableHelp ?? "")
        }
        .frame(
            width: TrainerManagedRowLayout.trailingControlsWidth(
                compactActionWidth: theme.compactActionWidth,
                pickerWidth: theme.pickerCompactWidth,
                fieldWidth: theme.inlineFieldWidth
            ),
            alignment: .trailing
        )
        .frame(maxWidth: .infinity, alignment: .trailing)
    }
}

private struct HadesCurrentTraitRow: View {
    @ObservedObject var model: HadesTrainerModel
    let trait: HadesCurrentTrait
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @Environment(\.trainerTheme) private var theme
    @State private var rarity: String
    @State private var level: String
    @State private var owner: HadesHeroTarget?

    private var entry: HadesCatalogEntry? { model.catalog.first { $0.id == trait.name } }
    private var rarities: [String] { entry?.rarities ?? [trait.rarity] }
    private func text(_ key: String) -> String { localization.string(key) }

    static func suggestedLevel(for trait: HadesCurrentTrait, supportsLevel: Bool) -> String {
        guard trait.canEdit && supportsLevel && trait.level < 100 else {
            return String(trait.level)
        }
        return String(trait.level + 1)
    }

    static func suggestedRarity(for trait: HadesCurrentTrait, rarities: [String]) -> String {
        guard trait.canEdit, let index = rarities.firstIndex(of: trait.rarity),
              rarities.indices.contains(index + 1) else {
            return trait.rarity
        }
        return rarities[index + 1]
    }

    init(model: HadesTrainerModel, trait: HadesCurrentTrait) {
        self.model = model
        self.trait = trait
        let catalogEntry = model.catalog.first { $0.id == trait.name }
        let options = catalogEntry?.rarities ?? [trait.rarity]
        _rarity = State(initialValue: Self.suggestedRarity(for: trait, rarities: options))
        _level = State(initialValue: Self.suggestedLevel(for: trait, supportsLevel: catalogEntry?.supportsLevel != false))
        _owner = State(initialValue: model.target)
    }

    private var unavailableHelp: String? {
        model.liveEditUnavailableReason.map { localization.string($0) }
    }

    private var canApplyLevel: Bool {
        guard model.canMutate, trait.canEdit, entry?.supportsLevel != false,
              let amount = Int(level), (1...100).contains(amount) else { return false }
        return amount != trait.level
    }

    private var canApplyRarity: Bool {
        model.canMutate && trait.canEdit && rarities.contains(rarity) && rarity != trait.rarity
    }

    private var removalLabel: String {
        if trait.canExpire == true && trait.blessing != nil {
            return text("hades.cancelCurse")
        }
        if entry?.kind == "temporary" {
            return text("hades.cancelTemporaryEffect")
        }
        if trait.level > 1 {
            let name = model.traitName(trait, language: localization.language)
            return localization.string("hades.removeAllMatching", arguments: [name])
        }
        return text("hades.remove")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: TrainerManagedRowLayout.rowSpacing) {
                HStack(spacing: TrainerTheme.inlinePairSpacing) {
                    Text(text("hades.level"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .frame(width: 42, alignment: .trailing)
                    TrainerNumberField(
                        text: $level,
                        accessibilityLabel: text("hades.level"),
                        accessibilityIdentifier: "hades.currentTrait.level",
                        width: theme.inlineFieldWidth,
                        enabled: model.canMutate && trait.canEdit && entry?.supportsLevel != false,
                        onEditingChanged: { active in if active { owner = model.target } },
                        onCommit: { completion in
                            guard let amount = Int(completion.text), (1...100).contains(amount) else {
                                return completion.rejected(message: text("hades.error.invalidValue"))
                            }
                            return String(amount)
                        }
                    )
                    .environment(\.trainerUnavailableFieldHelp, unavailableHelp)
                    TrainerSecondaryActionButton(
                        title: text("hades.setLevel"),
                        enabled: canApplyLevel,
                        widthRole: .compactRow,
                        helpText: unavailableHelp
                    ) {
                        guard let amount = Int(level), (1...100).contains(amount) else {
                            model.rejectInvalidValue()
                            return
                        }
                        model.updateTrait(trait, rarity: trait.rarity, level: amount, target: owner)
                    }
                }
                .frame(
                    width: TrainerManagedRowLayout.numericAdjustmentWidth(
                        compactActionWidth: theme.compactActionWidth,
                        fieldWidth: theme.inlineFieldWidth
                    ),
                    alignment: .trailing
                )

                HStack(spacing: TrainerTheme.inlinePairSpacing) {
                    Text(text("hades.rarity"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .frame(width: 48, alignment: .trailing)
                    Picker(text("hades.rarity"), selection: $rarity) {
                        ForEach(rarities, id: \.self) {
                            Text(text("hades.rarity.\($0)")).tag($0)
                        }
                    }
                    .labelsHidden()
                    .trainerPicker(.compactValue,
                        state: model.canMutate && trait.canEdit ? .interactive : .unavailable)

                    TrainerSecondaryActionButton(
                        title: text("hades.setRarity"),
                        enabled: canApplyRarity,
                        widthRole: .compactRow,
                        helpText: unavailableHelp
                    ) {
                        model.updateTrait(trait, rarity: rarity, level: trait.level, target: owner)
                    }
                }
                .frame(
                    width: TrainerManagedRowLayout.pickerAdjustmentWidth(
                        compactActionWidth: theme.compactActionWidth,
                        pickerWidth: theme.pickerCompactWidth
                    ),
                    alignment: .trailing
                )

                Button(role: .destructive) {
                    model.removeTrait(trait)
                } label: {
                    Label {
                        Text(removalLabel)
                            .lineLimit(2)
                            .minimumScaleFactor(0.85)
                            .frame(maxWidth: .infinity)
                    } icon: {
                        Image(systemName: TrainerSemanticIcon.Action.remove)
                    }
                }
                .buttonStyle(.bordered)
                .frame(width: TrainerManagedRowLayout.trailingActionWidth)
                .disabled(!model.canMutate || !trait.canRemove)
                .help(unavailableHelp ?? "")
            }
            .frame(
                width: TrainerManagedRowLayout.trailingControlsWidth(
                    compactActionWidth: theme.compactActionWidth,
                    pickerWidth: theme.pickerCompactWidth,
                    fieldWidth: theme.inlineFieldWidth
                ),
                alignment: .trailing
            )
            .frame(maxWidth: .infinity, alignment: .trailing)

            if !trait.canEdit && !trait.limitation.isEmpty {
                Text(text("hades.limitation.\(trait.limitation)"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if trait.hasContextualControls {
                HadesEffectLifecycleControls(model: model, trait: trait)
            }
        }
        .onChange(of: trait) { old, updated in
            let supportsLevel = entry?.supportsLevel != false
            let oldSuggestedRarity = Self.suggestedRarity(for: old, rarities: rarities)
            let oldSuggestedLevel = Self.suggestedLevel(for: old, supportsLevel: supportsLevel)
            let unchangedRarity = rarity == old.rarity || rarity == oldSuggestedRarity
            let unchangedLevel = level == String(old.level) || level == oldSuggestedLevel
            if unchangedRarity {
                rarity = Self.suggestedRarity(for: updated, rarities: rarities)
            }
            if unchangedLevel {
                level = Self.suggestedLevel(for: updated, supportsLevel: supportsLevel)
            }
            if unchangedRarity && unchangedLevel {
                owner = model.target
            }
        }
        .onChange(of: rarities) { oldOptions, updatedOptions in
            let oldSuggestedRarity = Self.suggestedRarity(for: trait, rarities: oldOptions)
            if rarity == trait.rarity || rarity == oldSuggestedRarity {
                rarity = Self.suggestedRarity(for: trait, rarities: updatedOptions)
            }
        }
        .onChange(of: entry?.supportsLevel) { oldSupports, supports in
            let oldSuggestedLevel = Self.suggestedLevel(for: trait, supportsLevel: oldSupports != false)
            if level == String(trait.level) || level == oldSuggestedLevel {
                level = Self.suggestedLevel(for: trait, supportsLevel: supports != false)
            }
        }
        .onChange(of: model.target) { _, target in
            let supportsLevel = entry?.supportsLevel != false
            let suggestedLevelValue = Self.suggestedLevel(for: trait, supportsLevel: supportsLevel)
            let suggestedRarityValue = Self.suggestedRarity(for: trait, rarities: rarities)
            if (rarity == trait.rarity || rarity == suggestedRarityValue)
                && (level == String(trait.level) || level == suggestedLevelValue) {
                owner = target
            }
        }
    }
}

private struct HadesShortcutSettingsView: View {
    @ObservedObject var model: HadesTrainerModel
    @EnvironmentObject private var localization: TrainerLocalizationStore

    var body: some View {
        TrainerShortcutSettingsView(
            isPresented: $model.shortcutSettingsPresented,
            entries: HadesWorkbenchCatalog.orderedShortcutActions.map { action in
                TrainerShortcutSettingsEntry(
                    id: action.rawValue,
                    title: localization.string(action.key),
                    icon: action.icon,
                    chordText: model.shortcutText(action),
                    isEditable: action != .disableAll
                )
            },
            registrationFailure: model.shortcutRegistrationFailure,
            editingUnavailableReason: model.shortcutEditingUnavailableKey.map { localization.localized($0) },
            resetTitle: localization.localized("host.hotkeys.resetDefaults"),
            onReset: model.resetShortcuts,
            onAssign: { actionID, chord in
                guard let action = HadesShortcutAction(rawValue: actionID) else {
                    return .rejected(messageKey: "host.hotkeys.unrecognized")
                }
                return model.setShortcut(action, chord: chord)
            }
        )
    }
}
