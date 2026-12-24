import SwiftUI
import TrainerCore

struct HadesGatheringPanel: View {
    let model: HadesModel
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @Environment(\.trainerTheme) private var theme
    @State private var resource = "MetaPoints"
    @State private var amount = "100"
    @State private var capturedTarget: HadesHeroTarget?
    @State private var fishingInput = ""
    @State private var fishingEditing = false
    @State private var fishingEditOwner: HadesModel.OccurrenceActionOwner?

    private func text(_ key: String) -> String { localization.string(key) }

    private func gain() {
        guard let value = Double(amount), value.isFinite, value.rounded() == value,
              value >= 1, value <= 1_000_000 else { model.rejectInvalidValue(); return }
        model.gainResource(resource, amount: value, target: capturedTarget ?? model.target)
    }

    var body: some View {
        let profileGeneration = model.profileDraftGeneration
        return VStack(spacing: 1) {
            TrainerLabeledControlRow(title: text("hades.gainResource"), icon: HadesResourceIcon.icon(for: resource), tint: model.canMutate ? theme.accent : theme.inactive, emphasized: false, layout: .pickerAction) {
                let moneyDescription = HadesDescription.tooltip(model.workbenchDisplay.worldDescription("Money"), using: localization)
                HadesDescriptionPopup(
                    label: text("hades.resources"), selection: $resource,
                    groups: [.init(options: [
                        .init(id: "Money", title: text("hades.money"), description: moneyDescription),
                    ] + model.workbenchDisplay.resources.map { row in
                        .init(id: row.id, title: row.name(language: localization.language.rawValue),
                              description: HadesDescription.tooltip(row.descriptions, using: localization))
                    })],
                    placeholder: text("hades.resources"), width: .rowAction,
                    enabled: !model.workbenchDisplay.resources.isEmpty || moneyDescription != nil || model.canMutate
                )
                TrainerNumberField(
                    numeric: .count(basis: "resource gain amount"),
                    text: $amount, accessibilityLabel: text("hades.gainAmount"), width: theme.resourceFieldWidth,
                    enabled: model.canMutate,
                    onEditingChanged: { editing in if editing { capturedTarget = model.target } },
                    onCommit: { $0.text }
                )
                .environment(\.trainerUnavailableFieldHelp,
                    model.liveEditUnavailableReason.map { localization.string($0) })
                TrainerSecondaryActionButton(title: text("hades.gain"), enabled: model.canMutate,
                    helpText: model.liveEditUnavailableReason.map { localization.string($0) },
                    accessibilityLabel: text("hades.gainResource"), action: gain)
            }
            let fishingReason = model.shortcutUnavailableReason(.generateFishing, for: .presentation)
            let unavailableHelp = model.intentUnavailableReason.map { localization.string($0) }
            TrainerPercentageSettingRow(
                title: text("hades.fishing.title"),
                icon: HadesShortcutAction.generateFishing.icon,
                input: $fishingInput,
                hasOverride: model.rooms.fishingChance != nil,
                enabled: model.canEditIntent,
                probabilityLabel: text("hades.fishing.probability"),
                nativeLabel: text("hades.occurrence.native"),
                resetLabel: text("hades.occurrence.resetToNative"),
                probabilityHelp: unavailableHelp ?? text("hades.fishing.probabilityHelp"),
                onEditingChanged: { editing in
                    fishingEditing = editing
                    fishingEditOwner = editing ? model.occurrenceActionOwner : nil
                },
                onCommit: { completion in
                    model.completeTextEdit(
                        .fishingChance,
                        text: completion.text,
                        changed: completion.changed,
                        target: nil,
                        profileDraftGeneration: profileGeneration,
                        followsPairedAction: completion.followsPairedAction
                    ) { token in
                        _ = completion.rejected(message: localization.string(token))
                    }
                },
                onReset: {
                    fishingEditing = false
                    model.setFishingChance(nil)
                },
                actionLabel: text("hades.generate"),
                actionShortcutText: model.shortcutText(.generateFishing),
                actionHelp: fishingReason.map { localization.string($0) } ?? text("hades.fishingHelp"),
                actionEnabled: fishingReason == nil && model.rooms.pairedOccurrence != .generateFishing,
                actionAccessibilityLabel: text("hades.generateFishing"),
                onAction: { _ = model.generateFishing() },
                actionEditIsCurrent: { fishingEditOwner != nil && fishingEditOwner == model.occurrenceActionOwner }
            )
            .environment(\.trainerActionPause, model.settingPause)
            .environment(\.trainerDraftGeneration, profileGeneration)
            .onChange(of: profileGeneration) { _, _ in
                fishingEditing = false
                fishingInput = model.rooms.fishingChance.map(HadesModel.displayText) ?? ""
            }
            .environment(\.trainerUnavailableFieldHelp, unavailableHelp)
            .onChange(of: model.rooms.fishingChance, initial: true) { _, value in
                if !fishingEditing {
                    fishingInput = value.map(HadesModel.displayText) ?? ""
                }
            }
            .onChange(of: model.rooms.fishingChanceRevision) { _, _ in
                if !fishingEditing {
                    fishingInput = model.rooms.fishingChance.map(HadesModel.displayText) ?? ""
                }
            }
        }
        .trainerGroupedRows()
    }
}

