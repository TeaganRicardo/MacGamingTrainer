import AppKit
import SwiftUI
import TrainerCore

struct HadesCurrentEffectsPanel: View {
    let model: HadesTrainerModel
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

            TrainerSecondaryActionButton(
                title: text("hades.remove"),
                enabled: false,
                widthRole: .managedRow,
                helpText: unavailableHelp,
                role: .destructive,
                action: {}
            )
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
    }
}

private struct HadesCurrentTraitRow: View {
    let model: HadesTrainerModel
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
                            guard completion.changed else { return completion.text }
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

                TrainerSecondaryActionButton(
                    title: removalLabel,
                    enabled: model.canMutate && trait.canRemove,
                    widthRole: .managedRow,
                    helpText: unavailableHelp,
                    role: .destructive
                ) {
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
