import SwiftUI
import TrainerCore

struct Hades2RoomsSection: View {
    let model: Hades2TrainerModel
    @Environment(\.trainerTheme) private var theme
    @EnvironmentObject private var localization: TrainerLocalizationStore

    var body: some View {
        let choices = rewardChoices
        let roomActionShortcuts = [ShortcutAction.applyWorldExit, .applyNextOccurrence].map(model.shortcutText)
        return TrainerSection(title: text("hades2.section.roomsAndRewards"), icon: Hades2WorkbenchSection.rooms.icon) {
            worldExitPanel.trainerShortcutBadgeLane(roomActionShortcuts)
            nextOccurrencePanel.trainerShortcutBadgeLane(roomActionShortcuts)
            Hades2ChamberFacilityPanel(model: model)
            Hades2ChaosGatePanel(model: model)
            rewardSpawningPanel(choices)
        }
        .trainerSectionTarget(Hades2WorkbenchSection.rooms.id)
        .onChange(of: model.rooms.occurrenceTargets.map(\.id), initial: true) { _, ids in
            if !model.rooms.selectedNextOccurrenceTarget.isEmpty && !ids.contains(model.rooms.selectedNextOccurrenceTarget) {
                model.rooms.selectedNextOccurrenceTarget = ""
            }
        }
        .onChange(of: choices.ids, initial: true) { _, _ in
            repairRewardSelection(choices)
        }
    }

    private func text(_ key: String) -> String {
        localization.string(key)
    }

    private func text(_ key: String, arguments: [String]) -> String {
        localization.string(key, arguments: arguments)
    }
    /// Next-room reward label in the active language. Each key resolves both
    /// languages from the same shipped table, so no name is invented here.
    private func rewardLabel(_ rewardID: String) -> String {
        text("hades2.reward.\(rewardID)")
    }

    private static let worldActionGodIDs: Set<String> = [
        "AphroditeUpgrade",
        "ApolloUpgrade",
        "AresUpgrade",
        "DemeterUpgrade",
        "HephaestusUpgrade",
        "HeraUpgrade",
        "HermesUpgrade",
        "HestiaUpgrade",
        "PoseidonUpgrade",
        "ZeusUpgrade",
    ]

    /// Every reason the resident reports on a Modify Exit item (#832): the
    /// game's own selection rules, shown as warnings, and the few refusals
    /// (a native probe that threw, no buildable room).
    private static let worldActionReasonIDs: Set<String> = [
        "biome_depth_too_high",
        "biome_depth_too_low",
        "door_forced_destination",
        "door_forced_room_set",
        "door_has_predetermined_destination",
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
        "room_max_creations_per_room",
        "room_miniboss_wing_required",
        "room_no_reward",
        "room_requires_indoor",
        "room_required_tags_missing",
        "room_reward_deferred",
        "room_same_as_source",
        "room_wrong_wing_end",
        "source_anomaly_replacement",
        "source_forced_room_set",
        "source_linked_destination",
        "source_next_room_set",
        "source_persistent_door_rooms",
        "source_uses_previous_room_set",
    ]

    private func worldActionReason(_ id: String?) -> String? {
        guard let id else { return nil }
        let known = Self.worldActionReasonIDs.contains(id) ? id : "native_ineligible"
        let key = "hades2.worldActions.unavailable.\(known)"
        let localized = text(key)
        return localized == key ? text("hades2.worldActions.unavailable.native_ineligible") : localized
    }

    private func worldActionRoomName(_ id: String, kind: String = "") -> String? {
        if id == "current" { return text("hades2.worldActions.currentRoom") }
        let roomKey = "hades2.worldActions.room.\(id)"
        let room = text(roomKey)
        if room != roomKey { return room }

        let routeKey = "hades2.worldActions.route.\(kind.isEmpty ? id : kind)"
        let route = text(routeKey)
        return route == routeKey ? nil : route
    }

