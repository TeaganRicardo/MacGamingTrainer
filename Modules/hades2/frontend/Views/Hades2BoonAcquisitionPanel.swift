import SwiftUI
import TrainerCore

struct Hades2BoonAcquisitionPanel: View {
    private struct ExactBoonSourceGroup: Identifiable {
        let id: String
        let title: String
        let items: [BoonOption]
    }

    let model: Hades2TrainerModel
    @Environment(\.trainerTheme) private var theme
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @State private var exactSourceSelection = ""

    var body: some View {
        let exactOption = model.visibleExactBoon
        let blessing = model.boonCatalog.selectedChaosBlessing
        let curse = model.boonCatalog.selectedChaosCurse
        let review = model.boonCatalog.acquisitionReviewAction
        let chaosEnabled = model.canAcquireSelectedChaosPair(for: .presentation)
        let exactEnabled = model.canAcquireSelectedExactBoon(for: .presentation)
        let chaosHelp = review == .chaos
            ? text("hades2.acquisition.reviewChanged")
            : (chaosEnabled ? nil : text("hades2.error.chaosExactUnavailable"))
        let exactHelp = review == .exact
            ? text("hades2.acquisition.reviewChanged")
            : (exactEnabled ? nil : text(exactOption == nil ? "hades2.acquisition.chooseReward" : "hades2.workbench.unavailable"))
        let forceHelp = review == .forceExact
            ? text("hades2.acquisition.reviewChanged")
            : (exactEnabled ? nil : text("hades2.workbench.unavailable"))
        return TrainerAcquisitionPanel(
            title: text("hades2.spawn.exactBoons"),
            icon: Hades2CheatCatalog.definition(id: "acquireExactBoon")!.icon,
            search: Bindable(model.boonCatalog).exactBoonSearch,
            searchPlaceholder: text("hades2.spawn.search"),
            clearLabel: localization.localized("host.search.clear")
        ) {
            acquisitionSettingsRow
        } rows: {
            VStack(alignment: .leading, spacing: theme.sectionSpacing) {
                TrainerDualInlinePickerLayout(
                    minimumPickerWidth: 144,
                    maximumPickerWidth: theme.pickerActionMaxWidth,
                    minimumShortcutWidth: 0,
                    minimumActionWidth: theme.compactActionWidth
                ) {
                    exactBoonCaption("hades2.spawn.chaosBlessing")
                    catalogPicker("hades2.spawn.chaosBlessing", selection: Bindable(model.boonCatalog).selectedChaosBlessing,
                                  options: chaosBlessingOptions)

                    exactBoonCaption("hades2.spawn.chaosCurse")
                    catalogPicker("hades2.spawn.chaosCurse", selection: Bindable(model.boonCatalog).selectedChaosCurse,
                                  options: chaosCurseOptions)

                    TrainerSecondaryActionButton(
                        title: text(review == .chaos
                            ? "hades2.acquisition.confirm" : "hades2.spawn.acquire"),
                        enabled: chaosEnabled,
                        latched: review == .chaos,
                        subduedLatched: true,
                        widthRole: .compactRow,
                        helpText: chaosHelp,
                        accessibilityLabel: text("hades2.spawn.chaosBlessing") + ", " + text("hades2.spawn.chaosCurse") + ", "
                            + text(review == .chaos ? "hades2.acquisition.confirm" : "hades2.spawn.acquire")
                    ) {
                        _ = model.acquireChaosPair(
                            blessingReward: blessing,
                            curseReward: curse,
                            invocation: review == .chaos ? .confirmation : .button
                        )
                    }
                }
                .onAppear { repairChaosPairSelections() }
                .onChange(of: model.exactBoonOptions.map(\.id)) { _, _ in repairChaosPairSelections() }

                TrainerDualInlinePickerLayout(
                    minimumPickerWidth: 144,
                    maximumPickerWidth: theme.pickerActionMaxWidth,
                    minimumShortcutWidth: 0,
                    minimumActionWidth: theme.compactActionWidth
                ) {
                    exactBoonCaption("hades2.spawn.exactSource")
                    Picker(
                        text("hades2.spawn.exactSource"),
                        selection: Binding(
                            get: { selectedExactSourceGroup?.id ?? "" },
                            set: { selectExactSource($0) }
                        )
                    ) {
                        if exactBoonSourceGroups.isEmpty {
                            Text(text("hades2.spawn.noItems")).tag("")
                        }
                        ForEach(exactBoonSourceGroups) { group in
                            Text(group.title).tag(group.id)
                        }
                    }
                    .labelsHidden()
                    .trainerPicker(.layoutAllocated, state: !exactBoonSourceGroups.isEmpty ? .interactive : .unavailable)

                    exactBoonCaption("hades2.spawn.exactTarget")
                    catalogPicker("hades2.spawn.exactTarget", selection: exactItemSelection,
                                  options: selectedExactItems, unselectedKey: "hades2.acquisition.chooseReward")

                    TrainerSecondaryActionButton(
                        title: text(review == .exact
                            ? "hades2.acquisition.confirm" : "hades2.spawn.acquire"),
                        enabled: exactEnabled,
                        latched: review == .exact,
                        subduedLatched: true,
                        widthRole: .compactRow,
                        helpText: exactHelp,
                        accessibilityLabel: (exactOption.map { Hades2Presentation.boonName($0, using: localization) } ?? text("hades2.spawn.exactBoons")) + ", "
                            + text(review == .exact ? "hades2.acquisition.confirm" : "hades2.spawn.acquire")
                    ) {
                        guard let exactOption else { return }
                        _ = model.acquireExactBoon(exactOption.id, invocation: review == .exact ? .confirmation : .button)
                    }
                }
                if let option = exactOption, option.supportsForceAcquisition {
                    let forceTitle = option.acquisitionMode == "arcana" ? "hades2.spawn.forceGrant" : "hades2.spawn.forceEquip"
                    HStack {
                        Spacer()
                        TrainerSecondaryActionButton(
                            title: text(review == .forceExact ? "hades2.acquisition.confirmForce" : forceTitle),
                            enabled: exactEnabled,
                            latched: review == .forceExact,
                            subduedLatched: true,
                            widthRole: .automatic,
                            helpText: forceHelp,
                            accessibilityLabel: Hades2Presentation.boonName(option, using: localization) + ", "
                                + text(review == .forceExact ? "hades2.acquisition.confirmForce" : forceTitle)
                        ) {
                            _ = model.acquireExactBoon(option.id, force: true,
                                invocation: review == .forceExact ? .confirmation : .button)
                        }
                    }
                }
            }
        }
        .environment(\.trainerActionPause, model.settingPause)
        .onChange(of: model.boonCatalog.selectedChaosBlessing) { _, _ in model.activateAcquisition(.chaos) }
        .onChange(of: model.boonCatalog.selectedChaosCurse) { _, _ in model.activateAcquisition(.chaos) }
        .onChange(of: model.boonCatalog.selectedExactBoon) { _, _ in model.activateAcquisition(.exact) }
        .onChange(of: model.boonCatalog.exactBoonSearch) { _, _ in
            if model.boonCatalog.acquisitionTarget == .exact { model.activateAcquisition(.exact) }
        }
        .onChange(of: model.boonCatalog.acquisitionRarity) { _, _ in model.activateAcquisition(model.boonCatalog.acquisitionTarget) }
        .onChange(of: model.boonCatalog.acquisitionLevel) { _, _ in model.activateAcquisition(model.boonCatalog.acquisitionTarget) }
        .onChange(of: model.boonCatalog.nativeRarityOrder) { _, _ in model.activateAcquisition(model.boonCatalog.acquisitionTarget) }
        .onChange(of: model.exactBoonOptions.map { $0.id + ":" + $0.rarities.joined(separator: ",") }) { _, _ in
            model.activateAcquisition(model.boonCatalog.acquisitionTarget)
        }
        .onChange(of: model.genericExactBoonOptions.map(\.id), initial: true) { _, ids in
            repairExactSelection(ids)
        }
    }

