import AppKit
import SwiftUI
import TrainerCore

struct HadesCurrentEffectsPanel: View {
    let model: HadesModel
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @Environment(\.trainerTheme) private var theme
    @State private var search = ""
    @State private var selection = ""
    @State private var selectedTraitName = ""

    private func text(_ key: String) -> String {
        localization.string(key)
    }

    private func catalogEntry(_ trait: HadesCurrentTrait) -> HadesCatalogEntry? {
        model.boons.catalog.first { $0.id == trait.name }
    }

    private var matches: [HadesCurrentTrait] {
        model.workbenchDisplay.matchingTraits(model.boons.traits, catalog: model.boons.catalog,
                                             query: search, language: localization.language)
    }

    private var pickerSections: [TrainerPickerSection<HadesCurrentTrait>] {
        var order: [String] = []
        var titles: [String: String] = [:]
        var buckets: [String: [HadesCurrentTrait]] = [:]
        for trait in matches {
            let groupID = catalogEntry(trait)?.presentationSourceID ?? "trait:\(trait.name)"
            if buckets[groupID] == nil {
                order.append(groupID)
                titles[groupID] = model.workbenchDisplay.traitSourceLabel(trait.name, catalog: model.boons.catalog,
                                                                          language: localization.language)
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
        TrainerPopupLabel(primary: model.workbenchDisplay.traitName(trait.name, catalog: model.boons.catalog, language: localization.language), mutedSuffixes: [
            " · " + text("hades.level") + " " + String(trait.level),
            " · " + text("hades.rarity.\(trait.rarity)"),
        ])
    }

    var body: some View {
        VStack(alignment: .leading, spacing: theme.sectionSpacing) {
            HStack(spacing: TrainerManagedRowLayout.rowSpacing) {
                TrainerIconLabel(
                    title: text("hades.currentTraits"),
                    icon: .controls,
                    tint: model.canMutate ? theme.accent : theme.inactive,
                    emphasized: model.canMutate
                )
                .fixedSize()

                HadesDescriptionPopup(
                    label: text("hades.currentTraits"), selection: $selection,
                    groups: pickerSections.map { section in
                        .init(title: section.title, options: section.items.map { trait in
                            let text = catalogEntry(trait)?.descriptions ?? model.workbenchDisplay.traitDescription(trait.name)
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

            HadesCurrentTraitControls(model: model, trait: selected)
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

private struct HadesCurrentTraitControls: View {
    let model: HadesModel
    let trait: HadesCurrentTrait?
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @Environment(\.trainerTheme) private var theme
    @State private var rarity = ""
    @State private var level = ""
    @State private var owner: HadesHeroTarget?
    @State private var trackedTraitID: String?

    private var entry: HadesCatalogEntry? { trait.flatMap { current in model.boons.catalog.first { $0.id == current.name } } }
    private var rarities: [String] { trait.map { entry?.rarities ?? [$0.rarity] } ?? [] }
    private var accessibilityTarget: String {
        trait.map { model.workbenchDisplay.traitName($0.name, catalog: model.boons.catalog, language: localization.language) }
            ?? text("hades.currentTraits")
    }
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

    private var baseUnavailableHelp: String? {
        if trait == nil {
            return model.traitActionUnavailableReason.map { localization.string($0) } ?? text("hades.emptyTraits")
        }
        return model.liveEditUnavailableReason.map { localization.string($0) }
    }

    private var limitationHelp: String? {
        guard let trait, !trait.canEdit, !trait.limitation.isEmpty else { return nil }
        return text("hades.limitation.\(trait.limitation)")
    }

    private var levelHelp: String? {
        baseUnavailableHelp
            ?? (trait?.canEdit == true && entry?.supportsLevel == false ? text("hades.error.unsupportedTrait") : limitationHelp)
    }

    private var rarityHelp: String? {
        baseUnavailableHelp ?? limitationHelp
    }

    private var removeHelp: String? {
        baseUnavailableHelp
            ?? (trait?.canRemove == false ? (limitationHelp ?? text("hades.error.unsupportedTrait")) : nil)
    }

    private var canApplyLevel: Bool {
        guard let trait, model.canMutate, trait.canEdit, entry?.supportsLevel != false,
              let amount = Int(level), (1...100).contains(amount) else { return false }
        return amount != trait.level
    }

    private var canApplyRarity: Bool {
        guard let trait else { return false }
        return model.canMutate && trait.canEdit && rarities.contains(rarity) && rarity != trait.rarity
    }

    private var removalLabel: String {
        guard let trait else { return text("hades.remove") }
        if trait.canExpire == true && trait.blessing != nil {
            return text("hades.cancelCurse")
        }
        if entry?.kind == "temporary" {
            return text("hades.cancelTemporaryEffect")
        }
        if trait.level > 1 {
            let name = model.workbenchDisplay.traitName(trait.name, catalog: model.boons.catalog, language: localization.language)
            return localization.string("hades.removeAllMatching", arguments: [name])
        }
        return text("hades.remove")
    }

    var body: some View {
        let canEditLevel = model.canMutate && trait?.canEdit == true && entry?.supportsLevel != false
        let canEditRarity = model.canMutate && trait?.canEdit == true
        let primaryRarityTitle = (trait != nil && rarities.contains(rarity))
            ? text("hades.rarity.\(rarity)")
            : "—"
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: TrainerManagedRowLayout.rowSpacing) {
                HStack(spacing: TrainerTheme.inlinePairSpacing) {
                    Text(text("hades.level"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .frame(width: 42, alignment: .trailing)
                    TrainerNumberField(
                        numeric: .count(basis: "boon target level"),
                        text: $level,
                        placeholder: "—",
                        accessibilityLabel: text("hades.level"),
                        accessibilityIdentifier: "hades.currentTrait.level",
                        width: theme.inlineFieldWidth,
                        enabled: canEditLevel,
                        onEditingChanged: { active in if active { owner = model.target } },
                        onCommit: { completion in
                            guard completion.changed, trait != nil else { return completion.text }
                            guard let amount = Int(completion.text), (1...100).contains(amount) else {
                                return completion.rejected(message: text("hades.error.invalidValue"))
                            }
                            return String(amount)
                        }
                    )
                    .id(trait?.instanceId)
                    .environment(\.trainerUnavailableFieldHelp, levelHelp)
                    TrainerSecondaryActionButton(
                        title: text("hades.setLevel"),
                        enabled: canApplyLevel,
                        widthRole: .compactRow,
                        helpText: levelHelp,
                        accessibilityLabel: accessibilityTarget + ", " + text("hades.setLevel")
                    ) {
                        guard let trait else { return }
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
                    TrainerNestedPopupButton(
                        title: TrainerPopupLabel(primary: primaryRarityTitle),
                        entries: trait == nil ? [] : rarities.map { option in
                            .item(
                                id: option,
                                label: TrainerPopupLabel(primary: text("hades.rarity.\(option)")),
                                enabled: true,
                                selected: option == rarity
                            )
                        },
                        accessibilityLabel: text("hades.rarity"),
                        accessibilityIdentifier: "hades.currentTrait.rarity",
                        toolTip: canEditRarity ? nil : rarityHelp
                    ) { rarity = $0 }
                    .trainerPicker(.compactValue, state: canEditRarity ? .interactive : .unavailable)

                    TrainerSecondaryActionButton(
                        title: text("hades.setRarity"),
                        enabled: canApplyRarity,
                        widthRole: .compactRow,
                        helpText: rarityHelp,
                        accessibilityLabel: accessibilityTarget + ", " + text("hades.setRarity")
                    ) {
                        guard let trait else { return }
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

                TrainerSecondaryActionButton(
                    title: removalLabel,
                    enabled: model.canMutate && trait?.canRemove == true,
                    widthRole: .managedRow,
                    helpText: removeHelp,
                    accessibilityLabel: accessibilityTarget + ", " + removalLabel,
                    role: .destructive
                ) {
                    guard let trait else { return }
                    model.removeTrait(trait)
                }
                .accessibilityIdentifier("hades.currentTrait.remove")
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

            if let trait, trait.hasContextualControls {
                HadesEffectLifecycleControls(model: model, trait: trait)
                    .id(trait.instanceId)
            }
        }
        .onChange(of: trait, initial: true) { old, updated in
            guard let updated else {
                trackedTraitID = nil
                rarity = ""
                level = ""
                owner = model.target
                return
            }
            let supportsLevel = entry?.supportsLevel != false
            if trackedTraitID != updated.instanceId {
                trackedTraitID = updated.instanceId
                rarity = Self.suggestedRarity(for: updated, rarities: rarities)
                level = Self.suggestedLevel(for: updated, supportsLevel: supportsLevel)
                owner = model.target
                return
            }
            guard let old else { return }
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
            guard let trait else { return }
            let oldSuggestedRarity = Self.suggestedRarity(for: trait, rarities: oldOptions)
            if rarity == trait.rarity || rarity == oldSuggestedRarity {
                rarity = Self.suggestedRarity(for: trait, rarities: updatedOptions)
            }
        }
        .onChange(of: entry?.supportsLevel) { oldSupports, supports in
            guard let trait else { return }
            let oldSuggestedLevel = Self.suggestedLevel(for: trait, supportsLevel: oldSupports != false)
            if level == String(trait.level) || level == oldSuggestedLevel {
                level = Self.suggestedLevel(for: trait, supportsLevel: supports != false)
            }
        }
        .onChange(of: model.target) { _, target in
            guard let trait else { return }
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