    private func worldActionRoomLabel(_ id: String, kind: String = "") -> String {
        if let name = worldActionRoomName(id, kind: kind) { return name }
        guard let separator = id.firstIndex(of: "_") else {
            return text("hades2.worldActions.unknownTarget")
        }
        let regionID = id[..<separator]
        let roomRole = id[id.index(after: separator)...].prefix(while: { !$0.isNumber })
        let roleKey = "hades2.worldActions.roomRole.\(roomRole)"
        let localizedRole = text(roleKey)
        let role = localizedRole == roleKey ? text("hades2.worldActions.roomRole.unknown") : localizedRole
        let regionKey = "hades2.worldActions.region.\(regionID)"
        let region = text(regionKey)
        return region == regionKey ? role : text("hades2.worldActions.regionalRoom", arguments: [region, role])
    }

    private func worldActionRewardName(_ id: String) -> String? {
        if Self.worldActionGodIDs.contains(id) {
            let key = "hades2.worldActions.god.\(id)"
            let localized = text(key)
            if localized != key { return localized }
        }
        let localized: String?
        switch id {
        case "Story": localized = text("hades2.worldActions.route.story")
        case "Shop": localized = text("hades2.worldActions.route.shop")
        case "Boon": localized = text("hades2.worldActions.boonReward")
        case "RoomMoneyDrop": localized = rewardLabel("RoomMoneyDrop")
        case "MetaCardPointsCommonDrop": localized = rewardLabel("MetaCardPointsCommonDrop")
        case "MemPointsCommonDrop": localized = rewardLabel("MemPointsCommonDrop")
        case "MetaCurrencyDrop": localized = rewardLabel("MetaCurrencyDrop")
        case "MaxHealthDrop": localized = rewardLabel("MaxHealthDrop")
        case "MaxManaDrop": localized = rewardLabel("MaxManaDrop")
        case "StackUpgrade": localized = rewardLabel("StackUpgrade")
        case "WeaponUpgrade": localized = rewardLabel("WeaponUpgrade")
        case "SpellDrop": localized = rewardLabel("SpellDrop")
        default: localized = nil
        }
        if let localized { return localized }
        if let option = model.boonCatalog.boons.first(where: { $0.id == id }) {
            let name = Hades2Presentation.boonName(option, using: localization)
            if name != id { return name }
        }
        return nil
    }

    private func worldActionRewardLabel(_ id: String) -> String {
        worldActionRewardName(id) ?? text("hades2.worldActions.unknownReward")
    }

    // Preserve selectable identity only where missing names make the labels collide.
    private func roomDisambiguator(_ id: String, in exit: Hades2WorldExit) -> String? {
        guard worldActionRoomName(id) == nil else { return nil }
        let label = worldActionRoomLabel(id)
        return exit.roomTargets.contains { $0.id != id && worldActionRoomLabel($0.id) == label } ? id : nil
    }

    private func rewardDisambiguator(_ id: String?, in exit: Hades2WorldExit) -> String? {
        guard let id, worldActionRewardName(id) == nil else { return nil }
        return exit.rewardTargets.contains { $0.id != id && worldActionRewardName($0.id) == nil } ? id : nil
    }

