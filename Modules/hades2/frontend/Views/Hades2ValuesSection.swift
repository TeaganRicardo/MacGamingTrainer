import SwiftUI
import TrainerCore

struct Hades2ValuesSection: View {
    private enum EditField: Hashable {
        case healthCurrent, healthMax, manaCurrent, manaMax, armorCurrent, spellCharge, biomeTime
        case coins, rerolls, damageMultiplier
        case stat(String)
    }

    let model: Hades2TrainerModel
    @Environment(\.trainerTheme) private var theme
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @State private var focusedField: EditField?
    private static let damagePercent = Hades2WorkbenchPercent.factors[.damageMultiplier]!
    @State private var drafts = TrainerObservedDrafts<EditField>([
        .damageMultiplier: Self.damagePercent.editable(Hades2MultiplierKey.damageMultiplier.defaultValue),
    ])

    var body: some View {
        TrainerSection(
            title: text("hades2.section.runData"),
            icon: Hades2WorkbenchSection.values.icon
        ) {
            TrainerDisclosureButton(isExpanded: Bindable(model.values).numericControlsExpanded,
                expandTitle: text("hades2.section.expand"), collapseTitle: text("hades2.section.collapse"))
                .accessibilityIdentifier("hades2.numericDisclosure")
        } content: {
            sessionStatsPanel
        }
        .trainerSectionTarget(Hades2WorkbenchSection.values.id)
        .environment(\.trainerDraftGeneration, model.editGeneration)
        .onChange(of: connectionSnapshot, initial: true) { _, snapshot in
            syncConnectionSnapshot(snapshot)
        }
        .onChange(of: statSnapshot, initial: true) { _, snapshot in
            syncStatSnapshot(snapshot)
        }
        .onChange(of: model.settings.damageMultiplier, initial: true) { _, value in
            drafts.observe(.damageMultiplier, value: Self.damagePercent.editable(value), focused: focusedField)
        }
        .onChange(of: model.editGeneration) { _, _ in
            focusedField = nil
            var restored = TrainerObservedDrafts<EditField>([
                .damageMultiplier: Self.damagePercent.editable(model.settings.damageMultiplier),
            ])
            restored.observe(connectionDraftValues(connectionSnapshot), focused: nil)
            restored.observe(statDraftValues(statSnapshot), focused: nil)
            if drafts != restored { drafts = restored }
        }
    }

    private func text(_ key: String) -> String {
        localization.string(key)
    }

    private func draft(_ field: EditField) -> Binding<String> {
        $drafts.binding(field)
    }

    private var accent: Color { theme.accent }
    private var connectionSnapshot: Hades2ViewConnectionSnapshot {
        Hades2ViewConnectionSnapshot(
            connected: model.connected,
            money: model.values.money,
            rerolls: model.values.rerolls,
            health: model.values.health,
            maxHealth: model.values.maxHealth,
            mana: model.values.mana,
            maxMana: model.values.maxMana,
            armor: model.values.armor,
            spellCharge: model.values.spellCharge,
            biomeTime: model.values.biomeTime
        )
    }

    private var statSnapshot: Hades2ViewStatSnapshot {
        Hades2ViewStatSnapshot(
            connected: model.connected,
            grasp: model.values.graspValue,
            dodge: model.values.dodgeValue,
            crit: model.values.critValue,
            chargeSpeed: model.values.chargeSpeedValue,
            moveSpeed: model.values.moveSpeedValue,
            sprintSpeed: model.values.sprintSpeedValue,
            dashSpeed: model.values.dashSpeedValue,
            attackSpeed: model.values.attackSpeedValue,
            manaRegen: model.values.manaRegenValue,
            enemyDamage: model.values.enemyDamageValue,
            enemyHealth: model.values.enemyHealthValue,
            targets: model.values.observedStatTargets,
            boonValues: model.values.boonStats.compactMapValues(\.value)
        )
    }

    private func syncConnectionSnapshot(_ snapshot: Hades2ViewConnectionSnapshot) {
        syncObservedValues(connectionDraftValues(snapshot))
    }