struct HadesRoomsPanel: View {
    let model: HadesModel
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @Environment(\.trainerTheme) private var theme
    @State private var chaosGateInput = ""
    @State private var chaosGateEditing = false
    @State private var chaosGateEditOwner: HadesModel.OccurrenceActionOwner?

    private static let worldActionGodIDs: Set<String> = [
        "ZeusUpgrade", "PoseidonUpgrade", "AthenaUpgrade", "AphroditeUpgrade", "AresUpgrade",
        "ArtemisUpgrade", "DionysusUpgrade", "DemeterUpgrade", "HermesUpgrade",
    ]

    private static let worldActionReasonIDs: Set<String> = [
        "biome_depth_too_high",
        "biome_depth_too_low",
        "door_forced_destination",
        "door_forced_room_set",
        "door_returns_to_previous_room",
        "game_state_requirements",
        "global_forced_destination",
        "god_eligibility_requires_rng",
        "god_eligibility_unavailable",
        "god_limit",
        "god_not_eligible",
        "max_appearances_this_biome",
        "max_creations_this_run",
        "native_forced_room_present",
        "native_ineligible",
        "no_room_route",
        "reward_eligibility_probe_error",
        "reward_eligibility_requires_rng",
        "reward_eligibility_unavailable",
        "reward_not_available",
        "reward_not_eligible",
        "reward_not_in_current_store",
        "reward_store_name_missing",
        "reward_store_unavailable",
        "room_eligibility_probe_error",
        "room_eligibility_requires_rng",
        "room_eligibility_unavailable",
        "room_excluded_by_exit_rules",
        "room_has_fixed_reward_category",
        "room_has_forced_reward",
        "room_linked_route_required",
        "room_max_appearances_this_run",
        "room_miniboss_wing_required",
        "room_no_reward",
        "room_reward_deferred",
        "room_same_as_source",
        "room_starting_not_allowed",
        "room_wrong_wing_end",
        "source_forced_room_set",
        "source_linked_destination",
        "source_next_room_set",
        "source_persistent_door_rooms",
        "source_uses_previous_room_set",
    ]

    private func text(_ key: String) -> String { localization.string(key) }
    private var doors: [HadesWorldDoor] { model.rooms.world?.doors ?? [] }
    private func termName(_ identifier: String) -> String {
        model.workbenchDisplay.worldTerm(identifier, language: localization.language) ?? text("hades.chamberObject")
    }
    private func worldActionReason(_ id: String?) -> String? {
        guard let id, !id.isEmpty else { return nil }
        let known = Self.worldActionReasonIDs.contains(id) ? id : "native_ineligible"
        let key = "hades.worldActions.unavailable.\(known)"
        let localized = text(key)
        return localized == key ? text("hades.worldActions.unavailable.native_ineligible") : localized
    }
    private func worldActionRoomLabel(_ id: String) -> String {
        if id == "current" { return text("hades.worldActions.currentRoom") }
        switch id {
        case "combat", "miniboss", "story", "shop", "reprieve":
            return text("hades.worldActions.route.\(id)")
        default:
            return text("hades.worldActions.unknownRoom")
        }
    }
    private func worldDescription(_ id: String?) -> String? {
        guard let id else { return nil }
        return HadesDescription.tooltip(model.workbenchDisplay.worldDescription(id), using: localization)
    }

