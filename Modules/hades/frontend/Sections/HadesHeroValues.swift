import Foundation
import Observation
import TrainerCore

@MainActor
@Observable
final class HadesHeroValues {
    var numericControlsExpanded = false

    private(set) var invincible = false
    /// Last observed Hero values; live readiness is tracked separately. Nil means no observation.
    private(set) var health: Double?
    private(set) var maxHealth: Double?
    private(set) var money: Double?
    private(set) var rerolls: Double?
    private(set) var healthLocked = false
    private(set) var moneyLocked = false
    private(set) var rerollsLocked = false
    private(set) var godGauge: Double?
    private(set) var maxGodGauge: Double?

    func observed(_ value: HadesHeroValue) -> Double? {
        switch value {
        case .health: health
        case .maxHealth: maxHealth
        case .money: money
        case .rerolls: rerolls
        case .godGauge: godGauge
        }
    }

    // Frozen telemetry stays in the model for recovery and status presentation.
    // Its values must never populate the editor for the current Hero.
    func editorValue(_ field: HadesHeroValue, ready: Bool) -> Double? {
        ready ? observed(field) : nil
    }

    func source(for fields: [HadesHeroValue], ready: Bool) -> TrainerValueReadback {
        let samples = fields.map(observed)
        guard samples.contains(where: { $0 != nil }) else { return .unavailable }
        if ready { return .sample }
        let previous = samples.map { $0.map(HadesModel.displayText) ?? "—" }.joined(separator: " / ")
        return .historical(previous)
    }

    struct Readings: Equatable {
        var health, maxHealth, money, rerolls, godGauge, maxGodGauge: Double?
    }

    // A missing Hero has placeholder zeros. Only a ready observation can supply values.
    nonisolated static func project(_ state: HadesObservation, ready: Bool,
                                    lastHero: HadesLastRuntimeObservation?) -> Readings {
        Readings(
            health: ready ? state.health : lastHero?.health,
            maxHealth: ready ? state.maxHealth : lastHero?.maxHealth,
            money: ready ? state.money : lastHero?.money,
            rerolls: ready ? state.rerolls : lastHero?.rerolls,
            godGauge: ready ? state.godGauge : lastHero?.godGauge,
            maxGodGauge: ready ? state.maxGodGauge : lastHero?.maxGodGauge
        )
    }

    func apply(_ state: HadesObservation, ready: Bool, lastHero: HadesLastRuntimeObservation?) {
        invincible = ready && state.invincible == true
        update(Self.project(state, ready: ready, lastHero: lastHero))
        healthLocked = state.healthLocked ?? false
        moneyLocked = state.moneyLocked ?? false
        rerollsLocked = state.rerollsLocked ?? false
    }

    func applyPreferences(_ state: HadesObservation) {
        healthLocked = state.healthLocked ?? healthLocked
        moneyLocked = state.moneyLocked ?? moneyLocked
        rerollsLocked = state.rerollsLocked ?? rerollsLocked
    }

    func clearRuntime() {
        // A change of target keeps the fixed locks from the preference document.
        invincible = false
        update(Readings())
    }

    private func update(_ readings: Readings) {
        health = readings.health
        maxHealth = readings.maxHealth
        money = readings.money
        rerolls = readings.rerolls
        godGauge = readings.godGauge
        maxGodGauge = readings.maxGodGauge
    }
}

