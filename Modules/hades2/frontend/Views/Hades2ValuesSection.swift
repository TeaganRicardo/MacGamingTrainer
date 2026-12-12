import SwiftUI
import TrainerCore

struct Hades2ValuesSection: View {
    private enum EditField: Hashable {
        case healthCurrent, healthMax, manaCurrent, manaMax, armorCurrent, spellCharge, biomeTime
        case coins, rerolls, damageMultiplier
        case stat(String)
    }

    @Bindable var model: Hades2TrainerModel
    @Environment(\.trainerTheme) private var theme
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @State private var focusedField: EditField?
    @State private var drafts = TrainerObservedDrafts<EditField>([
        .damageMultiplier: Hades2DraftText.compactNumber(Hades2MultiplierKey.damageMultiplier.defaultValue),
    ])

    var body: some View {
        TrainerSection(
            title: text("hades2.section.runData"),
            icon: Hades2WorkbenchSection.values.icon
        ) {
            TrainerDisclosureButton(isExpanded: $model.numericControlsExpanded,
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
        .onChange(of: model.damageMultiplier, initial: true) { _, value in
            drafts.observe(.damageMultiplier, value: Hades2DraftText.compactNumber(value), focused: focusedField)
        }
        .onChange(of: model.editGeneration) { _, _ in
            focusedField = nil
            var restored = TrainerObservedDrafts<EditField>([
                .damageMultiplier: Hades2DraftText.compactNumber(model.damageMultiplier),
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
            money: model.money,
            rerolls: model.rerolls,
            health: model.health,
            maxHealth: model.maxHealth,
            mana: model.mana,
            maxMana: model.maxMana,
            armor: model.armor,
            spellCharge: model.spellCharge,
            biomeTime: model.biomeTime
        )
    }

    private var statSnapshot: Hades2ViewStatSnapshot {
        Hades2ViewStatSnapshot(
            connected: model.connected,
            grasp: model.graspValue,
            dodge: model.dodgeValue,
            crit: model.critValue,
            chargeSpeed: model.chargeSpeedValue,
            moveSpeed: model.moveSpeedValue,
            sprintSpeed: model.sprintSpeedValue,
            dashSpeed: model.dashSpeedValue,
            attackSpeed: model.attackSpeedValue,
            manaRegen: model.manaRegenValue,
            enemyDamage: model.enemyDamageValue,
            enemyHealth: model.enemyHealthValue,
            boonValues: model.boonStats.compactMapValues(\.value)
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
        var observed: [EditField: String] = [
            .stat("grasp"): snapshot.grasp.map { Hades2DraftText.number($0) } ?? "",
            .stat("dodge"): snapshot.dodge.map(Hades2DraftText.compactNumber) ?? "",
            .stat("crit"): snapshot.crit.map(Hades2DraftText.compactNumber) ?? "",
            .stat("chargeSpeed"): snapshot.chargeSpeed.map(Hades2DraftText.compactNumber) ?? "",
            .stat("moveSpeed"): snapshot.moveSpeed.map(Hades2DraftText.compactNumber) ?? "",
            .stat("sprintSpeed"): snapshot.sprintSpeed.map(Hades2DraftText.compactNumber) ?? "",
            .stat("dashSpeed"): snapshot.dashSpeed.map(Hades2DraftText.compactNumber) ?? "",
            .stat("attackSpeed"): snapshot.attackSpeed.map(Hades2DraftText.compactNumber) ?? "",
            .stat("manaRegen"): snapshot.manaRegen.map(Hades2DraftText.compactNumber) ?? "",
            .stat("enemyDamage"): snapshot.enemyDamage.map(Hades2DraftText.compactNumber) ?? "",
            .stat("enemyHealth"): snapshot.enemyHealth.map(Hades2DraftText.compactNumber) ?? "",
        ]
        for stat in Hades2BoonStat.allCases {
            observed[.stat(stat.rawValue)] = snapshot.boonValues[stat].map(Hades2DraftText.compactNumber) ?? ""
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
            TrainerDisclosure(isExpanded: model.numericControlsExpanded) {
                TrainerMetricGrid { expandedSessionMetrics }.padding(.top, 12)
            }
        }
    }

    @ViewBuilder
    private var primarySessionMetrics: some View {
        editableVitalMetric(
            text("hades2.vital.health"), icon: Hades2CheatCatalog.definition(id: "health")!.icon, current: draft(.healthCurrent), maximum: draft(.healthMax),
            currentField: .healthCurrent, maxField: .healthMax, color: theme.metricTint(.vitality),
            vital: "health", locked: model.healthLocked
        )
        editableVitalMetric(
            text("hades2.vital.mana"), icon: Hades2CheatCatalog.definition(id: "mana")!.icon, current: draft(.manaCurrent), maximum: draft(.manaMax),
            currentField: .manaCurrent, maxField: .manaMax, color: theme.metricTint(.energy),
            vital: "mana", locked: model.manaLocked
        )
        editableAmountMetric(
            text("hades2.vital.armor"), icon: Hades2CheatCatalog.definition(id: "armor")!.icon, text: draft(.armorCurrent), focus: .armorCurrent,
            color: theme.metricTint(.protection), locked: model.armorLocked, enabled: model.canEditVital("armor", field: "current"),
            edit: .vital("armor", field: "current"), lockEditable: model.canSetVital("armor"), observed: model.armor != nil
        ) {
            model.lockVital("armor", locked: !model.armorLocked)
        }
        editableAmountMetric(
            text("hades2.vital.runGold"), icon: Hades2CheatCatalog.definition(id: "runGold")!.icon, text: draft(.coins), focus: .coins,
            color: theme.metricTint(.currency), locked: model.moneyLocked, enabled: model.canEditRunGold,
            edit: .resource("Money"), lockEnabled: !model.infiniteMoney || model.moneyLocked,
            lockEditable: model.canSetResource, observed: model.money != nil
        ) {
            model.lockResource("Money", locked: !model.moneyLocked)
        }
        .environment(\.trainerUnavailableFieldHelp, model.resourceEditUnavailableReason.map { localization.string($0) })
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
                color: theme.metricTint(.chance), locked: model.rerollsLocked, enabled: model.canEditRerolls,
                edit: .rerolls, lockEnabled: !model.infiniteRerolls || model.rerollsLocked,
                lockEditable: model.canSetRerolls, observed: model.rerolls != nil
            ) {
                model.lockRerolls(!model.rerollsLocked)
            }
        case .spellCharge:
            editableCounterMetric(
                text(metric.titleKey), icon: metric.icon, text: draft(.spellCharge),
                focus: .spellCharge, color: theme.metricTint(.charge),
                detail: model.spellChargeCost.map { cost in
                    localization.string("hades2.metric.cost", arguments: [Hades2DraftText.number(cost)])
                },
                edit: .counter("spellCharge")
            )
        case .biomeTime:
            editableAmountMetric(
                text(metric.titleKey), icon: metric.icon,
                text: draft(.biomeTime), focus: .biomeTime,
                color: theme.metricTint(.duration), locked: model.biomeTimeLocked,
                enabled: model.canEditBiomeTime, edit: .biomeTime,
                lockEnabled: (model.biomeTime ?? 0) > 0 || model.biomeTimeLocked,
                lockEditable: model.canChangeBiomeTimeLock(!model.biomeTimeLocked), observed: model.biomeTime != nil
            ) {
                model.lockBiomeTime(!model.biomeTimeLocked)
            }
        case let .stat(stat):
            editableStatMetric(
                stat: stat, text: draft(.stat(stat)), focus: .stat(stat),
                suffix: statSuffix(stat), locked: model.isStatLocked(stat)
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

    private func statSuffix(_ stat: String) -> String {
        if Hades2BoonStat(rawValue: stat)?.usesSeconds == true {
            return text("hades2.unit.seconds")
        }
        switch stat {
        case "grasp": return ""
        case "manaRegen": return "/s"
        default: return "%"
        }
    }

    private var damageMetric: some View {
        TrainerCheatMultiplierCard(
            definition: Hades2CheatCatalog.definition(id: "damageMultiplier")!,
            tint: theme.metricTint(.impact),
            text: draft(.damageMultiplier), focus: $focusedField, focusValue: .damageMultiplier,
            suffix: "×", editable: model.canEditDesired,
            onCommit: model.textCompletion(.multiplier("damageMultiplier"), localization: localization)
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
            observed: model.spellCharge != nil
        )
    }

    private func editableStatMetric(stat: String, text: Binding<String>, focus: EditField,
        suffix: String, locked: Bool) -> some View {
        let definition = Hades2CheatCatalog.definition(id: stat)!
        return TrainerStatMetricCard(
            title: definition.label.resolve(using: localization),
            icon: definition.icon,
            tint: statTint(stat),
            text: text,
            focus: $focusedField,
            focusValue: focus,
            suffix: suffix,
            locked: locked,
            supported: model.statSupport[stat] != false,
            available: model.statAvailable[stat] != false,
            editable: model.canEditStat(stat),
            lockEnabled: locked || model.statValue(stat) != nil,
            observed: model.statValue(stat) != nil,
            onLock: { model.lockStat(stat, locked: !locked) },
            onCommit: model.textCompletion(.stat(stat), localization: localization)
        )
    }
}