    private func worldActionRewardLabel(_ id: String) -> String {
        if let reward = model.rooms.worldRewards.first(where: { $0.id == id }) {
            return reward.name(language: localization.language)
        }
        if id.hasSuffix("RunProgress") {
            let baseID = String(id.dropLast("RunProgress".count))
            if let reward = model.rooms.worldRewards.first(where: { $0.id == baseID }) {
                return reward.name(language: localization.language)
            }
        }
        switch id {
        case "Story": return text("hades.worldActions.route.story")
        case "Shop": return text("hades.worldActions.route.shop")
        case "Boon": return text("hades.worldActions.boonReward")
        default: return text("hades.worldActions.unknownReward")
        }
    }
    private func worldActionPopupLabel(_ label: String, enabled: Bool = true,
                                       reason: String? = nil, warning: String? = nil) -> TrainerPopupLabel {
        if !enabled {
            let reasonText = worldActionReason(reason ?? "native_ineligible") ?? ""
            return TrainerPopupLabel(primary: label, mutedSuffixes: reasonText.isEmpty ? [] : [" · \(reasonText)"])
        }
        guard let warningText = worldActionReason(warning) else { return TrainerPopupLabel(primary: label) }
        return TrainerPopupLabel(primary: label, mutedSuffixes: [" · ⚠︎ \(warningText)"])
    }
    /// `Exit 1 · Combat · Zeus`: what the door holds now, as the game reports it.
    private func worldExitLabel(_ door: HadesWorldDoor, index: Int) -> TrainerPopupLabel {
        let primary = localization.string("hades.worldActions.exitNumber", arguments: [String(index + 1)])
        var metadata: [String] = []
        if !door.effectiveRoomKind.isEmpty {
            metadata.append(worldActionRoomLabel(door.effectiveRoomKind))
        } else {
            metadata.append(
                door.roomName?.isEmpty == false
                    ? worldActionRoomLabel(door.roomName!)
                    : text("hades.worldActions.unknownTarget")
            )
        }
        if door.reward.isEmpty {
            metadata.append(text("hades.worldActions.noReward"))
        } else if door.reward != "Empty",
                  !(door.reward == "Story" && door.effectiveRoomKind == "story"),
                  !(door.reward == "Shop" && door.effectiveRoomKind == "shop") {
            metadata.append(worldActionRewardLabel(door.reward))
        }
        return TrainerPopupLabel(primary: primary, mutedSuffixes: metadata.map { " · " + $0 })
    }
    private func worldExitChoiceLabel(_ choice: HadesWorldExitChoice, in exit: HadesWorldDoor) -> TrainerPopupLabel {
        let room = worldActionRoomLabel(choice.room)
        let reward: String?
        if let chosen = choice.reward {
            reward = worldActionRewardLabel(chosen)
        } else {
            let acceptsReward = exit.roomTargets.first { $0.id == choice.room }?.acceptsReward ?? false
            reward = acceptsReward ? text("hades.worldActions.anyReward") : nil
        }
        return worldExitChoiceItemLabel(room, choice: choice, in: exit, metadata: reward.map { [" · " + $0] } ?? [])
    }

