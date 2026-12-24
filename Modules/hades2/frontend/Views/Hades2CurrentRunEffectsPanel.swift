import SwiftUI
import TrainerCore

struct Hades2CurrentRunEffectsPanel: View {
    private enum EditField: Hashable {
        case traitLevel(String), traitRarity(String), traitRemainingUses
    }

    let model: Hades2TrainerModel
    @Environment(\.trainerTheme) private var theme
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @State private var focusedField: EditField?
    @State private var drafts = TrainerObservedDrafts<EditField>()
    @State private var traitSearch = ""

    var body: some View {
        currentRunTraitsPanel.trainerPanel()
        .environment(\.trainerActionPause, model.settingPause)
        .environment(\.trainerDraftGeneration, model.editGeneration)
        .onChange(of: model.editGeneration) { _, _ in
            focusedField = nil
            drafts.reset()
            syncManagedTraitRemainingUsesInput(force: true)
        }
    }

    private func text(_ key: String) -> String {
        localization.string(key)
    }

    private func text(_ key: String, arguments: [String]) -> String {
        localization.string(key, arguments: arguments)
    }

    private func draft(_ field: EditField) -> Binding<String> {
        $drafts.binding(field)
    }

    private func tracking(_ field: EditField) -> (Bool) -> Void {
        TrainerTextField.editingTracker($focusedField, equals: field)
    }

    private func localizedTraitName(_ trait: CurrentRunTrait) -> String? {
        let value = localization.language == .en ? trait.englishName : trait.displayName
        return value.isEmpty ? nil : value
    }

    private func currentRunTraitName(_ trait: CurrentRunTrait) -> String {
        localizedTraitName(trait) ?? text("hades2.spawn.unnamedEffect")
    }

    private var filteredCurrentRunTraits: [CurrentRunTrait] {
        let rows = traitSearch.isEmpty ? model.traits.currentRunTraits : model.traits.currentRunTraits.filter { trait in
            [
                trait.name, trait.linkedTrait, currentRunTraitName(trait), trait.displayName, trait.englishName,
                trait.linkedDisplayName, trait.linkedEnglishName,
                trait.sourceName, trait.sourceEnglishName,
                trait.sourceGroup?.title ?? "", trait.sourceGroup?.englishTitle ?? "",
            ].contains { $0.localizedCaseInsensitiveContains(traitSearch) }
        }
        return rows.sorted {
            let leftSource = traitSourceLabel($0)
            let rightSource = traitSourceLabel($1)
            if leftSource != rightSource {
                return leftSource.localizedStandardCompare(rightSource) == .orderedAscending
            }
            return currentRunTraitName($0).localizedStandardCompare(currentRunTraitName($1)) == .orderedAscending
        }
    }

    private func traitSourceGroupID(_ trait: CurrentRunTrait) -> String {
        if let group = trait.sourceGroup { return group.id }
        if ["arcana", "keepsake", "familiar", "weaponAspect", "biomeState", "temporary", "hammer", "hex", "hexTalent", "chaos"].contains(trait.family) {
            return "legacy-family:\(trait.family)"
        }
        if !trait.sourceID.isEmpty && !trait.sourceName.isEmpty && !trait.sourceEnglishName.isEmpty {
            return "source:\(trait.sourceID)"
        }
        return "trait:\(trait.name)"
    }

    private func traitSourceLabel(_ trait: CurrentRunTrait) -> String {
        if let group = trait.sourceGroup {
            return localization.language == .en ? group.englishTitle : group.title
        }
        let legacySystemKey = "hades2.traits.family.\(trait.family)"
        if ["arcana", "keepsake", "familiar", "weaponAspect", "biomeState", "temporary", "hammer", "hex", "hexTalent", "chaos"].contains(trait.family) {
            return text(legacySystemKey)
        }
        if !trait.sourceID.isEmpty && !trait.sourceName.isEmpty && !trait.sourceEnglishName.isEmpty {
            return localization.language == .en ? trait.sourceEnglishName : trait.sourceName
        }
        return currentRunTraitName(trait)
    }

