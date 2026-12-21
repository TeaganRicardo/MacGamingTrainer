import Foundation
import SwiftUI
import TrainerCore

struct DeadCellsValuesSection: View {
    private enum LiveField: String, CaseIterable {
        case life, maxLife, cells, money, healings, brutalityTier, tacticTier, survivalTier
        case curseCounter, heroInfection, gameTimeS, areaKills, scrollFragments, activeBossCells, extraJumps

        var bounds: ClosedRange<Double>? {
            switch self {
            case .life: 1 ... 99_999_999
            case .cells, .curseCounter: 0 ... 99_999
            case .money: 0 ... 99_999_999
            case .healings, .extraJumps: 0 ... 99
            case .brutalityTier, .tacticTier, .survivalTier: 1 ... 75
            case .heroInfection: 0 ... 500
            case .gameTimeS: 0 ... 604_800
            case .scrollFragments: 0 ... 3
            case .maxLife, .areaKills, .activeBossCells: nil
            }
        }

        func parse(_ raw: String) -> Double? {
            let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let bounds, let value = Double(text), bounds.contains(value),
                  self == .heroInfection || self == .gameTimeS || Int(exactly: value) != nil else { return nil }
            return value
        }
    }

    private enum Field: Hashable {
        case live(LiveField), ammo(String, Int?), multiplier(DeadCellsLocalMultiplier), cellsMultiplier
    }

    let model: DeadCellsModel
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @Environment(\.trainerTheme) private var theme
    @State private var focusedField: Field?
    @State private var drafts = TrainerObservedDrafts<Field>()

    var body: some View {
        let section = DeadCellsWorkbenchSection.values
        TrainerSection(title: text(section.titleKey), icon: section.icon) {
            TrainerDisclosureButton(
                isExpanded: Bindable(model.settings).numericControlsExpanded,
                expandTitle: text("deadcells.section.expand"),
                collapseTitle: text("deadcells.section.collapse")
            )
            .accessibilityIdentifier("deadcells.numericDisclosure")
        } content: {
            VStack(spacing: 0) {
                TrainerMetricGrid { primaryValues }
                TrainerDisclosure(isExpanded: model.settings.numericControlsExpanded) {
                    TrainerMetricGrid { expandedValues }
                        .padding(.top, 12)
                }
            }
        }
        .trainerValueReadback(model.numericObservationDelayed ? .previous : (model.liveReady ? .sample : .unavailable))
        .trainerSectionTarget(section.id)
        .onChange(of: observedDrafts, initial: true) { _, next in
            if let focusedField, next[focusedField] == nil || next[focusedField] == "" {
                self.focusedField = nil
            }
            drafts.observe(next, focused: focusedField)
        }
        .environment(\.trainerDraftGeneration, model.editGeneration)
        .trainerResetDrafts($drafts, focus: $focusedField, on: model.editGeneration, to: observedDrafts)
    }

    @ViewBuilder
    private var primaryValues: some View {
        let workbench = DeadCellsWorkbench.self
        healthCard
        counterCard(workbench.cells, field: .cells, tint: theme.accent, feature: DeadCellsCheats.infiniteCells)
        counterCard(workbench.gold, field: .money, tint: theme.metricTint(.currency), feature: DeadCellsCheats.infiniteGold)
        counterCard(workbench.flasks, field: .healings, tint: theme.metricTint(.recovery), feature: DeadCellsCheats.infiniteFlasks)
    }