    /// A refused item names why; an allowed item names the game rule it breaks.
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
    private func worldExitLabel(_ exit: Hades2WorldExit) -> TrainerPopupLabel {
        if exit.exitKind == "shipWheel" {
            let wheelTitle: String
            switch exit.wheelSide {
            case "left": wheelTitle = text("hades2.worldActions.shipWheel.left")
            case "right": wheelTitle = text("hades2.worldActions.shipWheel.right")
            case "forward": wheelTitle = text("hades2.worldActions.shipWheel.forward")
            default: wheelTitle = text("hades2.worldActions.shipWheel")
            }
            let rewardText = exit.reward.isEmpty
                ? text("hades2.worldActions.noReward")
                : worldActionRewardLabel(exit.reward)
            return TrainerPopupLabel(primary: wheelTitle, mutedSuffixes: [" · " + rewardText])
        }
        let prefix: String
        if exit.exitKind == "cageReward", let slot = exit.slotIndex {
            prefix = text(
                "hades2.worldActions.exitRewardSlot",
                arguments: [String(exit.doorOrdinal ?? exit.ordinal), String(slot)]
            )
        } else {
            prefix = text(
                "hades2.worldActions.exitNumber",
                arguments: [String(exit.doorOrdinal ?? exit.ordinal)]
            )
        }
        var metadata = [worldActionRoomLabel(exit.roomName, kind: exit.roomKind)]
        if exit.reward.isEmpty {
            metadata.append(text("hades2.worldActions.noReward"))
        } else if exit.reward != "Empty",
                  !(exit.reward == "Story" && exit.roomKind == "story"),
                  !(exit.reward == "Shop" && exit.roomKind == "shop") {
            metadata.append(worldActionRewardLabel(exit.reward))
        }
        return TrainerPopupLabel(primary: prefix, mutedSuffixes: metadata.map { " · " + $0 })
    }

    private func worldExitChoiceLabel(_ choice: Hades2WorldExitChoice, in exit: Hades2WorldExit) -> TrainerPopupLabel {
        let room = worldActionRoomLabel(choice.room)
        let reward: String?
        if let chosen = choice.reward {
            reward = worldActionRewardLabel(chosen)
        } else {
            let acceptsReward = exit.roomTargets.first { $0.id == choice.room }?.acceptsReward ?? false
            reward = acceptsReward ? text("hades2.worldActions.anyReward") : nil
        }
        return worldExitChoiceItemLabel(room, choice: choice, in: exit, includesRoom: true,
                                        metadata: reward.map { [" · " + $0] } ?? [])
    }

    private func worldExitChoiceItemLabel(_ label: String, choice: Hades2WorldExitChoice,
                                          in exit: Hades2WorldExit, includesRoom: Bool = false,
                                          enabled: Bool = true, reason: String? = nil,
                                          metadata: [String] = []) -> TrainerPopupLabel {
        let qualifiers = [includesRoom ? roomDisambiguator(choice.room, in: exit) : nil,
                          rewardDisambiguator(choice.reward, in: exit)].compactMap { $0.map { " · " + $0 } }
        guard enabled else {
            let refused = worldActionPopupLabel(label, enabled: false, reason: reason)
            return TrainerPopupLabel(primary: refused.primary, mutedSuffixes: metadata + qualifiers + refused.mutedSuffixes)
        }
        let room = exit.roomTargets.first { $0.id == choice.room }
        let reward = exit.rewardTargets.first { $0.id == choice.reward }
        let warnings = [choice.reward != nil && exit.isCurrentRoom(choice.room)
            ? exit.rewardWarning : room?.warning, reward?.warning]
        var seen = Set<String>()
        let suffixes = warnings
            .compactMap { $0 }
            .filter { seen.insert($0).inserted }
            .compactMap { worldActionReason($0).map { " · ⚠︎ \($0)" } }
        return TrainerPopupLabel(primary: label, mutedSuffixes: metadata + qualifiers + suffixes)
    }

    private func worldRewardDescription(_ identity: String) -> String? {
        guard let option = model.boonCatalog.boons.first(where: { $0.id == identity }) else { return nil }
        return Hades2Presentation.description(option.officialDescription, using: localization)
    }