    private var currentRunTraitPickerSections: [TrainerPickerSection<CurrentRunTrait>] {
        var order: [String] = []
        var titles: [String: String] = [:]
        var buckets: [String: [CurrentRunTrait]] = [:]
        for trait in filteredCurrentRunTraits {
            let groupID = traitSourceGroupID(trait)
            if buckets[groupID] == nil {
                order.append(groupID)
                titles[groupID] = traitSourceLabel(trait)
                buckets[groupID] = []
            }
            buckets[groupID, default: []].append(trait)
        }
        return order.enumerated().map { index, groupID in
            TrainerPickerSection(id: index, title: titles[groupID] ?? "", items: buckets[groupID] ?? [])
        }
    }

    private var managedCurrentRunTrait: CurrentRunTrait? {
        model.traits.selectedManagedTrait
    }

    private func currentRunTraitPickerLabel(_ trait: CurrentRunTrait, disambiguator: String?) -> TrainerPopupLabel {
        var suffixes = disambiguator.map { [" · " + $0] } ?? []
        suffixes.append(" · " + text("hades2.traits.level", arguments: [String(trait.level)]))
        if !trait.rarity.isEmpty {
            suffixes.append(" · " + Hades2Presentation.traitRarity(trait.rarity, using: localization))
        }
        if trait.sameNameCount > 1 {
            suffixes.append(" · " + text("hades2.traits.instances", arguments: [String(trait.sameNameCount)]))
        }
        return TrainerPopupLabel(primary: currentRunTraitName(trait), mutedSuffixes: suffixes)
    }

    private func repairManagedTraitSelection() {
        let available = filteredCurrentRunTraits
        guard !available.contains(where: { $0.id == model.traits.selectedManagedTraitID }) else { return }
        model.traits.selectedManagedTraitID = available.first?.id ?? ""
    }

    private func traitLevelInput(_ trait: CurrentRunTrait) -> Binding<String> {
        $drafts.binding(.traitLevel(trait.id), default: String(trait.canIncreaseLevel ? trait.level + 1 : trait.level))
    }

    private func defaultTraitRarityInput(_ trait: CurrentRunTrait) -> String {
        guard !trait.availableRarities.isEmpty else { return "" }
        guard !trait.rarity.isEmpty else { return trait.availableRarities[0] }
        guard let index = trait.availableRarities.firstIndex(of: trait.rarity) else {
            return trait.availableRarities[0]
        }
        guard trait.availableRarities.indices.contains(index + 1) else {
            return trait.rarity
        }
        return trait.availableRarities[index + 1]
    }

    private func traitRarityInput(_ trait: CurrentRunTrait) -> Binding<String> {
        Binding(
            get: {
                if let draft = drafts.values[.traitRarity(trait.id)], trait.availableRarities.contains(draft) {
                    return draft
                }
                return defaultTraitRarityInput(trait)
            },
            set: { drafts[.traitRarity(trait.id)] = $0 }
        )
    }

    private func renderedTraitRemainingUses(_ trait: CurrentRunTrait) -> String {
        guard let uses = trait.remainingUses else { return "" }
        return uses.rounded() == uses ? String(Int(uses)) : String(format: "%.1f", uses)
    }

    private func syncManagedTraitRemainingUsesInput(force: Bool = false) {
        let next = managedCurrentRunTrait.map(renderedTraitRemainingUses) ?? ""
        drafts.observe(.traitRemainingUses, value: next, focused: focusedField, force: force)
    }

    private func canApplyTraitRemainingUses(_ trait: CurrentRunTrait) -> Bool {
        guard model.canMutateTraits(for: .presentation), trait.canSetRemainingUses,
              let target = Int(drafts[.traitRemainingUses].trimmingCharacters(in: .whitespacesAndNewlines)),
              (1...999_999).contains(target) else { return false }
        return trait.remainingUses != Double(target)
    }