    private func catalogPicker(
        _ key: String, selection: Binding<String>, options: [BoonOption],
        unselectedKey: String = "hades2.spawn.noItems"
    ) -> some View {
        let selected = options.first { $0.id == selection.wrappedValue }
        let placeholder = text(options.isEmpty ? "hades2.spawn.noItems" : unselectedKey)
        let title = selected.map { Hades2Presentation.boonName($0, using: localization) } ?? placeholder
        let emptySelection: [TrainerPopupMenuEntry] = selected == nil && !options.isEmpty &&
            unselectedKey != "hades2.spawn.noItems"
            ? [.item(id: "", label: TrainerPopupLabel(primary: placeholder), enabled: true, selected: true)] : []
        return TrainerNestedPopupButton(
            title: TrainerPopupLabel(primary: title),
            entries: emptySelection + options.map { option in
                .item(id: option.id,
                      label: TrainerPopupLabel(primary: Hades2Presentation.boonName(option, using: localization)),
                      enabled: true, selected: option.id == selection.wrappedValue,
                      toolTip: Hades2Presentation.description(option.officialDescription, using: localization))
            },
            accessibilityLabel: text(key)
        ) { selection.wrappedValue = $0 }
        .trainerPicker(.layoutAllocated, state: options.isEmpty ? .unavailable : .interactive)
    }

    private func text(_ key: String) -> String {
        localization.string(key)
    }