    /// One room type's submenu: "Any reward" (a reservation; the game picks),
    /// then Olympians, then other rewards. A reward under the door's own room
    /// type edits that room in place.
    private func worldExitRewardEntries(_ exit: Hades2WorldExit, room: Hades2WorldActionTarget) -> [TrainerPopupMenuEntry] {
        let gods = exit.rewardTargets.filter { Self.worldActionGodIDs.contains($0.id) }
        let others = exit.rewardTargets.filter { !Self.worldActionGodIDs.contains($0.id) }
        var entries: [TrainerPopupMenuEntry] = []
        if exit.offersAnyReward(room) {
            let choice = Hades2WorldExitChoice(room: room.id)
            entries.append(.item(
                id: choice.id,
                label: worldExitChoiceItemLabel(text("hades2.worldActions.anyReward"), choice: choice, in: exit),
                enabled: true,
                selected: model.rooms.selectedWorldExitTarget == choice.id
            ))
        }
        if !gods.isEmpty {
            entries.append(.sectionHeader(text("hades2.worldActions.gods")))
            for reward in gods {
                let choice = Hades2WorldExitChoice(room: room.id, reward: reward.id)
                entries.append(.item(
                    id: choice.id,
                    label: worldExitChoiceItemLabel(worldActionRewardLabel(reward.id), choice: choice, in: exit,
                        enabled: reward.enabled, reason: reward.reason),
                    enabled: reward.enabled,
                    selected: model.rooms.selectedWorldExitTarget == choice.id,
                    toolTip: worldRewardDescription(reward.id)
                ))
            }
        }
        if !others.isEmpty {
            entries.append(.sectionHeader(text("hades2.worldActions.rewards")))
            for reward in others {
                let choice = Hades2WorldExitChoice(room: room.id, reward: reward.id)
                entries.append(.item(
                    id: choice.id,
                    label: worldExitChoiceItemLabel(worldActionRewardLabel(reward.id), choice: choice, in: exit,
                        enabled: reward.enabled, reason: reward.reason),
                    enabled: reward.enabled,
                    selected: model.rooms.selectedWorldExitTarget == choice.id,
                    toolTip: worldRewardDescription(reward.id)
                ))
            }
        }
        return entries
    }