    private func connectionDraftValues(_ snapshot: Hades2ViewConnectionSnapshot) -> [EditField: String] {
        let observed: [EditField: String] = [
            .coins: snapshot.money.map { Hades2DraftText.number($0) } ?? "",
            .rerolls: snapshot.rerolls.map { Hades2DraftText.number($0) } ?? "",
            .healthCurrent: snapshot.health.map { Hades2DraftText.number($0) } ?? "",
            .healthMax: snapshot.maxHealth.map { Hades2DraftText.number($0) } ?? "",
            .manaCurrent: snapshot.mana.map { Hades2DraftText.number($0) } ?? "",
            .manaMax: snapshot.maxMana.map { Hades2DraftText.number($0) } ?? "",
            .armorCurrent: snapshot.armor.map { Hades2DraftText.number($0) } ?? "",
            .spellCharge: snapshot.spellCharge.map { Hades2DraftText.number($0) } ?? "",
            .biomeTime: Hades2TrainerModel.displayBiomeTime(snapshot.biomeTime),
        ]
        return snapshot.connected ? observed : observed.mapValues { _ in "" }
    }

    private func syncStatSnapshot(_ snapshot: Hades2ViewStatSnapshot) {
        syncObservedValues(statDraftValues(snapshot))
    }

    private func statDraftValues(_ snapshot: Hades2ViewStatSnapshot) -> [EditField: String] {
        func draft(_ id: String, observation: Double?) -> String {
            guard let value = Hades2WorkbenchPercent.editorValue(id, current: observation, target: snapshot.targets[id]) else {
                return ""
            }
            return Hades2WorkbenchPercent.stats[id]?.editable(value) ?? Hades2DraftText.compactNumber(value)
        }
        var observed: [EditField: String] = [
            .stat("grasp"): snapshot.grasp.map { Hades2DraftText.number($0) } ?? "",
            .stat("dodge"): draft("dodge", observation: snapshot.dodge),
            .stat("crit"): draft("crit", observation: snapshot.crit),
            .stat("chargeSpeed"): draft("chargeSpeed", observation: snapshot.chargeSpeed),
            .stat("moveSpeed"): draft("moveSpeed", observation: snapshot.moveSpeed),
            .stat("sprintSpeed"): draft("sprintSpeed", observation: snapshot.sprintSpeed),
            .stat("dashSpeed"): draft("dashSpeed", observation: snapshot.dashSpeed),
            .stat("attackSpeed"): draft("attackSpeed", observation: snapshot.attackSpeed),
            .stat("manaRegen"): snapshot.manaRegen.map(Hades2DraftText.compactNumber) ?? "",
            .stat("enemyDamage"): draft("enemyDamage", observation: snapshot.enemyDamage),
            .stat("enemyHealth"): draft("enemyHealth", observation: snapshot.enemyHealth),
        ]
        for stat in Hades2BoonStat.allCases {
            observed[.stat(stat.rawValue)] = draft(stat.rawValue, observation: snapshot.boonValues[stat])
        }
        return snapshot.connected ? observed : observed.mapValues { _ in "" }
    }

    private func syncObservedValues(_ observed: [EditField: String]) {
        // A lost observation clears even an active draft.
        let preservedFocus = focusedField.flatMap { observed[$0] == "" ? nil : $0 }
        drafts.observe(observed, focused: preservedFocus)
    }

    private var sessionStatsPanel: some View {
        VStack(spacing: 0) {
            TrainerMetricGrid { primarySessionMetrics }
            TrainerDisclosure(isExpanded: model.values.numericControlsExpanded) {
                TrainerMetricGrid { expandedSessionMetrics }.padding(.top, 12)
            }
        }
    }