extension HadesModel {
    static func displayText(_ value: Double) -> String {
        value.rounded() == value ? String(format: "%.0f", value) : String(value)
    }
    /// Validation and game meaning stay with Hades; Core only owns completion.
    /// Hero-owned value edits apply to the Hero captured when editing began;
    /// permanent resource edits apply to the loaded save. Invalid or unavailable
    /// edits emit one notice. A profile transition discards an earlier draft silently.
    func completeTextEdit(_ edit: HadesTextEdit, text: String, changed: Bool, target captured: HadesHeroTarget?,
                          runtimeOwnerGeneration capturedGeneration: UInt64? = nil,
                          profileDraftGeneration capturedProfileGeneration: UInt64? = nil,
                          followsPairedAction: Bool = false,
                          onRejection: (TrainerTextToken) -> Void) -> String {
        let current: Double?
        var range = 0.0...1_000_000_000.0
        var integer = true
        var optionalCurrent = false
        var percentField: TrainerPercentField?
        let available: Bool
        var heroOwned = true
        let apply: (Double) -> Void
        switch edit {
        case let .value(value):
            current = values.observed(value)
            if value == .health || value == .maxHealth { range = 1...1_000_000_000 }
            available = canMutate && capturedGeneration == runtimeOwnerGeneration
            apply = { self.setValue(value.rawValue, value: $0, target: captured) }
        case let .resource(id):
            current = balances.resources[id]
            available = resourceEditorUnavailableReason == nil && capturedGeneration == runtimeOwnerGeneration
            heroOwned = false
            apply = { self.setResource(id, value: $0) }
        case let .feature(feature):
            current = settings.number(feature)
            percentField = HadesWorkbenchPercent.fields[feature.rawValue]
            range = feature == .dashBonus ? 0...20 : 0.1...100
            integer = feature == .dashBonus
            available = canEditIntent
            heroOwned = false
            apply = { self.setFeature(feature, value: $0) }
        case .fishingChance:
            current = rooms.fishingChance
            range = 0...100
            integer = false
            optionalCurrent = true
            available = canEditIntent
            heroOwned = false
            apply = { self.setOccurrenceChance($0, for: .generateFishing, fromPairedAction: followsPairedAction) }
        case .chaosGateChance:
            current = rooms.chaosGateChance
            range = 0...100
            integer = false
            optionalCurrent = true
            available = canEditIntent
            heroOwned = false
            apply = { self.setOccurrenceChance($0, for: .generateChaosGate, fromPairedAction: followsPairedAction) }
        }
        let restored = current.map { percentField?.editable($0) ?? Self.displayText($0) } ?? ""
        func reject(_ token: TrainerTextToken) -> String {
            onRejection(token)
            presentFeedback(token, tone: .warning)
            return restored
        }
        guard changed else { return restored }
        if let capturedProfileGeneration, capturedProfileGeneration != profileDraftGeneration { return restored }
        if heroOwned && captured != target {
            return reject(.init(key: "hades.error.staleHero"))
        }
        guard available && (optionalCurrent || current != nil) && !blocksFollowingAction else {
            return reject(.init(key: "hades.input.unavailable"))
        }
        if let percentField {
            do {
                let value = try percentField.parse(text)
                if current != value { apply(value) }
                return percentField.editable(value)
            } catch let error as TrainerPercentField.InputError {
                return reject(percentField.rejection(error))
            } catch {
                return reject(.init(key: "hades.input.invalid"))
            }
        }
        let raw = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let value = Double(raw), value.isFinite, range.contains(value),
              !integer || (Int(raw) != nil && value.rounded() == value) else {
            return reject(.init(key: "hades.input.invalid"))
        }
        if current != value { apply(value) }
        return Self.displayText(value)
    }
    func setValue(_ field: String, value: Double, target: HadesHeroTarget?) {
        let persistsThroughLock =
            ((field == "health" || field == "maxHealth") && values.healthLocked)
            || (field == "money" && values.moneyLocked)
            || (field == "rerolls" && values.rerollsLocked)
        let runOwned = ["health", "maxHealth", "godGauge", "money", "rerolls"].contains(field)
        sendToHero(
            .setValue(field: field, value: value),
            target: target,
            operation: "hades.values",
            warnIfRunOwned: runOwned && !persistsThroughLock
        )
    }

    func lockHealth(_ locked: Bool) {
        sendToHero(
            .lockVital(vital: "health", locked: locked),
            target: target,
            operation: "hades.values"
        )
    }
    func lockMoney(_ locked: Bool) {
        guard !(locked && settings.isEnabled(.infiniteMoney)) else { return }
        sendToHero(
            .lockResource(resource: "Money", locked: locked),
            target: target,
            operation: "hades.values"
        )
    }
    func lockRerolls(_ locked: Bool) {
        guard !(locked && settings.isEnabled(.infiniteRerolls)) else { return }
        sendToHero(
            .lockRerolls(locked: locked),
            target: target,
            operation: "hades.values"
        )
    }
}
