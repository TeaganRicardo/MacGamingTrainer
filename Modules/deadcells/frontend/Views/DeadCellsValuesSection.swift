import Foundation
import SwiftUI
import TrainerCore

struct DeadCellsValuesSection: View {
    private enum LiveField: String, CaseIterable {
        case life, maxLife, cells, money, healings, brutalityTier, tacticTier, survivalTier
        case curseCounter, heroInfection, gameTimeS, areaKills, scrollFragments, activeBossCells

        var bounds: ClosedRange<Double>? {
            switch self {
            case .life: 1 ... 99_999_999
            case .cells, .curseCounter: 0 ... 99_999
            case .money: 0 ... 99_999_999
            case .healings: 0 ... 99
            case .brutalityTier, .tacticTier, .survivalTier: nil
            case .heroInfection: 0 ... 500
            case .maxLife, .gameTimeS, .areaKills, .scrollFragments, .activeBossCells: nil
            }
        }

        func parse(_ raw: String) -> Double? {
            let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let bounds, let value = Double(text), bounds.contains(value),
                  self == .heroInfection || Int(exactly: value) != nil else { return nil }
            return value
        }
    }

    private enum Field: Hashable {
        case live(LiveField), planned(String), multiplier(DeadCellsLocalMultiplier), cellsMultiplier
    }

    private struct RunOwner: Equatable {
        let pid: Int32
        let runID: Int
    }

    @Bindable var model: DeadCellsModel
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @Environment(\.trainerTheme) private var theme
    @State private var focusedField: Field?
    @State private var drafts = TrainerObservedDrafts<Field>()
    @State private var draftGeneration: UInt64 = 0

    var body: some View {
        let section = DeadCellsWorkbenchSection.values
        TrainerSection(title: text(section.titleKey), icon: section.icon) {
            TrainerDisclosureButton(
                isExpanded: $model.numericControlsExpanded,
                expandTitle: text("deadcells.section.expand"),
                collapseTitle: text("deadcells.section.collapse")
            )
            .accessibilityIdentifier("deadcells.numericDisclosure")
        } content: {
            VStack(spacing: 0) {
                TrainerMetricGrid { primaryValues }
                TrainerDisclosure(isExpanded: model.numericControlsExpanded) {
                    VStack(spacing: 8) {
                        TrainerMetricGrid { expandedValues }
                        DeadCellsBlueprintChanceRow(model: model)
                    }
                    .padding(.top, 12)
                }
            }
        }
        .trainerSectionTarget(section.id)
        .trainerObservedDrafts($drafts, observed: observedDrafts, focused: focusedField)
        .environment(\.trainerDraftGeneration, draftGeneration)
        .onChange(of: runOwner) {
            focusedField = nil
            drafts.reset(to: observedDrafts)
            draftGeneration &+= 1
        }
    }

    @ViewBuilder
    private var primaryValues: some View {
        let planned = DeadCellsPlannedFunctions.self
        healthCard
        amountCard(planned.cells, field: .cells, tint: theme.accent)
        amountCard(planned.gold, field: .money, tint: theme.metricTint(.currency))
        amountCard(planned.flasks, field: .healings, tint: theme.metricTint(.recovery))
    }

    private var healthCard: some View {
        let function = DeadCellsPlannedFunctions.health
        let owner = runOwner
        let locked = model.liveReady && model.infiniteHealthEnabled
        return TrainerVitalMetricCard(
            title: text(function.titleKey),
            icon: function.icon,
            tint: theme.metricTint(.vitality),
            current: draft(.life),
            maximum: .constant(observedText(.maxLife)),
            focus: $focusedField,
            currentField: .live(.life),
            onCurrentCommit: completion(.life),
            maximumField: .live(.maxLife),
            locked: locked,
            editable: canEdit(.life),
            maximumEditable: false,
            lockEditable: canEdit(.life) && model.live?.flag("lifeLock") != nil,
            currentObserved: isObserved(.life),
            maximumObserved: isObserved(.maxLife),
            onLock: {
                guard let owner, owner == runOwner, canEdit(.life) else { return }
                model.setInfiniteHealth(!locked)
            }
        )
        .environment(\.trainerUnavailableFieldHelp, help(.life))
    }

    @ViewBuilder
    private var expandedValues: some View {
        let planned = DeadCellsPlannedFunctions.self
        statCard(planned.brutality, field: .brutalityTier, tint: theme.metricTint(.impact))
        statCard(planned.tactics, field: .tacticTier, tint: theme.metricTint(.precision))
        statCard(planned.survival, field: .survivalTier, tint: theme.metricTint(.resistance))
        counterCard(planned.curse, field: .curseCounter, tint: theme.metricTint(.charge))
        counterCard(planned.malaise, field: .heroInfection, tint: theme.metricTint(.duration))
        ammoCard("weapon1", titleKey: "deadcells.metric.ammo.primary")
        ammoCard("weapon2", titleKey: "deadcells.metric.ammo.secondary")
        counterCard(planned.scrollFragments, field: .scrollFragments, tint: theme.metricTint(.economy))
        counterCard(planned.levelTime, field: .gameTimeS, tint: theme.metricTint(.tempo))
        counterCard(planned.areaKills, field: .areaKills, tint: theme.metricTint(.impact))
        counterCard(planned.activeBossCells, field: .activeBossCells, tint: theme.metricTint(.stability))
        liveMultiplierCard(planned.damageMultiplier, field: .damageMultiplier, tint: theme.metricTint(.impact))
        enemyCellDropsCard
        multiplierCard(planned.goldMultiplier, tint: theme.metricTint(.currency))
        liveMultiplierCard(planned.movementSpeed, field: .movementSpeed, tint: theme.metricTint(.mobility))
    }

