import AppKit
import SwiftUI
import TrainerCore

struct HadesBoonAcquisitionPanel: View {
    let model: HadesModel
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
        return Dictionary(grouping: model.boons.filteredExactAcquisitionTraits, by: \.presentationSourceID).map { id, entries in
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
        return groups.first { group in group.entries.contains { $0.id == model.boons.selectedExactTrait } }
            ?? groups.first { $0.id == source }
            ?? groups.first
    }
    private var selectedEntries: [HadesCatalogEntry] { selectedGroup?.entries ?? [] }
    private var selected: HadesCatalogEntry? {
        selectedEntries.first { $0.id == model.boons.selectedExactTrait }
    }
    private var chaosBlessings: [HadesCatalogEntry] {
        model.boons.catalog.filter { $0.kind == "chaos" }
    }
    private var chaosCurses: [HadesCatalogEntry] {
        model.boons.catalog.filter { $0.kind == "curse" }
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
        if !group.entries.contains(where: { $0.id == model.boons.selectedExactTrait }) {
            model.boons.selectedExactTrait = ""
        }
    }
    private func initializeSelection() {
        // Once initialized, filtering only projects a visible group. It must
        // never assign a substitute trait, even when the original source is hidden.
        guard source.isEmpty, model.boons.exactAcquisitionQuery.isEmpty, let group = selectedGroup else { return }
        source = group.id
        if model.boons.selectedExactTrait.isEmpty { model.boons.selectedExactTrait = group.entries.first?.id ?? "" }
    }

    private var acquisitionRarityAdjustmentHelp: String {
        guard model.boons.acquisitionRarityAdjustment != .none else { return "" }
        return model.boons.acquisitionAllowsCallerRarity
            ? text("hades.acquisition.rarityAdjusted") + " " + text("hades.rarity.\(model.boons.acquisitionRarity)")
            : text("hades.acquisition.gameControlledHint")
    }

    private var acquisitionSettingsRow: some View {
        HStack(spacing: TrainerTheme.inlineGroupSpacing) {
            HStack(spacing: TrainerTheme.inlinePairSpacing) {
                Text(text("hades.level"))
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: true, vertical: false)
                TrainerNumberField(
                    numeric: .count(basis: "new boon level"),
                    text: Bindable(model.boons).acquisitionLevel,
                    accessibilityLabel: text("hades.level"),
                    accessibilityIdentifier: "hades.acquisition.level",
                    width: theme.inlineFieldWidth,
                    enabled: model.boons.acquisitionSupportsLevel,
                    onCommit: { completion in
                        guard completion.changed else { return completion.text }
                        guard let level = Int(completion.text), (1...100).contains(level) else {
                            return completion.rejected(message: text("hades.error.invalidValue"))
                        }
                        return String(level)
                    }
                )
                .id(model.boons.acquisitionTarget.rawValue + "|" +
                    (model.boons.acquisitionTarget == .exact ? model.boons.selectedExactTrait : model.boons.selectedChaosBlessing))
            }

            HStack(spacing: TrainerTheme.inlinePairSpacing) {
                Text(text("hades.rarity"))
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: true, vertical: false)
                Picker(text("hades.rarity"), selection: Binding(
                    get: { model.boons.acquisitionAllowsCallerRarity ? model.boons.acquisitionRarity : "" },
                    set: { model.boons.selectAcquisitionRarity($0) }
                )) {
                    if !model.boons.acquisitionAllowsCallerRarity {
                        Text(text("hades.acquisition.gameControlled")).tag("")
                    }
                    ForEach(model.boons.acquisitionRarityOptions, id: \.self) { rarity in
                        Text(text("hades.rarity.\(rarity)")).tag(rarity)
                    }
                }
                .labelsHidden()
                .trainerPicker(.compactValue, state: model.boons.acquisitionAllowsCallerRarity ? .interactive : .unavailable)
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
            ? model.boons.catalog.filter { $0.bouldyVariantKey != nil } : []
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

    private var chaosRow: some View {
        VStack(alignment: .leading, spacing: theme.compactControlSpacing) {
            TrainerDualInlinePickerLayout(
            minimumPickerWidth: 144,
            maximumPickerWidth: theme.pickerActionMaxWidth,
            minimumShortcutWidth: 0,
            minimumActionWidth: theme.compactActionWidth
        ) {
            exactBoonCaption("hades.chaosBlessing")
            rewardPicker("hades.chaosBlessing", selection: Bindable(model.boons).selectedChaosBlessing, entries: chaosBlessings)

            exactBoonCaption("hades.chaosCurse")
            rewardPicker("hades.chaosCurse", selection: Bindable(model.boons).selectedChaosCurse, entries: chaosCurses)

            TrainerSecondaryActionButton(
                title: text("hades.acquire"),
                enabled: model.acquisitionUnavailableReason(.chaos, for: .presentation) == nil,
                widthRole: .compactRow,
                helpText: model.acquisitionUnavailableReason(.chaos, for: .presentation).map { localization.string($0) },
                accessibilityLabel: text("hades.chaosBlessing") + ", " + text("hades.chaosCurse") + ", " + text("hades.acquire")
            ) {
                _ = model.acquireSelectedChaosPair()
            }
            .environment(\.trainerActionPause, model.settingPause)
            }

            if model.boons.acquisitionTarget == .chaos {
                HStack(spacing: TrainerTheme.inlinePairSpacing) {
                    Text(text("hades.chaosEncounters"))
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: true, vertical: false)
                    TrainerNumberField(
                        numeric: .count(basis: "Chaos encounter count"),
                        text: Bindable(model.boons).acquisitionEncounters,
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
            minimumShortcutWidth: 0,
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
                "hades.selectTrait", selection: Bindable(model.boons).selectedExactTrait, entries: selectedEntries,
                placeholder: selectedEntries.isEmpty ? "hades.emptyCatalog" : "hades.selectTraitPlaceholder"
            )

            TrainerSecondaryActionButton(
                title: text("hades.acquire"),
                enabled: selected != nil && model.acquisitionUnavailableReason(.exact, for: .presentation) == nil,
                widthRole: .compactRow,
                helpText: model.acquisitionUnavailableReason(.exact, for: .presentation).map { localization.string($0) },
                accessibilityLabel: (selected?.name(language: localization.language.rawValue) ?? text("hades.catalog"))
                    + ", " + text("hades.acquire")
            ) {
                _ = model.acquireSelectedTrait()
            }
            .environment(\.trainerActionPause, model.settingPause)
            .accessibilityIdentifier("hades.acquisition.acquireExact")
        }
    }

    var body: some View {
        TrainerAcquisitionPanel(
            title: text("hades.catalog"),
            icon: .focus,
            search: Bindable(model.boons).exactAcquisitionQuery,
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
        .onChange(of: model.boons.filteredExactAcquisitionTraits.map(\.id), initial: true) { _, _ in initializeSelection() }
        .onChange(of: model.boons.selectedExactTrait) { _, id in
            if let entry = model.boons.filteredExactAcquisitionTraits.first(where: { $0.id == id }) {
                source = entry.presentationSourceID
            }
            model.boons.activateAcquisition(.exact)
        }
        .onChange(of: model.boons.selectedChaosBlessing) { _, _ in model.boons.activateAcquisition(.chaos) }
        .onChange(of: model.boons.selectedChaosCurse) { _, _ in model.boons.activateAcquisition(.chaos) }
        .onChange(of: model.boons.catalog) { _, _ in model.boons.activateAcquisition(model.boons.acquisitionTarget) }
    }
}