    @ViewBuilder
    private var primarySessionMetrics: some View {
        editableVitalMetric(
            text("hades2.vital.health"), icon: Hades2CheatCatalog.definition(id: "health")!.icon, current: draft(.healthCurrent), maximum: draft(.healthMax),
            currentField: .healthCurrent, maxField: .healthMax, color: theme.metricTint(.vitality),
            vital: "health", locked: model.values.healthLocked
        )
        editableVitalMetric(
            text("hades2.vital.mana"), icon: Hades2CheatCatalog.definition(id: "mana")!.icon, current: draft(.manaCurrent), maximum: draft(.manaMax),
            currentField: .manaCurrent, maxField: .manaMax, color: theme.metricTint(.energy),
            vital: "mana", locked: model.values.manaLocked
        )
        editableAmountMetric(
            text("hades2.vital.armor"), icon: Hades2CheatCatalog.definition(id: "armor")!.icon, text: draft(.armorCurrent), focus: .armorCurrent,
            color: theme.metricTint(.protection), locked: model.values.armorLocked, enabled: model.canEditVital("armor", field: "current"),
            edit: .vital("armor", field: "current"), lockEditable: model.canSetVital("armor"), observed: model.values.armor != nil
        ) {
            model.lockVital("armor", locked: !model.values.armorLocked)
        }
        .environment(\.trainerLockAwaitingEffect, model.vitalLockAwaitingEffect("armor")
            || (!model.values.armorLocked && model.values.lockRequests.contains(.vital("armor"), owner: model.editGeneration)))
        editableAmountMetric(
            text("hades2.vital.runGold"), icon: Hades2CheatCatalog.definition(id: "runGold")!.icon, text: draft(.coins), focus: .coins,
            color: theme.metricTint(.currency), locked: model.values.moneyLocked, enabled: model.canEditRunGold,
            edit: .resource("Money"), lockEnabled: !model.settings.infiniteMoney || model.values.moneyLocked,
            lockEditable: model.canSetResource, observed: model.values.money != nil
        ) {
            model.lockResource("Money", locked: !model.values.moneyLocked)
        }
        .environment(\.trainerLockAwaitingEffect, model.moneyLockAwaitingEffect
            || (!model.values.moneyLocked && model.values.lockRequests.contains(.money, owner: model.editGeneration)))
        .environment(
            \.trainerUnavailableFieldHelp,
            model.resourceEditUnavailableReason.map { localization.string($0) }
                ?? text("hades2.workbench.unavailable")
        )
    }

    private var expandedSessionMetrics: some View {
        ForEach(Hades2ExpandedMetric.order, id: \.self) { metric in
            expandedMetric(metric)
        }
    }

    @ViewBuilder
    private func expandedMetric(_ metric: Hades2ExpandedMetric) -> some View {
        switch metric {
        case .damage:
            damageMetric
        case .rerolls:
            editableAmountMetric(
                text(metric.titleKey), icon: metric.icon, text: draft(.rerolls), focus: .rerolls,
                color: theme.metricTint(.chance), locked: model.values.rerollsLocked, enabled: model.canEditRerolls,
                edit: .rerolls, lockEnabled: !model.settings.infiniteRerolls || model.values.rerollsLocked,
                lockEditable: model.canSetRerolls, observed: model.values.rerolls != nil
            ) {
                model.lockRerolls(!model.values.rerollsLocked)
            }
            .environment(\.trainerLockAwaitingEffect, model.rerollLockAwaitingEffect
            || (!model.values.rerollsLocked && model.values.lockRequests.contains(.rerolls, owner: model.editGeneration)))
        case .spellCharge:
            editableCounterMetric(
                text(metric.titleKey), icon: metric.icon, text: draft(.spellCharge),
                focus: .spellCharge, color: theme.metricTint(.charge),
                detail: model.values.spellChargeCost.map { cost in
                    localization.string("hades2.metric.cost", arguments: [Hades2DraftText.number(cost)])
                },
                edit: .counter("spellCharge")
            )
        case .biomeTime:
            editableAmountMetric(
                text(metric.titleKey), icon: metric.icon,
                text: draft(.biomeTime), focus: .biomeTime,
                color: theme.metricTint(.duration), locked: model.values.biomeTimeLocked,
                enabled: model.canEditBiomeTime, edit: .biomeTime,
                lockEnabled: (model.values.biomeTime ?? 0) > 0 || model.values.biomeTimeLocked,
                lockEditable: model.canChangeBiomeTimeLock(!model.values.biomeTimeLocked), observed: model.values.biomeTime != nil
            ) {
                model.lockBiomeTime(!model.values.biomeTimeLocked)
            }
            .environment(\.trainerLockAwaitingEffect, model.biomeLockAwaitingEffect
            || (!model.values.biomeTimeLocked && model.values.lockRequests.contains(.biomeTime, owner: model.editGeneration)))
        case let .stat(stat):
            editableStatMetric(
                stat: stat, text: draft(.stat(stat)), focus: .stat(stat), locked: model.isStatLocked(stat)
            )
        }
    }