    private func amountCard(_ function: DeadCellsPlannedFunction, field: LiveField, tint: Color) -> some View {
        TrainerAmountMetricCard(
            title: text(function.titleKey),
            icon: function.icon,
            tint: tint,
            text: draft(field),
            focus: $focusedField,
            focusValue: .live(field),
            locked: false,
            editable: canEdit(field),
            lockEnabled: false,
            observed: isObserved(field),
            onLock: {},
            onCommit: completion(field)
        )
        .environment(\.trainerUnavailableFieldHelp, help(field))
    }

    private func statCard(_ function: DeadCellsPlannedFunction, field: LiveField, tint: Color) -> some View {
        TrainerStatMetricCard(
            title: text(function.titleKey),
            icon: function.icon,
            tint: tint,
            text: draft(field),
            focus: $focusedField,
            focusValue: .live(field),
            suffix: "",
            locked: false,
            supported: true,
            available: isObserved(field),
            editable: canEdit(field),
            lockEnabled: false,
            observed: isObserved(field),
            onLock: {},
            onCommit: completion(field)
        )
        .environment(\.trainerUnavailableFieldHelp, help(field))
    }

    private func counterCard(_ function: DeadCellsPlannedFunction, field: LiveField, tint: Color) -> some View {
        TrainerCounterMetricCard(
            title: text(function.titleKey),
            icon: function.icon,
            tint: tint,
            text: draft(field),
            focus: $focusedField,
            focusValue: .live(field),
            detail: nil,
            onCommit: completion(field),
            editable: canEdit(field),
            observed: isObserved(field)
        )
        .environment(\.trainerUnavailableFieldHelp, help(field))
    }

    private func ammoCard(_ slot: String, titleKey: String) -> some View {
        let ammo = model.liveReady ? model.live?.ammunition?[slot] : nil
        return TrainerCounterMetricCard(
            title: text(titleKey), icon: DeadCellsIcon.ammo, tint: theme.metricTint(.reach),
            text: .constant(ammo?.display ?? ""), focus: $focusedField, focusValue: .planned(titleKey),
            detail: nil, editable: false, observed: ammo != nil
        )
        .environment(\.trainerUnavailableFieldHelp,
                     ammo == nil ? localization.string(model.liveValueUnavailableReason) : nil)
    }

    private func multiplierCard(_ function: DeadCellsPlannedFunction, tint: Color) -> some View {
        TrainerMultiplierMetricCard(
            title: text(function.titleKey),
            icon: function.icon,
            tint: tint,
            text: .constant(""),
            focus: $focusedField,
            focusValue: .planned(function.id),
            suffix: "×",
            editable: false
        )
        .environment(\.trainerUnavailableFieldHelp, localization.string(function.reason))
    }

    private var enemyCellDropsCard: some View {
        let function = DeadCellsPlannedFunctions.cellsMultiplier
        let generation = model.editGeneration
        let unavailable = model.cellsMultiplierUnavailableReason
        return TrainerMultiplierMetricCard(
            title: text(function.titleKey),
            icon: function.icon,
            tint: theme.accent,
            text: $drafts.binding(.cellsMultiplier, default: String(model.cellsMultiplier)),
            focus: $focusedField,
            focusValue: .cellsMultiplier,
            suffix: "×",
            editable: unavailable == nil,
            onCommit: { input in
                let current = String(model.cellsMultiplier)
                guard input.changed, generation == model.editGeneration,
                      model.cellsMultiplierUnavailableReason == nil else { return current }
                let raw = input.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard let value = raw.isEmpty ? 1 : Int(raw), model.cellsMultiplierRange.contains(value) else {
                    return input.rejected(message: text("deadcells.error.cellsMultiplierRange"), restoring: current)
                }
                model.setCellsMultiplier(value)
                return String(model.cellsMultiplier)
            }
        )
        .help(text("deadcells.cellsMultiplier.help"))
        .environment(\.trainerDraftGeneration, generation)
        .environment(\.trainerUnavailableFieldHelp, unavailable.map { localization.string($0) })
    }