    private var chaosBlessingOptions: [BoonOption] {
        model.exactBoonOptions.filter { $0.acquisitionMode == "chaosBlessing" }.catalogOrdered()
    }

    private var chaosCurseOptions: [BoonOption] {
        model.exactBoonOptions.filter { $0.acquisitionMode == "chaosCurse" }.catalogOrdered()
    }

    private func isLegacyWellSource(_ option: BoonOption) -> Bool {
        let mode = option.acquisitionMode == "weaponBase" ? "weaponAspect" : option.acquisitionMode
        let section = localization.language == .en ? option.englishSectionTitle : option.sectionTitle
        return mode == "storeTrait"
            || ["WellShop", "RoomShop", "TemporaryEffects"].contains(option.sourceId)
            || section == text("hades2.traits.family.temporary")
    }

    private func exactSourceGroupID(_ option: BoonOption) -> String {
        if let group = option.sourceGroup { return group.id }
        // Compatibility for older snapshots: group by native source identity,
        // never by acquisition strategy or catalog sort rank.
        if isLegacyWellSource(option) { return "native:WellShop_Title" }
        let mode = option.acquisitionMode == "weaponBase" ? "weaponAspect" : option.acquisitionMode
        let systemTitles = [
            "arcana": "CardPlural", "keepsake": "Keepsakes", "familiar": "FamiliarPlural",
            "weaponAspect": "Aspect", "biomeState": "Biome",
        ]
        if let titleID = systemTitles[mode] { return "native:\(titleID)" }
        switch mode {
        case "seleneSpell": return "native:SpellScreenMenu_Title"
        case "seleneTalent": return "native:TalentScreenMenu_Title"
        case "echoLastRunExact": return "native:EchoChoiceMenu_LastRun"
        case "hammerNative": return "native:WeaponUpgradeChoiceMenu_Title"
        default: break
        }
        if !option.sourceId.isEmpty && !option.sourceName.isEmpty && !option.sourceEnglishName.isEmpty {
            return "source:\(option.sourceId)"
        }
        return "trait:\(option.targetID)"
    }

    private func exactSourceTitle(_ option: BoonOption) -> String {
        if let group = option.sourceGroup {
            return localization.language == .en ? group.englishTitle : group.title
        }
        let mode = option.acquisitionMode == "weaponBase" ? "weaponAspect" : option.acquisitionMode
        if isLegacyWellSource(option) { return text("hades2.traits.family.temporary") }
        let legacySystemKey: String? = switch mode {
        case "arcana": "hades2.traits.family.arcana"
        case "keepsake": "hades2.traits.family.keepsake"
        case "familiar": "hades2.traits.family.familiar"
        case "weaponAspect": "hades2.traits.family.weaponAspect"
        case "biomeState": "hades2.traits.family.biomeState"
        default: nil
        }
        if let legacySystemKey { return text(legacySystemKey) }
        let section = localization.language == .en ? option.englishSectionTitle : option.sectionTitle
        let englishSection = option.englishSectionTitle
        if !section.isEmpty && !englishSection.isEmpty { return section }
        let source = localization.language == .en ? option.sourceEnglishName : option.sourceName
        if !source.isEmpty && !option.sourceName.isEmpty && !option.sourceEnglishName.isEmpty { return source }
        return localization.language == .en ? option.englishName : option.name
    }

    private var exactBoonSourceGroups: [ExactBoonSourceGroup] {
        var order: [String] = []
        var titles: [String: String] = [:]
        var buckets: [String: [BoonOption]] = [:]
        for option in model.filteredExactBoonOptions {
            let sourceID = exactSourceGroupID(option)
            if buckets[sourceID] == nil {
                order.append(sourceID)
                titles[sourceID] = exactSourceTitle(option)
                buckets[sourceID] = []
            }
            buckets[sourceID, default: []].append(option)
        }
        return order.map { sourceID in
            ExactBoonSourceGroup(
                id: sourceID,
                title: titles[sourceID] ?? text("hades2.spawn.exactBoons"),
                items: buckets[sourceID] ?? []
            )
        }
    }

    private var selectedExactSourceGroup: ExactBoonSourceGroup? {
        let groups = exactBoonSourceGroups
        if let selected = model.visibleExactBoon {
            return groups.first { $0.id == exactSourceGroupID(selected) }
        }
        return groups.first { $0.id == exactSourceSelection } ?? groups.first
    }

    private var selectedExactItems: [BoonOption] {
        selectedExactSourceGroup?.items ?? []
    }

    private var exactItemSelection: Binding<String> {
        Binding(
            get: { model.visibleExactBoon?.id ?? "" },
            set: { itemID in
                guard !itemID.isEmpty,
                      selectedExactItems.contains(where: { $0.id == itemID }) else { return }
                model.boonCatalog.selectedExactBoon = itemID
            }
        )
    }