    private var healthCard: some View {
        let function = DeadCellsWorkbench.health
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
            editable: canEdit(.life) || keepingDraft(.live(.life)),
            maximumEditable: false,
            feature: featureControl(DeadCellsCheats.infiniteHealth),
            currentObserved: isObserved(.life),
            maximumObserved: isObserved(.maxLife)
        )
        .trainerValueReadback(model.liveValueReadback(LiveField.life.rawValue))
        .environment(\.trainerUnavailableFieldHelp, help(.life))
    }

    @ViewBuilder
    private var expandedValues: some View {
        let workbench = DeadCellsWorkbench.self
        statCard(workbench.brutality, field: .brutalityTier, tint: theme.metricTint(.impact))
        statCard(workbench.tactics, field: .tacticTier, tint: theme.metricTint(.precision))
        statCard(workbench.survival, field: .survivalTier, tint: theme.metricTint(.resistance))
        counterCard(workbench.curse, field: .curseCounter, tint: theme.metricTint(.charge))
        counterCard(workbench.malaise, field: .heroInfection, tint: theme.metricTint(.duration), feature: DeadCellsCheats.noMalaise)
        ammoCard("weapon1", titleKey: "deadcells.metric.ammo.primary")
        ammoCard("weapon2", titleKey: "deadcells.metric.ammo.secondary")
        counterCard(workbench.scrollFragments, field: .scrollFragments, tint: theme.metricTint(.economy))
        counterCard(workbench.levelTime, field: .gameTimeS, tint: theme.metricTint(.tempo), feature: DeadCellsCheats.freezeTimer)
        counterCard(workbench.areaKills, field: .areaKills, tint: theme.metricTint(.impact))
        counterCard(workbench.activeBossCells, field: .activeBossCells, tint: theme.metricTint(.stability))
        counterCard(workbench.extraJumps, field: .extraJumps, tint: theme.metricTint(.mobility))
        liveMultiplierCard(DeadCellsCheats.damageMultiplier, field: .damageMultiplier, tint: theme.metricTint(.impact))
        enemyCellDropsCard
        liveMultiplierCard(DeadCellsCheats.movementSpeed, field: .movementSpeed, tint: theme.metricTint(.mobility))
    }

    private func featureControl(_ feature: TrainerCheatDefinition) -> TrainerMetricFeatureLock {
        let generation = model.editGeneration
        let state = model.featurePresentation(feature)
        return TrainerMetricFeatureLock(title: feature.label.resolve(using: localization), state: state,
                                          help: feature.help?.resolve(using: localization) ?? "") {
            guard generation == model.editGeneration else { return }
            model.toggle(feature)
        }
    }

    private func statCard(_ function: DeadCellsDestination, field: LiveField, tint: Color) -> some View {
        TrainerStatMetricCard(
            title: text(function.titleKey),
            icon: function.icon,
            tint: tint,
            text: draft(field),
            focus: $focusedField,
            focusValue: .live(field),
            unit: .count,
            supported: true,
            available: isObserved(field),
            editable: canEdit(field) || keepingDraft(.live(field)),
            observed: isObserved(field),
            onCommit: completion(field)
        )
        .trainerValueReadback(model.liveValueReadback(field.rawValue))
        .environment(\.trainerUnavailableFieldHelp, help(field))
    }

    private func counterCard(_ function: DeadCellsDestination, field: LiveField, tint: Color,
                             feature: TrainerCheatDefinition? = nil) -> some View {
        TrainerCounterMetricCard(
            title: text(function.titleKey),
            icon: function.icon,
            tint: tint,
            text: draft(field),
            focus: $focusedField,
            focusValue: .live(field),
            detail: nil,
            feature: feature.map(featureControl),
            onCommit: completion(field),
            editable: canEdit(field) || keepingDraft(.live(field)),
            observed: isObserved(field)
        )
        .trainerValueReadback(model.liveValueReadback(field.rawValue))
        .environment(\.trainerUnavailableFieldHelp, help(field))
    }

    private func ammoCard(_ slot: String, titleKey: String) -> some View {
        let ammo = model.liveReady ? model.live?.ammunition?[slot] : nil
        let key = Field.ammo(slot, ammo?.token)
        let generation = model.editGeneration
        let reason = ammo == nil ? model.liveValueUnavailableReason : model.unavailableReason(.liveSet)
        return TrainerStatMetricCard(
            title: text(titleKey), icon: DeadCellsWorkbench.ammo.icon, tint: theme.metricTint(.reach),
            text: $drafts.binding(key, default: ammo.map { String($0.current) } ?? ""),
            focus: $focusedField, focusValue: key,
            unit: ammo.map { .capacity($0.capacity) } ?? .count,
            supported: true, available: ammo != nil,
            editable: reason == nil || keepingDraft(key), observed: ammo != nil,
            onCommit: { input in
                guard input.changed else { return input.text }
                let current = model.live?.ammunition?[slot].map { String($0.current) } ?? ""
                guard generation == model.editGeneration, let ammo else { return current }
                guard let value = Int(input.text.trimmingCharacters(in: .whitespacesAndNewlines)),
                      (0...ammo.capacity).contains(value) else {
                    return input.rejected(message: text("deadcells.error.invalidValue"))
                }
                model.commitValueEdit(.ammo(value, slot: slot, token: ammo.token))
                return current
            }
        )
        .id(key)
        .trainerValueReadback(model.liveReadback(observed: ammo != nil))
        .environment(\.trainerUnavailableFieldHelp, reason.map { localization.string($0) })
    }

    private let cellScale = DeadCellsWorkbenchPercent.cells

    private func localScale(_ field: DeadCellsLocalMultiplier) -> TrainerPercentField {
        switch field {
        case .movementSpeed: DeadCellsWorkbenchPercent.movement
        case .damageMultiplier: DeadCellsWorkbenchPercent.damage
        }
    }

    private var cellsEditorText: String { model.cellsMultiplierEditorValue.map(cellScale.editable) ?? "" }

    private func multiplierEditorText(_ field: DeadCellsLocalMultiplier) -> String {
        model.multiplierEditorValue(field).map(localScale(field).editable) ?? ""
    }

    private var enemyCellDropsCard: some View {
        let function = DeadCellsCheats.cellsMultiplier
        let generation = model.editGeneration
        let unavailable = model.cellsMultiplierUnavailableReason
        let clearHelp = text(DeadCellsWorkbenchMultiplier.cellsMultiplier.helpKey)
        let hasValue = model.cellsMultiplierEditorValue != nil
        return TrainerCheatMultiplierCard(
            definition: function,
            tint: theme.accent,
            text: hasValue ? $drafts.binding(.cellsMultiplier, default: cellsEditorText) : .constant(""),
            focus: $focusedField,
            focusValue: .cellsMultiplier,
            field: cellScale,
            editable: hasValue && (unavailable == nil || keepingDraft(.cellsMultiplier)),
            placeholder: cellScale.editable(1),
            fieldHelp: clearHelp,
            onCommit: { input in
                guard input.changed else { return input.text }
                let current = cellsEditorText
                guard generation == model.editGeneration, model.cellsMultiplierEditorValue != nil,
                      model.cellsMultiplierUnavailableReason == nil || model.canKeepLiveDraft else { return current }
                let encoded: Double
                do { encoded = try cellScale.parse(input.text) }
                catch TrainerPercentField.InputError.legacyFactor(let percent) {
                    return input.rejected(message: localization.string("host.percent.legacyFactor", arguments: [percent]))
                } catch {
                    return input.rejected(message: text("deadcells.error.cellsMultiplierRange"))
                }
                let value = Int(encoded)
                guard value != model.cellsMultiplier else { return current }
                model.commitValueEdit(.cellsMultiplier(value))
                return cellsEditorText
            }
        )
        .id(hasValue)
        .trainerValueReadback(!hasValue ? .unavailable
            : model.numericObservationDelayed ? .previous : (model.liveReady ? .coefficient : .setting))
        .help(clearHelp)
        .environment(\.trainerUnavailableFieldHelp, unavailable.map { localization.string($0) })
    }

    private func liveMultiplierCard(
        _ function: TrainerCheatDefinition, field: DeadCellsLocalMultiplier, tint: Color
    ) -> some View {
        let generation = model.editGeneration
        let unavailable = model.localMultiplierUnavailableReason(field)
        let scale = localScale(field)
        let clearHelp = text(DeadCellsWorkbenchMultiplier(field).helpKey)
        let hasValue = model.multiplierEditorValue(field) != nil
        return TrainerCheatMultiplierCard(
            definition: function,
            tint: tint,
            text: hasValue ? $drafts.binding(.multiplier(field), default: multiplierEditorText(field)) : .constant(""),
            focus: $focusedField,
            focusValue: .multiplier(field),
            field: scale,
            editable: hasValue && (unavailable == nil || keepingDraft(.multiplier(field))),
            placeholder: scale.editable(1),
            fieldHelp: clearHelp,
            onCommit: { input in
                guard input.changed else { return input.text }
                guard generation == model.editGeneration, model.multiplierEditorValue(field) != nil,
                      model.localMultiplierUnavailableReason(field) == nil || model.canKeepLiveDraft else {
                    return multiplierEditorText(field)
                }
                let value: Double
                do { value = try localScale(field).parse(input.text) }
                catch TrainerPercentField.InputError.legacyFactor(let percent) {
                    return input.rejected(message: localization.string("host.percent.legacyFactor", arguments: [percent]))
                } catch {
                    return input.rejected(message: text("deadcells.error.\(field.rawValue)Range"))
                }
                guard value != model.localMultiplier(field) else { return localScale(field).editable(value) }
                model.commitValueEdit(.multiplier(field, value))
                return multiplierEditorText(field)
            }
        )
        .id(hasValue)
        .trainerValueReadback(!hasValue ? .unavailable : model.numericObservationDelayed ? .previous
            : (model.liveReady ? .configured(reportedCoefficient: model.liveValue(field.rawValue).map(localScale(field).display)) : .setting))
        .help(clearHelp)
        .environment(\.trainerUnavailableFieldHelp, unavailable.map { localization.string($0) })
    }

    private var observedDrafts: [Field: String] {
        var observed = Dictionary(uniqueKeysWithValues: LiveField.allCases.map { (Field.live($0), observedText($0)) })
        for slot in ["weapon1", "weapon2"] {
            let ammo = model.liveReady ? model.live?.ammunition?[slot] : nil
            observed[.ammo(slot, ammo?.token)] = ammo.map { String($0.current) } ?? ""
        }
        for field in DeadCellsLocalMultiplier.allCases {
            observed[.multiplier(field)] = multiplierEditorText(field)
        }
        observed[.cellsMultiplier] = cellsEditorText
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

    private func keepingDraft(_ field: Field) -> Bool {
        focusedField == field && model.canKeepLiveDraft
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
        let generation = model.editGeneration
        return { input in
            guard input.changed else { return input.text }
            let current = observedText(field)
            guard generation == model.editGeneration,
                  isObserved(field), canEdit(field) || model.canKeepLiveDraft else { return current }
            guard let value = field.parse(input.text) else {
                return input.rejected(message: text("deadcells.error.invalidValue"))
            }
            model.commitValueEdit(.value(field.rawValue, value))
            return current
        }
    }

    private func text(_ key: String) -> String { localization.string(key) }
}