    private func liveMultiplierCard(
        _ function: DeadCellsPlannedFunction, field: DeadCellsLocalMultiplier, tint: Color
    ) -> some View {
        let generation = model.editGeneration
        let unavailable = model.localMultiplierUnavailableReason(field)
        return TrainerMultiplierMetricCard(
            title: text(function.titleKey),
            icon: function.icon,
            tint: tint,
            text: $drafts.binding(.multiplier(field), default: model.gameSpeedText(model.localMultiplier(field))),
            focus: $focusedField,
            focusValue: .multiplier(field),
            suffix: "×",
            editable: unavailable == nil,
            onCommit: { input in
                let current = model.gameSpeedText(model.localMultiplier(field))
                guard input.changed, generation == model.editGeneration,
                      model.localMultiplierUnavailableReason(field) == nil else { return current }
                let raw = input.text.trimmingCharacters(in: .whitespacesAndNewlines)
                let value = raw.isEmpty ? 1.0 : Double(raw)
                guard let value, DeadCellsLocalMultiplier.range.contains(value) else {
                    let error = "deadcells.error.\(field.rawValue)Range"
                    return input.rejected(message: text(error), restoring: current)
                }
                model.setLocalMultiplier(field, value)
                return model.gameSpeedText(model.localMultiplier(field))
            }
        )
        .help(text("deadcells.\(field.rawValue).help"))
        .environment(\.trainerDraftGeneration, generation)
        .environment(\.trainerUnavailableFieldHelp, unavailable.map { localization.string($0) })
    }

    private var runOwner: RunOwner? {
        guard model.liveReady, let pid = model.live?.pid, let runID = model.live?.runId else { return nil }
        return RunOwner(pid: pid, runID: runID)
    }

    private var observedDrafts: [Field: String] {
        var observed = Dictionary(uniqueKeysWithValues: LiveField.allCases.map { (Field.live($0), observedText($0)) })
        for field in DeadCellsLocalMultiplier.allCases {
            observed[.multiplier(field)] = model.gameSpeedText(model.localMultiplier(field))
        }
        observed[.cellsMultiplier] = String(model.cellsMultiplier)
        return observed
    }

    private func observedText(_ field: LiveField) -> String {
        guard let value = model.liveValue(field.rawValue) else { return "" }
        return value.formatted(.number.locale(Locale(identifier: "en_US_POSIX")).grouping(.never)
            .precision(.fractionLength(0 ... 2)))
    }

    private func isObserved(_ field: LiveField) -> Bool {
        model.liveValue(field.rawValue) != nil
    }

    private func canEdit(_ field: LiveField) -> Bool {
        field.bounds != nil && model.liveValueUnavailableReason(field.rawValue) == nil
    }

    private func help(_ field: LiveField) -> String? {
        model.liveValueUnavailableReason(field.rawValue).map { localization.string($0) }
    }

    private func draft(_ field: LiveField) -> Binding<String> {
        $drafts.binding(.live(field), default: observedText(field))
    }

    private func completion(_ field: LiveField) -> (TrainerTextField.Completion) -> String {
        let owner = runOwner
        return { input in
            let current = observedText(field)
            guard input.changed, owner == runOwner, canEdit(field) else { return current }
            guard let value = field.parse(input.text) else {
                return input.rejected(message: text("deadcells.error.invalidValue"), restoring: current)
            }
            if value != model.liveValue(field.rawValue) {
                model.setLiveValue(field.rawValue, value: value)
            }
            return current
        }
    }

    private func text(_ key: String) -> String { localization.string(key) }
}


private struct DeadCellsBlueprintChanceRow: View {
    let model: DeadCellsModel
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @State private var draft: String?
    @State private var editing = false

    private var current: String {
        model.blueprintDropChance < 0 ? "" : String(model.blueprintDropChance)
    }

    var body: some View {
        let function = DeadCellsPlannedFunctions.blueprintDropChance
        let reason = model.desiredUnavailableReason
        let generation = model.editGeneration
        TrainerPercentageSettingRow(
            title: localization.string(function.titleKey),
            icon: function.icon,
            input: Binding(get: { draft ?? current }, set: { draft = $0 }),
            hasOverride: model.blueprintDropChance >= 0,
            enabled: reason == nil,
            probabilityLabel: localization.string("deadcells.blueprintChance.probability"),
            nativeLabel: "deadcells.blueprintChance.stock",
            resetLabel: localization.string("deadcells.blueprintChance.reset"),
            probabilityHelp: reason.map { localization.string($0) } ?? localization.string("deadcells.blueprintChance.help"),
            onEditingChanged: { editing = $0 },
            onCommit: { commit($0, generation: generation) },
            onReset: {
                guard generation == model.editGeneration else { return }
                draft = nil
                model.setBlueprintDropChance(-1)
            }
        )
        .id(generation)
        .environment(\.trainerDraftGeneration, generation)
        .onChange(of: generation) { _, _ in
            editing = false
            draft = nil
        }
        .onChange(of: model.blueprintDropChance) { _, _ in
            if !editing { draft = nil }
        }
    }

    private func commit(_ completion: TrainerTextField.Completion, generation: UInt64) -> String {
        guard completion.changed, generation == model.editGeneration,
              model.desiredUnavailableReason == nil else { return current }
        let raw = completion.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.isEmpty {
            model.setBlueprintDropChance(-1)
        } else if let value = Int(raw), (0...100).contains(value) {
            model.setBlueprintDropChance(value)
        } else {
            return completion.rejected(message: localization.string("deadcells.blueprintChance.invalid"), restoring: current)
        }
        return current
    }
}