    private func worldExitChoiceItemLabel(_ label: String, choice: HadesWorldExitChoice,
                                          in exit: HadesWorldDoor, enabled: Bool = true,
                                          reason: String? = nil, metadata: [String] = []) -> TrainerPopupLabel {
        guard enabled else { return worldActionPopupLabel(label, enabled: false, reason: reason) }
        let room = exit.roomTargets.first { $0.id == choice.room }
        let reward = exit.rewardTargets.first { $0.id == choice.reward }
        let warnings = [choice.reward != nil && exit.isCurrentRoom(choice.room)
            ? exit.rewardWarning : room?.warning, reward?.warning]
        var seen = Set<String>()
        let suffixes = warnings
            .compactMap { $0 }
            .filter { seen.insert($0).inserted }
            .compactMap { worldActionReason($0).map { " · ⚠︎ \($0)" } }
        return TrainerPopupLabel(primary: label, mutedSuffixes: metadata + suffixes)
    }
    private func worldExitRewardEntries(_ exit: HadesWorldDoor, room: HadesWorldActionTarget) -> [TrainerPopupMenuEntry] {
        let rewardRank = Dictionary(uniqueKeysWithValues: model.rooms.worldRewards.enumerated().map { ($1.id, $0) })
        let orderedRewards = exit.rewardTargets.sorted {
            (rewardRank[$0.id] ?? Int.max) < (rewardRank[$1.id] ?? Int.max)
        }
        let gods = orderedRewards.filter { Self.worldActionGodIDs.contains($0.id) }
        let others = orderedRewards.filter { !Self.worldActionGodIDs.contains($0.id) }
        var entries: [TrainerPopupMenuEntry] = []
        if exit.offersAnyReward(room) {
            let choice = HadesWorldExitChoice(room: room.id)
            entries.append(.item(
                id: choice.id,
                label: worldExitChoiceItemLabel(text("hades.worldActions.anyReward"), choice: choice, in: exit),
                enabled: true,
                selected: model.rooms.selectedWorldExitTarget == choice.id
            ))
        }
        if !gods.isEmpty {
            entries.append(.sectionHeader(text("hades.worldActions.gods")))
            for reward in gods {
                let choice = HadesWorldExitChoice(room: room.id, reward: reward.id)
                entries.append(.item(
                    id: choice.id,
                    label: worldExitChoiceItemLabel(worldActionRewardLabel(reward.id), choice: choice, in: exit,
                        enabled: reward.enabled, reason: reward.reason),
                    enabled: reward.enabled,
                    selected: model.rooms.selectedWorldExitTarget == choice.id,
                    toolTip: worldDescription(reward.id)
                ))
            }
        }
        if !others.isEmpty {
            entries.append(.sectionHeader(text("hades.worldActions.rewards")))
            for reward in others {
                let choice = HadesWorldExitChoice(room: room.id, reward: reward.id)
                entries.append(.item(
                    id: choice.id,
                    label: worldExitChoiceItemLabel(worldActionRewardLabel(reward.id), choice: choice, in: exit,
                        enabled: reward.enabled, reason: reward.reason),
                    enabled: reward.enabled,
                    selected: model.rooms.selectedWorldExitTarget == choice.id,
                    toolTip: worldDescription(reward.id)
                ))
            }
        }
        return entries
    }
    private func worldExitTargetMenu(_ exit: HadesWorldDoor?) -> some View {
        let title: TrainerPopupLabel
        let selectedReward: String?
        if let exit, let lease = exit.activeLease {
            title = worldExitChoiceLabel(lease.choice, in: exit)
            selectedReward = lease.choice.reward
        } else if let exit, let choice = model.rooms.selectedWorldExitChoice, exit.isEnabled(choice) {
            title = worldExitChoiceLabel(choice, in: exit)
            selectedReward = choice.reward
        } else {
            title = TrainerPopupLabel(primary: text("hades.worldActions.noTarget"))
            selectedReward = nil
        }
        let entries: [TrainerPopupMenuEntry]
        if let exit {
            entries = exit.roomTargets.map { room in
                if room.acceptsReward {
                    return .submenu(
                        label: worldActionPopupLabel(worldActionRoomLabel(room.id), enabled: room.enabled,
                            reason: room.reason),
                        enabled: room.enabled,
                        entries: worldExitRewardEntries(exit, room: room)
                    )
                }
                let choice = HadesWorldExitChoice(room: room.id)
                return .item(
                    id: choice.id,
                    label: worldExitChoiceItemLabel(worldActionRoomLabel(room.id), choice: choice, in: exit,
                        enabled: room.enabled, reason: room.reason),
                    enabled: room.enabled,
                    selected: model.rooms.selectedWorldExitTarget == choice.id
                )
            }
        } else {
            entries = []
        }
        return TrainerNestedPopupButton(
            title: title,
            entries: entries,
            accessibilityLabel: text("hades.worldActions.target"),
            accessibilityIdentifier: "hades.worldActions.target",
            toolTip: worldDescription(selectedReward)
        ) { selectedID in
            model.rooms.selectedWorldExitTarget = selectedID
        }
    }
    private func occurrenceLabel(_ target: HadesWorldOccurrenceTarget) -> String {
        text("hades.occurrence.target.\(target.sourceId)")
    }