    private func selectExactSource(_ sourceID: String) {
        guard sourceID != selectedExactSourceGroup?.id,
              exactBoonSourceGroups.contains(where: { $0.id == sourceID }) else { return }
        exactSourceSelection = sourceID
        model.boonCatalog.selectedExactBoon = ""
    }

    private func repairChaosPairSelections() {
        if !chaosBlessingOptions.contains(where: { $0.id == model.boonCatalog.selectedChaosBlessing }) {
            model.boonCatalog.selectedChaosBlessing = chaosBlessingOptions.first?.id ?? ""
        }
        if !chaosCurseOptions.contains(where: { $0.id == model.boonCatalog.selectedChaosCurse }) {
            model.boonCatalog.selectedChaosCurse = chaosCurseOptions.first?.id ?? ""
        }
    }

    private func repairExactSelection(_ ids: [String]) {
        let keepingManualExactSource = model.boonCatalog.selectedExactBoon.isEmpty
            && !exactSourceSelection.isEmpty
            && model.genericExactBoonOptions.contains(where: { exactSourceGroupID($0) == exactSourceSelection })
        if !keepingManualExactSource && !ids.contains(model.boonCatalog.selectedExactBoon) {
            exactSourceSelection = ""
            model.boonCatalog.selectedExactBoon = ids.first ?? ""
        }
    }
    private var acquisitionRarityAdjustmentHelp: String {
        guard model.boonCatalog.acquisitionRarityAdjustment != .none else { return "" }
        let key = model.acquisitionAllowsCallerRarity
            ? "hades2.acquisition.adjustedRarity" : "hades2.acquisition.gameControlledHint"
        return model.acquisitionAllowsCallerRarity
            ? text(key) + " " + Hades2Presentation.traitRarity(model.boonCatalog.acquisitionRarity, using: localization)
            : text(key)
    }

    /// Session-only settings for the currently active acquisition target.
    /// Neither the source nor the displayed rarity is the natural-offer policy.
    private var acquisitionSettingsRow: some View {
        HStack(spacing: TrainerTheme.inlineGroupSpacing) {
            HStack(spacing: TrainerTheme.inlinePairSpacing) {
                Text(text("hades2.acquisition.level"))
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: true, vertical: false)
                TrainerNumberField(
                    numeric: .count(basis: "new boon level"),
                    text: Binding(
                        get: { model.acquisitionSupportsLevel ? model.boonCatalog.acquisitionLevel : "" },
                        set: { model.boonCatalog.acquisitionLevel = $0 }
                    ),
                    placeholder: "—",
                    accessibilityLabel: text("hades2.acquisition.level"),
                    accessibilityIdentifier: "hades2.acquisition.level",
                    width: theme.inlineFieldWidth,
                    enabled: model.acquisitionSupportsLevel,
                    onCommit: { value in
                        guard value.changed else { return value.text }
                        guard let level = Int(value.text.trimmingCharacters(in: .whitespacesAndNewlines)),
                              (1...999_999).contains(level) else {
                            return value.rejected(message: text("hades2.acquisition.invalidLevel"))
                        }
                        return String(level)
                    }
                )
                .modifier(Hades2DraftGeneration(model: model))
                .id(model.boonCatalog.acquisitionTarget.rawValue + "|" + model.acquisitionTargetDescription)
                .environment(
                    \.trainerUnavailableFieldHelp,
                    model.acquisitionSupportsLevel ? nil : text("hades2.traits.limitation.notMeaningful")
                )
            }

            HStack(spacing: TrainerTheme.inlinePairSpacing) {
                Text(text("hades2.acquisition.rarity"))
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: true, vertical: false)
                Picker(text("hades2.acquisition.rarity"), selection: Binding(
                    get: { model.acquisitionAllowsCallerRarity ? model.boonCatalog.acquisitionRarity : "" },
                    set: { model.selectAcquisitionRarity($0) }
                )) {
                    if !model.acquisitionAllowsCallerRarity {
                        Text(text("hades2.acquisition.gameControlled")).tag("")
                    }
                    ForEach(model.acquisitionRarityOptions, id: \.self) { rarity in
                        Text(Hades2Presentation.traitRarity(rarity, using: localization)).tag(rarity)
                    }
                }
                .labelsHidden()
                .accessibilityIdentifier("hades2.acquisition.rarity")
                .trainerPicker(.compactValue, state: model.acquisitionAllowsCallerRarity ? .interactive : .unavailable)
                .help(acquisitionRarityAdjustmentHelp)
            }
        }
    }

    private static let exactBoonCaptionKeys = [
        "hades2.spawn.chaosBlessing", "hades2.spawn.chaosCurse",
        "hades2.spawn.exactSource", "hades2.spawn.exactTarget",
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

}