    /// Target: a nested popup by room type (`Combat > Zeus`, `Story`, ...).
    /// One choice sets the room type and the reward together (#832).
    private func worldExitTargetMenu(_ exit: Hades2WorldExit?) -> some View {
        let title: TrainerPopupLabel
        if let exit, let choice = model.rooms.selectedWorldExitChoice,
           exit.isEnabled(choice) || model.selectedWorldExitWillUndo {
            title = worldExitChoiceLabel(choice, in: exit)
        } else {
            title = TrainerPopupLabel(primary: text("hades2.worldActions.noTarget"))
        }
        let entries: [TrainerPopupMenuEntry]
        if let exit {
            entries = exit.roomTargets.map { room in
                if room.acceptsReward {
                    let title = worldActionPopupLabel(worldActionRoomLabel(room.id), enabled: room.enabled,
                                                      reason: room.reason)
                    let qualifier = roomDisambiguator(room.id, in: exit).map { [" · " + $0] } ?? []
                    return .submenu(
                        label: TrainerPopupLabel(primary: title.primary, mutedSuffixes: qualifier + title.mutedSuffixes),
                        enabled: room.enabled,
                        entries: worldExitRewardEntries(exit, room: room)
                    )
                }
                let choice = Hades2WorldExitChoice(room: room.id)
                return .item(
                    id: choice.id,
                    label: worldExitChoiceItemLabel(worldActionRoomLabel(room.id), choice: choice, in: exit,
                        includesRoom: true, enabled: room.enabled, reason: room.reason),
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
            accessibilityLabel: text("hades2.worldActions.target"),
            accessibilityIdentifier: "hades2.worldActions.target"
        ) { selectedID in
            model.rooms.selectedWorldExitTarget = selectedID
        }
    }

    private var worldExitPanel: some View {
        let exit = model.rooms.selectedWorldExit
        let actionReason = model.selectedWorldExitActionUnavailable(for: .presentation)
        return TrainerDualPickerActionRow(
            title: text("hades2.worldActions.modifyExit"),
            icon: ShortcutAction.applyWorldExit.icon,
            tint: model.canSelectWorldExit ? theme.accent : theme.inactive,
            emphasized: model.rooms.selectedWorldExitLease != nil
        ) {
            TrainerNestedPopupButton(
                title: exit.map(worldExitLabel)
                    ?? TrainerPopupLabel(primary: text("hades2.worldActions.noExit")),
                entries: model.rooms.worldActionExits.map { row in
                    .item(id: row.doorToken, label: worldExitLabel(row), enabled: true,
                          selected: row.doorToken == model.rooms.selectedWorldExitToken,
                          toolTip: worldRewardDescription(row.reward))
                },
                accessibilityLabel: text("hades2.worldActions.exit"),
                accessibilityIdentifier: "hades2.worldActions.currentExit"
            ) { selectedID in
                model.rooms.selectedWorldExitToken = selectedID
                model.rooms.repairWorldActionSelection()
            }
            .trainerPicker(.layoutAllocated, state: model.canSelectWorldExit ? .interactive : .unavailable)
        } secondPicker: {
            worldExitTargetMenu(exit)
                .trainerPicker(.layoutAllocated, state: model.canSelectWorldExitTarget ? .interactive : .unavailable)
        } shortcut: {
            TrainerShortcutBadgeSlot(text: model.shortcutText(.applyWorldExit))
        } action: {
            TrainerSecondaryActionButton(
                title: text(model.selectedWorldExitWillUndo ? "hades2.worldActions.undo" : "hades2.worldActions.apply"),
                enabled: actionReason == nil,
                latched: model.selectedWorldExitWillUndo,
                subduedLatched: true,
                widthRole: .compactRow,
                helpText: actionReason.map { localization.string($0) }
                    ?? text(model.selectedWorldExitWillUndo ? "hades2.worldActions.undo" : "hades2.worldActions.apply"),
                accessibilityLabel: text("hades2.worldActions.modifyExit") + ", "
                    + text(model.selectedWorldExitWillUndo ? "hades2.worldActions.undo" : "hades2.worldActions.apply")
            ) {
                _ = model.toggleSelectedWorldExit()
            }
            .accessibilityIdentifier("hades2.worldActions.apply")
        }
        .environment(\.trainerActionPause, model.settingPause)
        .trainerGroupedRows()
    }

    private func occurrenceTargetTitle(for targetID: String) -> String? {
        if let target = model.rooms.occurrenceTargets.first(where: { $0.id == targetID }) {
            return text(target.titleKey)
        }
        if let suffix = targetID.split(separator: ":").last, !suffix.isEmpty {
            let key = "hades2.occurrence.target.\(suffix)"
            let localized = text(key)
            if localized != key { return localized }
        }
        return nil
    }

    private var nextOccurrencePanel: some View {
        let characters = model.rooms.occurrenceTargets.filter { $0.kind == "character" }
        let shops = model.rooms.occurrenceTargets.filter { $0.kind == "shop" }
        let lease = model.rooms.worldOccurrence
        let pending = lease != nil
        let isWarning = lease?.reason == "incompatible" || lease?.reason == "required_progression"
        let actionReason = model.occurrenceActionUnavailable(for: .presentation)
        let statusKey: String
        let badgeKey: String
        switch lease?.reason {
        case "incompatible":
            statusKey = "hades2.occurrence.status.incompatible"
            badgeKey = "hades2.occurrence.badge.incompatible"
        case "required_progression":
            statusKey = "hades2.occurrence.status.requiredProgression"
            badgeKey = "hades2.occurrence.badge.requiredProgression"
        case "selected":
            statusKey = "hades2.occurrence.status.selected"
            badgeKey = "hades2.occurrence.badge.selected"
        default:
            statusKey = "hades2.occurrence.status.waiting"
            badgeKey = "hades2.occurrence.badge.waiting"
        }
        let statusText = pending ? text(statusKey) : nil
        let badgeSuffix: [String] = pending
            ? [" · " + (isWarning ? "⚠︎ " : "") + text(badgeKey)]
            : []
        let targetID = lease?.target ?? model.rooms.selectedNextOccurrenceTarget
        let primaryTitle = occurrenceTargetTitle(for: targetID) ?? text("hades2.occurrence.noRequest")
        var entries: [TrainerPopupMenuEntry] = []
        if !characters.isEmpty {
            entries.append(.sectionHeader(text("hades2.occurrence.characters")))
            entries += characters.map { target in
                .item(id: target.id, label: TrainerPopupLabel(primary: text(target.titleKey)),
                      enabled: true, selected: target.id == targetID)
            }
        }
        if !shops.isEmpty {
            entries.append(.sectionHeader(text("hades2.occurrence.shop")))
            entries += shops.map { target in
                .item(id: target.id, label: TrainerPopupLabel(primary: text(target.titleKey)),
                      enabled: true, selected: target.id == targetID)
            }
        }
        let rowTint = pending && isWarning
            ? theme.warning
            : (model.canSelectWorldOccurrence ? theme.accent : theme.inactive)
        return TrainerLabeledControlRow(
            title: text("hades2.occurrence.title"),
            icon: ShortcutAction.applyNextOccurrence.icon,
            tint: rowTint,
            emphasized: pending,
            helpText: statusText ?? "",
            layout: .pickerAction
        ) {
            TrainerNestedPopupButton(
                title: TrainerPopupLabel(primary: primaryTitle, mutedSuffixes: badgeSuffix),
                entries: entries,
                accessibilityLabel: text("hades2.occurrence.title"),
                accessibilityIdentifier: "hades2.occurrence.target",
                toolTip: statusText
            ) { model.rooms.selectedNextOccurrenceTarget = $0 }
            .trainerPicker(
                .rowAction,
                state: model.canSelectWorldOccurrenceTarget ? .interactive : .unavailable
            )
            TrainerShortcutBadgeSlot(text: model.shortcutText(.applyNextOccurrence))
            TrainerSecondaryActionButton(
                title: text(pending ? "hades2.worldActions.cancel" : "hades2.worldActions.apply"),
                enabled: actionReason == nil,
                latched: pending,
                subduedLatched: true,
                helpText: actionReason.map { localization.string($0) }
                    ?? statusText
                    ?? text(pending ? "hades2.worldActions.cancel" : "hades2.worldActions.apply"),
                accessibilityLabel: text("hades2.occurrence.title") + ", "
                    + text(pending ? "hades2.worldActions.cancel" : "hades2.worldActions.apply")
            ) {
                _ = model.toggleNextOccurrence()
            }
        }
        .environment(\.trainerActionPause, model.settingPause)
        .trainerGroupedRows()
    }

    private struct RewardChoices {
        let olympian: [BoonOption]
        let pickups: [BoonOption]
        let special: [BoonOption]

        var ids: [[String]] { [olympian.map(\.id), pickups.map(\.id), special.map(\.id)] }
    }

    private var rewardChoices: RewardChoices {
        RewardChoices(
            olympian: model.browsableBoons.filter { $0.group == "olympian" }.catalogOrdered(),
            pickups: model.browsableBoons.filter { $0.group == "pickup" }.catalogOrdered(),
            special: model.specialRewardOptions.catalogOrdered()
        )
    }

    private func repairRewardSelection(_ choices: RewardChoices) {
        if !choices.olympian.contains(where: { $0.id == model.boonCatalog.selectedOlympianReward }) {
            model.boonCatalog.selectedOlympianReward = choices.olympian.first?.id ?? ""
        }
        if !choices.pickups.contains(where: { $0.id == model.boonCatalog.selectedPickupReward }) {
            model.boonCatalog.selectedPickupReward = choices.pickups.first?.id ?? ""
        }
        if !choices.special.contains(where: { $0.id == model.boonCatalog.selectedSpecialReward }) {
            model.boonCatalog.selectedSpecialReward = choices.special.first?.id ?? ""
        }
    }

    private func rewardSpawningPanel(_ choices: RewardChoices) -> some View {
        let rewards = choices.special
        let opensChoice = rewards.first { $0.id == model.boonCatalog.selectedSpecialReward }?.kind == "native_choice"
        let olympianEnabled = model.canSpawnBoon(model.boonCatalog.selectedOlympianReward, for: .presentation)
        let pickupEnabled = model.canSpawnBoon(model.boonCatalog.selectedPickupReward, for: .presentation)
        let specialEnabled = model.canPerformSelectedSpecialReward(for: .presentation)
        return VStack(spacing: 1) {
            spawnRow(
                title: text("hades2.spawn.olympianBoons"),
                icon: ShortcutAction.spawnOlympian.icon,
                options: choices.olympian,
                selection: Bindable(model.boonCatalog).selectedOlympianReward,
                shortcut: .spawnOlympian,
                actionEnabled: olympianEnabled,
                actionHelp: olympianEnabled ? nil : text("hades2.workbench.unavailable"),
                onAction: model.spawnBoon
            )
            spawnRow(
                title: text("hades2.spawn.pickupRewards"),
                icon: ShortcutAction.spawnPickup.icon,
                options: choices.pickups,
                selection: Bindable(model.boonCatalog).selectedPickupReward,
                shortcut: .spawnPickup,
                actionEnabled: pickupEnabled,
                actionHelp: pickupEnabled ? nil : text("hades2.workbench.unavailable"),
                onAction: model.spawnBoon
            )
            spawnRow(
                title: text("hades2.spawn.characterRewards"),
                icon: ShortcutAction.spawnSpecial.icon,
                options: rewards,
                selection: Bindable(model.boonCatalog).selectedSpecialReward,
                shortcut: .spawnSpecial,
                actionEnabled: specialEnabled,
                actionTitleKey: opensChoice ? "hades2.spawn.open" : "hades2.spawn.generate",
                actionHelp: specialEnabled ? nil : text(rewards.isEmpty ? "hades2.spawn.noItems" : "hades2.workbench.unavailable"),
                onAction: model.performSpecialReward
            )
        }
        .trainerShortcutBadgeLane([ShortcutAction.spawnOlympian, .spawnPickup, .spawnSpecial].map(model.shortcutText))
        .environment(\.trainerActionPause, model.settingPause)
        .trainerGroupedRows()
    }

    private func boonGroups(_ options: [BoonOption]) -> [TrainerPickerSection<BoonOption>] {
        var titles: [String] = []
        var buckets: [String: [BoonOption]] = [:]
        for item in options {
            // An empty sectionTitle means the backend did not label this group,
            // so fall back to the module's table rather than showing a blank
            // heading; the raw category is the last resort.
            let title: String
            let localizedSection = localization.language == .en ? item.englishSectionTitle : item.sectionTitle
            let localizedCategory = localization.language == .en ? item.englishCategory : item.category
            if !localizedSection.isEmpty {
                title = localizedSection
            } else if !localizedCategory.isEmpty {
                title = localizedCategory
            } else {
                title = text("hades2.spawn.characterRewards")
            }
            if buckets[title] == nil { titles.append(title); buckets[title] = [] }
            buckets[title, default: []].append(item)
        }
        return titles.enumerated().map { index, title in
            TrainerPickerSection(id: index, title: title, items: buckets[title] ?? [])
        }
    }

    private func spawnRow(
        title: String?,
        icon: TrainerSemanticIcon?,
        options: [BoonOption],
        selection: Binding<String>,
        shortcut: ShortcutAction,
        actionEnabled: Bool,
        actionTitleKey: String = "hades2.spawn.generate",
        actionHelp: String? = nil,
        onAction: @escaping (String) -> Void
    ) -> some View {
        TrainerGroupedOptionPicker(
            title: title,
            icon: icon,
            pickerLabel: title ?? text("hades2.spawn.characterRewards"),
            selection: selection,
            sections: boonGroups(options),
            enabled: true,
            actionEnabled: actionEnabled,
            inline: true,
            emptyLabel: text("hades2.spawn.noItems"),
            actionTitle: text(actionTitleKey),
            shortcutText: model.shortcutText(shortcut),
            itemLabel: { Hades2Presentation.boonName($0, using: localization) },
            itemDescription: { Hades2Presentation.description($0.officialDescription, using: localization) },
            actionHelp: actionHelp,
            onAction: onAction
        )
    }
}