    /// The world catalog assigns each reward its section; sections keep catalog order.
    private func rewardSections(_ group: HadesRewardGroup) -> [TrainerPickerSection<HadesWorldReward>] {
        var order: [String] = []
        var titles: [String: String] = [:]
        var buckets: [String: [HadesWorldReward]] = [:]
        for reward in model.rooms.rewards(in: group) {
            if buckets[reward.section] == nil {
                order.append(reward.section)
                titles[reward.section] = reward.sectionNames?[localization.language.rawValue]
                    ?? text("hades.rewardSection.\(reward.section)")
            }
            buckets[reward.section, default: []].append(reward)
        }
        return order.enumerated().map { index, section in
            TrainerPickerSection(id: index, title: titles[section] ?? "", items: buckets[section] ?? [])
        }
    }

    /// Hades II's Generate row: grouped picker, shortcut badge, then Generate.
    private func spawnRow(_ group: HadesRewardGroup, title key: String, icon: TrainerSemanticIcon) -> some View {
        let reason = model.rewardActionUnavailableReason(group, for: .presentation)
        return TrainerGroupedOptionPicker(
            title: text(key),
            icon: icon,
            pickerLabel: text(key),
            selection: Binding(get: { model.rooms.selectedRewards[group] ?? "" },
                               set: { model.rooms.selectedRewards[group] = $0 }),
            sections: rewardSections(group),
            enabled: true,
            actionEnabled: reason == nil,
            inline: true,
            emptyLabel: text("hades.spawn.noItems"),
            actionTitle: text("hades.generate"),
            shortcutText: model.shortcutText(group.shortcut),
            itemLabel: { $0.name(language: localization.language) },
            itemDescription: { worldDescription($0.id) },
            actionHelp: reason.map { localization.string($0) },
            onAction: { _ = model.spawnReward($0, in: group) }
        )
        .environment(\.trainerActionPause, model.settingPause)
    }

    private var worldExitRow: some View {
        let exit = model.rooms.selectedWorldExit
        let reason = model.shortcutUnavailableReason(.applyWorldExit, for: .presentation)
        return TrainerDualPickerActionRow(
            title: text("hades.worldActions.modifyExit"),
            icon: HadesShortcutAction.applyWorldExit.icon,
            tint: model.canSelectWorldExit ? theme.accent : theme.inactive,
            emphasized: model.rooms.selectedWorldExitLease != nil
        ) {
            HadesDescriptionPopup(
                label: text("hades.worldActions.exit"), accessibilityIdentifier: "hades.worldActions.currentExit",
                selection: Binding(
                    get: { model.rooms.selectedWorldExitToken },
                    set: {
                        model.rooms.selectedWorldExitToken = $0
                        model.rooms.repairWorldActionSelection()
                    }
                ),
                groups: [.init(options: doors.enumerated().map { index, door in
                    .init(id: door.effectiveDoorToken, label: worldExitLabel(door, index: index),
                          description: worldDescription(door.reward))
                })],
                placeholder: text("hades.worldActions.noExit"), width: .layoutAllocated,
                enabled: model.canSelectWorldExit
            )
        } secondPicker: {
            worldExitTargetMenu(exit)
                .trainerPicker(
                    .layoutAllocated,
                    state: model.canSelectWorldExitTarget ? .interactive : .unavailable
                )
        } shortcut: {
            TrainerShortcutBadgeSlot(text: model.shortcutText(.applyWorldExit))
        } action: {
            TrainerSecondaryActionButton(
                title: text(model.rooms.selectedWorldExitLease != nil ? "hades.worldActions.undo" : "hades.apply"),
                enabled: reason == nil,
                latched: model.rooms.selectedWorldExitLease != nil,
                subduedLatched: true,
                widthRole: .compactRow,
                helpText: reason.map { localization.string($0) }
                    ?? text(model.rooms.selectedWorldExitLease != nil ? "hades.worldActions.undo" : "hades.apply"),
                accessibilityLabel: text("hades.worldActions.modifyExit") + ", "
                    + text(model.rooms.selectedWorldExitLease != nil ? "hades.worldActions.undo" : "hades.apply")
            ) {
                _ = model.toggleSelectedWorldExit()
            }
            .environment(\.trainerActionPause, model.settingPause)
            .accessibilityIdentifier("hades.worldActions.apply")
        }
    }