    private func canApplyTraitLevel(_ trait: CurrentRunTrait) -> Bool {
        guard model.canMutateTraits(for: .presentation), trait.canIncreaseLevel,
              let target = Int(traitLevelInput(trait).wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines))
        else { return false }
        return target > trait.level && target <= 999_999
    }

    private func canApplyTraitRarity(_ trait: CurrentRunTrait) -> Bool {
        let target = traitRarityInput(trait).wrappedValue
        return model.canMutateTraits(for: .presentation)
            && trait.canSetRarity
            && trait.availableRarities.contains(target)
            && target != trait.rarity
    }

    private var currentRunTraitsPanel: some View {
        VStack(alignment: .leading, spacing: theme.sectionSpacing) {
            HStack(spacing: TrainerManagedRowLayout.rowSpacing) {
                TrainerIconLabel(
                    title: text("hades2.traits.manager"),
                    icon: .controls,
                    tint: model.canMutateTraits(for: .presentation) ? theme.accent : theme.inactive,
                    emphasized: model.canMutateTraits(for: .presentation)
                )
                .fixedSize()

                let sections = currentRunTraitPickerSections
                let unnamed = sections.flatMap(\.items).filter { localizedTraitName($0) == nil }
                let unnamedByEffect = Dictionary(grouping: unnamed, by: \.name)
                let qualifiers: [String: String] = unnamed.count > 1
                    ? Dictionary(uniqueKeysWithValues: unnamed.map { trait in
                        let qualifier = unnamedByEffect[trait.name, default: []].count > 1
                            ? "\(trait.name) · \(trait.instanceID)" : trait.name
                        return (trait.id, qualifier)
                    }) : [:]
                TrainerNestedPopupButton(
                    title: managedCurrentRunTrait.map {
                        currentRunTraitPickerLabel($0, disambiguator: qualifiers[$0.id])
                    }
                        ?? TrainerPopupLabel(primary: text("hades2.traits.empty")),
                    entries: sections.flatMap { section in
                        [.sectionHeader(section.title)] + section.items.map { trait in
                            .item(id: trait.id, label: currentRunTraitPickerLabel(trait, disambiguator: qualifiers[trait.id]),
                                  enabled: true, selected: trait.id == model.traits.selectedManagedTraitID,
                                  toolTip: Hades2Presentation.description(trait.officialDescription, using: localization))
                        }
                    },
                    accessibilityLabel: text("hades2.traits.manager")
                ) { selection in
                    if model.canSelectManagedTrait { model.traits.selectedManagedTraitID = selection }
                }
                .trainerPicker(.expanding, state: model.canSelectManagedTrait && !sections.isEmpty ? .interactive : .unavailable)

                TrainerSearchField(
                    text: $traitSearch,
                    placeholder: text("hades2.traits.search"),
                    clearLabel: localization.localized("host.search.clear")
                )
                .frame(width: TrainerManagedRowLayout.searchWidth)
            }

            VStack(alignment: .leading, spacing: 8) {
                currentRunTraitCommonControls(managedCurrentRunTrait)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                if let trait = managedCurrentRunTrait, trait.hasContextualControls {
                    currentRunTraitContextualControls(trait)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .onAppear {
            repairManagedTraitSelection()
            syncManagedTraitRemainingUsesInput(force: true)
        }
        .onChange(of: model.traits.currentRunTraits) { _, _ in
            repairManagedTraitSelection()
            syncManagedTraitRemainingUsesInput()
        }
        .onChange(of: traitSearch) { _, _ in
            repairManagedTraitSelection()
            syncManagedTraitRemainingUsesInput(force: true)
        }
        .onChange(of: model.traits.selectedManagedTraitID) { _, _ in
            syncManagedTraitRemainingUsesInput(force: true)
        }
    }

    private func traitControlHelp(_ trait: CurrentRunTrait?, supported: Bool, reason: String) -> String? {
        guard trait != nil else {
            return text(model.canMutateTraits(for: .presentation) ? "hades2.traits.empty" : "hades2.workbench.unavailable")
        }
        if !supported {
            return Hades2Presentation.traitLimitation(reason, using: localization)
                ?? text("hades2.workbench.unavailable")
        }
        return model.canMutateTraits(for: .presentation) ? nil : text("hades2.workbench.unavailable")
    }

    @ViewBuilder
    private func currentRunTraitContextualControls(_ trait: CurrentRunTrait) -> some View {
        if trait.hasTemporaryContextualControls {
            HStack(spacing: TrainerManagedRowLayout.rowSpacing) {
                HStack(spacing: TrainerTheme.inlinePairSpacing) {
                    Text(text("hades2.traits.remainingUses"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    TrainerNumberField(
                        numeric: .count(basis: "remaining trait uses"),
                        text: draft(.traitRemainingUses),
                        placeholder: "—",
                        accessibilityLabel: text("hades2.traits.remainingUses"),
                        width: theme.inlineFieldWidth,
                        enabled: model.canMutateTraits(for: .presentation) && trait.canSetRemainingUses,
                        onEditingChanged: tracking(.traitRemainingUses),
                        onCommit: { completion in
                            guard completion.changed else { return completion.text }
                            let raw = completion.text.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard let uses = Int(raw), (1...999_999).contains(uses) else {
                                return completion.rejected(message: text("hades2.input.invalid"))
                            }
                            return String(uses)
                        }
                    )
                    .id(trait.id)

                    TrainerSecondaryActionButton(
                        title: text("hades2.traits.apply"),
                        enabled: canApplyTraitRemainingUses(trait),
                        widthRole: .compactRow,
                        accessibilityLabel: text("hades2.traits.remainingUses") + ", " + text("hades2.traits.apply")
                    ) {
                        model.setTraitRemainingUses(
                            trait,
                            targetRemainingUses: drafts[.traitRemainingUses]
                        )
                    }
                }

                TrainerSecondaryActionButton(
                    title: text("hades2.traits.expireNow"),
                    enabled: model.canMutateTraits(for: .presentation) && trait.canExpire,
                    widthRole: .compactRow,
                    accessibilityLabel: currentRunTraitName(trait) + ", " + text("hades2.traits.expireNow")
                ) {
                    model.expireTrait(trait)
                }
            }
        } else if trait.canAdvanceLifecycle {
            TrainerSecondaryActionButton(
                title: text("hades2.traits.chaos.advance"),
                enabled: model.canMutateTraits(for: .presentation),
                widthRole: .compactRow,
                accessibilityLabel: currentRunTraitName(trait) + ", " + text("hades2.traits.chaos.advance")
            ) {
                model.advanceTraitLifecycle(trait)
            }
        }
    }

    private func currentRunTraitRemovalLabel(_ trait: CurrentRunTrait?) -> String {
        guard let trait else { return text("hades2.traits.remove") }
        if trait.lifecycleState == "curse" {
            return text("hades2.traits.chaos.cancelPair")
        }
        if trait.family == "temporary" {
            return text("hades2.traits.temporary.cancel")
        }
        if trait.removalScopeAllMatching {
            return text("hades2.traits.removeAllMatching", arguments: [currentRunTraitName(trait)])
        }
        return text("hades2.traits.remove")
    }

    private func currentRunTraitCommonControls(_ trait: CurrentRunTrait?) -> some View {
        let canMutate = model.canMutateTraits(for: .presentation)
        let canEditLevel = canMutate && trait?.canIncreaseLevel == true
        let canEditRarity = canMutate && trait?.canSetRarity == true
        let canRemoveTrait = canMutate && trait?.canRemove == true
        let levelHelp = traitControlHelp(trait, supported: trait?.canIncreaseLevel == true, reason: trait?.levelReason ?? "")
        let rarityHelp = traitControlHelp(trait, supported: trait?.canSetRarity == true, reason: trait?.rarityReason ?? "")
        let removalHelp = traitControlHelp(trait, supported: trait?.canRemove == true, reason: trait?.removalReason ?? "")
        return HStack(spacing: TrainerManagedRowLayout.rowSpacing) {
            HStack(spacing: TrainerTheme.inlinePairSpacing) {
                Text(text("hades2.traits.levelLabel"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .frame(width: 42, alignment: .trailing)

                TrainerNumberField(
                    numeric: .count(basis: "trait target level"),
                    text: trait.map(traitLevelInput) ?? .constant(""),
                    placeholder: "—",
                    accessibilityLabel: text("hades2.traits.targetLevel"),
                    width: theme.inlineFieldWidth,
                    enabled: canEditLevel,
                    onEditingChanged: trait.map { tracking(.traitLevel($0.id)) } ?? { _ in },
                    onCommit: { completion in
                        guard completion.changed, let trait else { return completion.text }
                        let raw = completion.text.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard let level = Int(raw), level > trait.level, level <= 999_999 else {
                            return completion.rejected(message: text("hades2.input.invalid"))
                        }
                        return String(level)
                    }
                )
                .id(trait?.id)
                .environment(\.trainerUnavailableFieldHelp, levelHelp)

                TrainerSecondaryActionButton(
                    title: text("hades2.traits.applyLevel"),
                    enabled: trait.map(canApplyTraitLevel) ?? false,
                    widthRole: .compactRow,
                    helpText: levelHelp,
                    accessibilityLabel: (trait.map(currentRunTraitName) ?? text("hades2.traits.manager")) + ", " + text("hades2.traits.applyLevel")
                ) {
                    guard let trait else { return }
                    model.setTraitLevel(trait, targetLevel: traitLevelInput(trait).wrappedValue)
                }
            }
            .frame(width: TrainerManagedRowLayout.numericAdjustmentWidth(compactActionWidth: theme.compactActionWidth, fieldWidth: theme.inlineFieldWidth), alignment: .trailing)

            HStack(spacing: TrainerTheme.inlinePairSpacing) {
                Text(text("hades2.traits.targetRarity"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .frame(width: 48, alignment: .trailing)

                let rarities = trait?.availableRarities ?? []
                let selectedRarity = trait.map { traitRarityInput($0).wrappedValue } ?? ""
                let primaryTitle = rarities.contains(selectedRarity)
                    ? Hades2Presentation.traitRarity(selectedRarity, using: localization)
                    : "—"
                TrainerNestedPopupButton(
                    title: TrainerPopupLabel(primary: primaryTitle),
                    entries: rarities.map { rarity in
                        .item(
                            id: rarity,
                            label: TrainerPopupLabel(primary: Hades2Presentation.traitRarity(rarity, using: localization)),
                            enabled: true,
                            selected: rarity == selectedRarity
                        )
                    },
                    accessibilityLabel: text("hades2.traits.targetRarity"),
                    accessibilityIdentifier: "hades2.traits.targetRarity",
                    toolTip: canEditRarity ? nil : rarityHelp
                ) { selected in
                    guard let trait else { return }
                    traitRarityInput(trait).wrappedValue = selected
                }
                .trainerPicker(.compactValue, state: canEditRarity ? .interactive : .unavailable)

                TrainerSecondaryActionButton(
                    title: text("hades2.traits.applyRarity"),
                    enabled: trait.map(canApplyTraitRarity) ?? false,
                    widthRole: .compactRow,
                    helpText: rarityHelp,
                    accessibilityLabel: (trait.map(currentRunTraitName) ?? text("hades2.traits.manager")) + ", " + text("hades2.traits.applyRarity")
                ) {
                    guard let trait else { return }
                    model.setTraitRarity(trait, rarity: traitRarityInput(trait).wrappedValue)
                }
            }
            .frame(width: TrainerManagedRowLayout.pickerAdjustmentWidth(compactActionWidth: theme.compactActionWidth, pickerWidth: theme.pickerCompactWidth), alignment: .trailing)

            TrainerSecondaryActionButton(
                title: currentRunTraitRemovalLabel(trait),
                enabled: canRemoveTrait,
                widthRole: .managedRow,
                helpText: removalHelp,
                accessibilityLabel: (trait.map(currentRunTraitName) ?? text("hades2.traits.manager")) + ", " + currentRunTraitRemovalLabel(trait),
                role: .destructive
            ) {
                guard let trait else { return }
                model.removeTrait(trait)
            }
            .accessibilityIdentifier("hades2.traits.remove")
        }
        .frame(width: TrainerManagedRowLayout.trailingControlsWidth(compactActionWidth: theme.compactActionWidth, pickerWidth: theme.pickerCompactWidth, fieldWidth: theme.inlineFieldWidth), alignment: .trailing)
    }
}