    private func statTint(_ stat: String) -> Color {
        switch stat {
        case "crit": theme.metricTint(.precision)
        case "attackSpeed", "chargeSpeed": theme.metricTint(.tempo)
        case "attackRange", "specialRange": theme.metricTint(.reach)
        case "castRadius": theme.metricTint(.area)
        case "castDuration", "dashInterval": theme.metricTint(.duration)
        case "moveSpeed", "sprintSpeed", "dashSpeed": theme.metricTint(.mobility)
        case "manaCost": theme.metricTint(.economy)
        case "manaRegen": theme.metricTint(.recovery)
        case "grasp": theme.metricTint(.capacity)
        case "dodge": theme.metricTint(.evasion)
        case "enemyProjectileSpeed": theme.metricTint(.tempo)
        case "enemyDamage": theme.metricTint(.impact)
        case "enemyHealth": theme.metricTint(.resistance)
        default: accent
        }
    }

    private func statUnit(_ stat: String, field: TrainerPercentField?) -> TrainerStatMetricUnit {
        if Hades2BoonStat(rawValue: stat)?.usesSeconds == true {
            return .seconds
        }
        if let field { return .percent(field) }
        return stat == "manaRegen" ? .perSecond : .count
    }

    private var damageMetric: some View {
        TrainerCheatMultiplierCard(
            definition: Hades2CheatCatalog.definition(id: "damageMultiplier")!,
            tint: theme.metricTint(.impact),
            text: draft(.damageMultiplier), focus: $focusedField, focusValue: .damageMultiplier,
            field: Self.damagePercent, editable: model.canEditDesired,
            onCommit: model.textCompletion(.multiplier("damageMultiplier"), localization: localization)
        )
        .environment(
            \.trainerUnavailableFieldHelp,
            model.desiredEditUnavailableReason.map { localization.string($0) }
                ?? text("hades2.workbench.unavailable")
        )
    }

    private func editableVitalMetric(_ title: String, icon: TrainerSemanticIcon, current: Binding<String>, maximum: Binding<String>,
        currentField: EditField, maxField: EditField, color: Color, vital: String, locked: Bool) -> some View {
        TrainerVitalMetricCard(
            title: title,
            icon: icon,
            tint: color,
            current: current,
            maximum: maximum,
            focus: $focusedField,
            currentField: currentField,
            onCurrentCommit: model.textCompletion(.vital(vital, field: "current"), localization: localization),
            onMaximumCommit: model.textCompletion(.vital(vital, field: "max"), localization: localization),
            maximumField: maxField,
            locked: locked,
            editable: model.canEditVital(vital, field: "current"),
            maximumFieldEnabled: model.canEditVital(vital, field: "max"),
            lockEditable: model.canSetVital(vital),
            currentObserved: model.vitalValue(vital, field: "current") != nil,
            maximumObserved: model.vitalValue(vital, field: "max") != nil,
            onLock: { model.lockVital(vital, locked: !locked) }
        )
        .environment(\.trainerLockAwaitingEffect, model.vitalLockAwaitingEffect(vital)
            || (!locked && model.values.lockRequests.contains(.vital(vital), owner: model.editGeneration)))
        .environment(\.trainerUnavailableFieldHelp, text("hades2.workbench.unavailable"))
    }