    private var worldOccurrenceRow: some View {
        let targets = model.rooms.worldOccurrenceTargets
        let characters = targets.filter { $0.kind == "character" }
        let shops = targets.filter { $0.kind == "shop" }
        let pending = model.rooms.worldOccurrenceLease != nil
        let reason = model.shortcutUnavailableReason(.applyWorldOccurrence, for: .presentation)
        return TrainerLabeledControlRow(
            title: text("hades.occurrence.title"),
            icon: HadesShortcutAction.applyWorldOccurrence.icon,
            tint: model.canSelectWorldOccurrence ? theme.accent : theme.inactive,
            emphasized: pending,
            layout: .pickerAction
        ) {
            let groups = [("hades.occurrence.characters", characters), ("hades.occurrence.shop", shops)]
                .filter { !$0.1.isEmpty }
                .map { key, entries in
                    HadesDescriptionPopup.Group(title: text(key), options: entries.map { target in
                        .init(id: target.id, title: occurrenceLabel(target), description: worldDescription(target.id))
                    })
                }
            HadesDescriptionPopup(
                label: text("hades.occurrence.title"), selection: Bindable(model.rooms).selectedWorldOccurrenceTarget,
                groups: groups, placeholder: text("hades.occurrence.noTarget"), width: .rowAction,
                enabled: model.canSelectWorldOccurrence && !pending && !targets.isEmpty
            )
            TrainerShortcutBadgeSlot(text: model.shortcutText(.applyWorldOccurrence))
            TrainerSecondaryActionButton(
                title: text(pending ? "hades.cancel" : "hades.apply"),
                enabled: reason == nil,
                latched: pending,
                subduedLatched: true,
                helpText: reason.map { localization.string($0) } ?? text(pending ? "hades.cancel" : "hades.apply"),
                accessibilityLabel: text("hades.occurrence.title") + ", " + text(pending ? "hades.cancel" : "hades.apply")
            ) {
                _ = model.toggleWorldOccurrence()
            }
            .environment(\.trainerActionPause, model.settingPause)
        }
    }

    private var chamberObjectRow: some View {
        let objects = model.rooms.world?.chamberObjectChoices ?? []
        let reason = model.shortcutUnavailableReason(.generateChamberObject, for: .presentation)
        let help = reason.map { localization.string($0) } ?? text("hades.chamberObject.help")
        let selection = Binding<String>(
            get: { objects.contains(model.rooms.selectedChamberObject) ? model.rooms.selectedChamberObject : "" },
            set: { if !$0.isEmpty { model.rooms.selectedChamberObject = $0 } }
        )
        return TrainerLabeledControlRow(
            title: text("hades.chamberObject"),
            icon: HadesShortcutAction.generateChamberObject.icon,
            tint: model.canSelectChamberObject ? theme.accent : theme.inactive,
            emphasized: false,
            helpText: help,
            layout: .pickerAction
        ) {
            HadesDescriptionPopup(
                label: text("hades.chamberObject"), accessibilityIdentifier: "hades.chamberObject.selection",
                selection: selection,
                groups: [.init(options: objects.map {
                    .init(id: $0, title: termName($0), description: worldDescription($0))
                })],
                placeholder: text("hades.chamberObject.empty"), width: .rowAction,
                enabled: model.canSelectChamberObject, fallbackHelp: help
            )
            TrainerShortcutBadgeSlot(text: model.shortcutText(.generateChamberObject))
            TrainerSecondaryActionButton(
                title: text("hades.generate"),
                enabled: reason == nil,
                helpText: help,
                accessibilityLabel: text("hades.chamberObject")
            ) {
                _ = model.generateSelectedChamberObject()
            }
            .environment(\.trainerActionPause, model.settingPause)
        }
    }

