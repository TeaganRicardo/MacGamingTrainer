import SwiftUI
import TrainerCore

struct Hades2BoonAcquisitionPanel: View {
    private struct ExactBoonSourceGroup: Identifiable {
        let id: String
        let title: String
        let items: [BoonOption]
    }

    @Bindable var model: Hades2TrainerModel
    @Environment(\.trainerTheme) private var theme
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @State private var exactSourceSelection = ""

    var body: some View {
        let exactOption = model.visibleExactBoon
        let blessing = model.selectedChaosBlessing
        let curse = model.selectedChaosCurse
        let review = model.acquisitionReviewAction
        return TrainerAcquisitionPanel(
            title: text("hades2.spawn.exactBoons"),
            icon: Hades2WorkbenchIcon.exactBoons,
            search: $model.exactBoonSearch,
            searchPlaceholder: text("hades2.spawn.search"),
            clearLabel: localization.localized("host.search.clear")
        ) {
            acquisitionSettingsRow
        } rows: {
            VStack(alignment: .leading, spacing: 16) {
                if review != nil {
                    TrainerInlineNotice(color: theme.warning) {
                        Text(text("hades2.acquisition.reviewChanged")).font(.caption)
                    }
                    .accessibilityIdentifier("hades2.acquisition.review")
                }
                VStack(alignment: .leading, spacing: 6) {
                    TrainerDualInlinePickerLayout(
                        minimumPickerWidth: 144,
                        maximumPickerWidth: theme.pickerActionMaxWidth,
                        minimumShortcutWidth: theme.shortcutBadgeMinimumWidth,
                        minimumActionWidth: theme.compactActionWidth
                    ) {
                        exactBoonCaption("hades2.spawn.chaosBlessing")
                        Picker(text("hades2.spawn.chaosBlessing"), selection: $model.selectedChaosBlessing) {
                            if chaosBlessingOptions.isEmpty {
                                Text(text("hades2.spawn.noItems")).tag("")
                            }
                            ForEach(chaosBlessingOptions) { option in
                                Text(Hades2Presentation.boonName(option, using: localization)).tag(option.id)
                            }
                        }
                        .labelsHidden()
                        .trainerPicker(.layoutAllocated, state: !chaosBlessingOptions.isEmpty ? .interactive : .unavailable)

                        exactBoonCaption("hades2.spawn.chaosCurse")
                        Picker(text("hades2.spawn.chaosCurse"), selection: $model.selectedChaosCurse) {
                            if chaosCurseOptions.isEmpty {
                                Text(text("hades2.spawn.noItems")).tag("")
                            }
                            ForEach(chaosCurseOptions) { option in
                                Text(Hades2Presentation.boonName(option, using: localization)).tag(option.id)
                            }
                        }
                        .labelsHidden()
                        .trainerPicker(.layoutAllocated, state: !chaosCurseOptions.isEmpty ? .interactive : .unavailable)

                        exactBoonShortcut(.acquireChaosPair)
                        TrainerSecondaryActionButton(
                            title: text(review == .chaos
                                ? "hades2.acquisition.confirm" : "hades2.spawn.acquire"),
                            enabled: model.canAcquireChaosPair
                                && chaosBlessingOptions.contains(where: { $0.id == blessing })
                                && chaosCurseOptions.contains(where: { $0.id == curse }),
                            widthRole: .compactRow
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

                    HStack(spacing: 6) {
                        Text(text("hades2.spawn.chaosEncounters"))
                            .font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: true, vertical: false)
                        TrainerNumberField(
                            text: $model.chaosEncounters,
                            accessibilityLabel: text("hades2.spawn.chaosEncounters"),
                            accessibilityIdentifier: "hades2.spawn.chaosEncounters",
                            width: theme.inlineFieldWidth,
                            enabled: !chaosBlessingOptions.isEmpty && !chaosCurseOptions.isEmpty,
                            onCommit: { completion in
                                guard completion.changed else { return completion.text }
                                guard let count = Int(completion.text.trimmingCharacters(in: .whitespacesAndNewlines)),
                                      (1...100).contains(count) else {
                                    return completion.rejected(message: text("hades2.error.chaosEncountersRange"))
                                }
                                return String(count)
                            }
                        )
                        .modifier(Hades2DraftGeneration(model: model))
                    }
                }

                TrainerDualInlinePickerLayout(
                    minimumPickerWidth: 144,
                    maximumPickerWidth: theme.pickerActionMaxWidth,
                    minimumShortcutWidth: theme.shortcutBadgeMinimumWidth,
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
                    Picker(text("hades2.spawn.exactTarget"), selection: exactItemSelection) {
                        if selectedExactItems.isEmpty {
                            Text(text("hades2.spawn.noItems")).tag("")
                        } else if exactOption == nil {
                            Text(text("hades2.acquisition.chooseReward")).tag("")
                        }
                        ForEach(selectedExactItems) { option in
                            Text(Hades2Presentation.boonName(option, using: localization)).tag(option.id)
                        }
                    }
                    .labelsHidden()
                    .trainerPicker(.layoutAllocated, state: !selectedExactItems.isEmpty ? .interactive : .unavailable)

                    exactBoonShortcut(.acquireExactBoon)
                    TrainerSecondaryActionButton(
                        title: text(review == .exact
                            ? "hades2.acquisition.confirm" : "hades2.spawn.acquire"),
                        enabled: model.canAcquireExactReward && exactOption != nil,
                        widthRole: .compactRow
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
                            enabled: model.canAcquireExactReward,
                            widthRole: .automatic
                        ) {
                            _ = model.acquireExactBoon(option.id, force: true,
                                invocation: review == .forceExact ? .confirmation : .button)
                        }
                    }
                }
            }
        }
        .onChange(of: model.selectedChaosBlessing) { _, _ in model.activateAcquisition(.chaos) }
        .onChange(of: model.selectedChaosCurse) { _, _ in model.activateAcquisition(.chaos) }
        .onChange(of: model.selectedExactBoon) { _, _ in model.activateAcquisition(.exact) }
        .onChange(of: model.exactBoonSearch) { _, _ in
            if model.acquisitionTarget == .exact { model.activateAcquisition(.exact) }
        }
        .onChange(of: model.acquisitionRarity) { _, _ in model.activateAcquisition(model.acquisitionTarget) }
        .onChange(of: model.acquisitionLevel) { _, _ in model.activateAcquisition(model.acquisitionTarget) }
        .onChange(of: model.nativeRarityOrder) { _, _ in model.activateAcquisition(model.acquisitionTarget) }
        .onChange(of: model.exactBoonOptions.map { $0.id + ":" + $0.rarities.joined(separator: ",") }) { _, _ in
            model.activateAcquisition(model.acquisitionTarget)
        }
        .onChange(of: model.genericExactBoonOptions.map(\.id), initial: true) { _, ids in
            repairExactSelection(ids)
        }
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
                model.selectedExactBoon = itemID
            }
        )
    }

    private func selectExactSource(_ sourceID: String) {
        guard sourceID != selectedExactSourceGroup?.id,
              exactBoonSourceGroups.contains(where: { $0.id == sourceID }) else { return }
        exactSourceSelection = sourceID
        model.selectedExactBoon = ""
    }

    private func repairChaosPairSelections() {
        if !chaosBlessingOptions.contains(where: { $0.id == model.selectedChaosBlessing }) {
            model.selectedChaosBlessing = chaosBlessingOptions.first?.id ?? ""
        }
        if !chaosCurseOptions.contains(where: { $0.id == model.selectedChaosCurse }) {
            model.selectedChaosCurse = chaosCurseOptions.first?.id ?? ""
        }
    }

    private func repairExactSelection(_ ids: [String]) {
        let keepingManualExactSource = model.selectedExactBoon.isEmpty
            && !exactSourceSelection.isEmpty
            && model.genericExactBoonOptions.contains(where: { exactSourceGroupID($0) == exactSourceSelection })
        if !keepingManualExactSource && !ids.contains(model.selectedExactBoon) {
            exactSourceSelection = ""
            model.selectedExactBoon = ids.first ?? ""
        }
    }
    /// Session-only settings for the currently active acquisition target.
    /// Neither the source nor the displayed rarity is the natural-offer policy.
    private var acquisitionSettingsRow: some View {
        HStack(spacing: 6) {
            Text(text("hades2.acquisition.level"))
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: true, vertical: false)
            TrainerNumberField(
                text: Binding(
                    get: { model.acquisitionSupportsLevel ? model.acquisitionLevel : "" },
                    set: { model.acquisitionLevel = $0 }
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
            .id(model.acquisitionTarget.rawValue + "|" + model.acquisitionTargetDescription)

            Text(text("hades2.acquisition.rarity"))
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: true, vertical: false)
            Picker(text("hades2.acquisition.rarity"), selection: Binding(
                get: { model.acquisitionAllowsCallerRarity ? model.acquisitionRarity : "" },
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

            if model.acquisitionRarityAdjustment != .none {
                let key = model.acquisitionAllowsCallerRarity
                    ? "hades2.acquisition.adjustedRarity" : "hades2.acquisition.gameControlledHint"
                Text(model.acquisitionAllowsCallerRarity
                     ? text("hades2.acquisition.adjustedRarityCompact") + " " + Hades2Presentation.traitRarity(model.acquisitionRarity, using: localization)
                     : text("hades2.acquisition.gameControlledCompact"))
                    .font(.caption2).foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .help(model.acquisitionAllowsCallerRarity
                        ? text(key) + " " + Hades2Presentation.traitRarity(model.acquisitionRarity, using: localization)
                        : text(key))
                    .accessibilityIdentifier("hades2.acquisition.adjustment")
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

    private func exactBoonShortcut(_ action: ShortcutAction) -> some View {
        ZStack(alignment: .leading) {
            TrainerShortcutBadgeSlot(text: model.shortcutText(.acquireChaosPair)).hidden()
            TrainerShortcutBadgeSlot(text: model.shortcutText(.acquireExactBoon)).hidden()
            TrainerShortcutBadgeSlot(text: model.shortcutText(action))
        }
    }
}