    private func editableAmountMetric(_ title: String, icon: TrainerSemanticIcon, text: Binding<String>, focus: EditField, color: Color,
        locked: Bool, enabled: Bool, edit: Hades2RuntimeTextEdit, lockEnabled: Bool = true,
        lockEditable: Bool? = nil, observed: Bool, onLock: @escaping () -> Void) -> some View {
        TrainerAmountMetricCard(
            title: title,
            icon: icon,
            tint: color,
            text: text,
            focus: $focusedField,
            focusValue: focus,
            locked: locked,
            editable: enabled,
            lockEnabled: lockEnabled,
            lockEditable: lockEditable,
            observed: observed,
            onLock: onLock,
            onCommit: model.textCompletion(edit, localization: localization)
        )
        .environment(\.trainerUnavailableFieldHelp, self.text("hades2.workbench.unavailable"))
    }

    private func editableCounterMetric(_ title: String, icon: TrainerSemanticIcon, text: Binding<String>, focus: EditField,
        color: Color, detail: String?, edit: Hades2RuntimeTextEdit) -> some View {
        TrainerCounterMetricCard(
            title: title,
            icon: icon,
            tint: color,
            text: text,
            focus: $focusedField,
            focusValue: focus,
            detail: detail,
            onCommit: model.textCompletion(edit, localization: localization),
            editable: model.canEditSpellCharge,
            observed: model.values.spellCharge != nil
        )
        .environment(\.trainerUnavailableFieldHelp, self.text("hades2.workbench.unavailable"))
    }

    private func statUnavailableHelp(_ stat: String) -> String {
        if model.values.statSupport[stat] == false {
            return text("hades2.workbench.unsupported")
        }
        if let boonStat = Hades2BoonStat(rawValue: stat), !model.canEditStat(stat) {
            return text(boonStat.unavailableKey)
        }
        return text("hades2.workbench.unavailable")
    }

    @ViewBuilder
    private func editableStatMetric(stat: String, text: Binding<String>, focus: EditField, locked: Bool) -> some View {
        let definition = Hades2CheatCatalog.definition(id: stat)!
        let title = definition.label.resolve(using: localization)
        let field = Hades2WorkbenchPercent.stats[stat]
        let reading = model.values.observedStatPercents[stat].map { Hades2DraftText.compactNumber($0) + "%" }
        let card = TrainerStatMetricCard(
            title: title,
            icon: definition.icon,
            tint: statTint(stat),
            text: text,
            focus: $focusedField,
            focusValue: focus,
            unit: statUnit(stat, field: field), observedReading: reading,
            accessibilityIdentifier: definition.id,
            accessibilityLabel: field.map { _ in
                localization.localized("host.percent.accessibility", arguments: [title])
            },
            locked: locked,
            supported: model.values.statSupport[stat] != false,
            available: model.values.statAvailable[stat] != false,
            editable: model.canEditStat(stat),
            lockEnabled: model.canLockStat(stat),
            observed: model.statValue(stat) != nil,
            onLock: { model.lockStat(stat, locked: !locked) },
            onCommit: model.textCompletion(.stat(stat), localization: localization)
        )
        .environment(\.trainerLockAwaitingEffect, model.statLockAwaitingEffect(stat)
            || (!locked && model.values.lockRequests.contains(.stat(stat), owner: model.editGeneration)))
        .environment(\.trainerUnavailableFieldHelp, statUnavailableHelp(stat))
        if Hades2TrainerModel.relativeStats.contains(stat) {
            let detail = localization.string("hades2.stat.measurement", arguments: [reading ?? "—"])
            card
                .help(detail)
                .accessibilityHint(Text(detail))
                .contextMenu {
                    Text(detail)
                    Divider()
                    Button(localization.string("hades2.stat.resetMultiplier")) {
                        model.setStat(stat, text: "100")
                    }
                    .disabled(!model.canEditStat(stat) || model.statValue(stat) == 100)
                    Button(localization.string("hades2.stat.clearMultiplier")) {
                        model.clearRelativeStat(stat)
                    }
                    .disabled(!model.canClearRelativeStat(stat))
                }
        } else {
            card
        }
    }
}