    private var chaosGateRow: some View {
        let profileGeneration = model.profileDraftGeneration
        let reason = model.shortcutUnavailableReason(.generateChaosGate, for: .presentation)
        let unavailableHelp = model.intentUnavailableReason.map { localization.string($0) }
        return TrainerPercentageSettingRow(
            title: text("hades.chaosGate.title"),
            icon: HadesShortcutAction.generateChaosGate.icon,
            input: $chaosGateInput,
            hasOverride: model.rooms.chaosGateChance != nil,
            enabled: model.canEditIntent,
            probabilityLabel: text("hades.chaosGate.probability"),
            nativeLabel: text("hades.occurrence.native"),
            resetLabel: text("hades.occurrence.resetToNative"),
            probabilityHelp: unavailableHelp ?? text("hades.chaosGate.probabilityHelp"),
            onEditingChanged: { editing in
                chaosGateEditing = editing
                chaosGateEditOwner = editing ? model.occurrenceActionOwner : nil
            },
            onCommit: { completion in
                model.completeTextEdit(
                    .chaosGateChance,
                    text: completion.text,
                    changed: completion.changed,
                    target: nil,
                    profileDraftGeneration: profileGeneration,
                    followsPairedAction: completion.followsPairedAction
                ) { token in
                    _ = completion.rejected(message: localization.string(token))
                }
            },
            onReset: {
                chaosGateEditing = false
                model.setChaosGateChance(nil)
            },
            actionLabel: text("hades.generate"),
            actionShortcutText: model.shortcutText(.generateChaosGate),
            actionHelp: reason.map { localization.string($0) } ?? text("hades.chaosGateHelp"),
            actionEnabled: reason == nil && model.rooms.pairedOccurrence != .generateChaosGate,
            actionAccessibilityLabel: text("hades.generateChaosGate"),
            onAction: { _ = model.generateChaosGate() },
            actionEditIsCurrent: { chaosGateEditOwner != nil && chaosGateEditOwner == model.occurrenceActionOwner }
        )
        .environment(\.trainerActionPause, model.settingPause)
        .environment(\.trainerDraftGeneration, profileGeneration)
        .onChange(of: profileGeneration) { _, _ in
            chaosGateEditing = false
            chaosGateInput = model.rooms.chaosGateChance.map(HadesModel.displayText) ?? ""
        }
        .environment(\.trainerUnavailableFieldHelp, unavailableHelp)
        .onChange(of: model.rooms.chaosGateChance, initial: true) { _, value in
            if !chaosGateEditing {
                chaosGateInput = value.map(HadesModel.displayText) ?? ""
            }
        }
        .onChange(of: model.rooms.chaosGateChanceRevision) { _, _ in
            if !chaosGateEditing {
                chaosGateInput = model.rooms.chaosGateChance.map(HadesModel.displayText) ?? ""
            }
        }
    }

    var body: some View {
        let roomActionShortcuts = [HadesShortcutAction.applyWorldExit, .applyWorldOccurrence].map(model.shortcutText)
        return TrainerSection(title: text(HadesWorkbenchSection.rooms.titleKey), icon: HadesWorkbenchSection.rooms.icon) {
            worldExitRow
                .trainerShortcutBadgeLane(roomActionShortcuts)
                .trainerGroupedRows()

            worldOccurrenceRow
                .trainerShortcutBadgeLane(roomActionShortcuts)
                .trainerGroupedRows()

            chamberObjectRow
                .trainerGroupedRows()

            chaosGateRow
                .trainerGroupedRows()

            VStack(spacing: 1) {
                spawnRow(.olympian, title: "hades.spawn.olympianBoons", icon: HadesShortcutAction.spawnOlympian.icon)
                spawnRow(.pickup, title: "hades.spawn.pickupRewards", icon: HadesShortcutAction.spawnPickup.icon)
                spawnRow(.special, title: "hades.spawn.characterRewards", icon: HadesShortcutAction.spawnSpecial.icon)
            }
            .trainerShortcutBadgeLane(HadesRewardGroup.allCases.map { model.shortcutText($0.shortcut) })
            .trainerGroupedRows()
        }
        .onChange(of: doors, initial: true) { _, _ in
            model.rooms.repairWorldActionSelection()
        }
    }
}
