import Foundation

/// The inputs of an action. A pick stays in Core until the action is sent. It is
/// dropped when its option disappears or the action describes something else.
extension TrainerPackModel {
    typealias Input = GamePackWorkbench.Input
    typealias Choice = WorkbenchState.Choice

    func choices(_ id: String) -> [Choice] { state?.choices(id) ?? [] }

    /// A choice with a `group` follows the choice input before it.
    func choices(_ input: Input, in row: Row) -> [Choice] {
        let all = choices(input.id)
        guard all.contains(where: { $0.group != nil }),
              let leader = row.inputs.prefix(while: { $0 != input }).last(where: { $0.kind == .choice }) else { return all }
        let group = value(of: leader, in: row)
        return all.filter { $0.group == nil || group == .string($0.group!) }
    }

    /// What the action would send for an input: the player's pick, else what the Worker reports.
    func value(of input: Input, in row: Row) -> BackendValue? {
        let control = state?.controls[input.id]
        switch input.kind {
        case .choice:
            let options = choices(input, in: row)
            func option(_ value: BackendValue?) -> Choice? { options.first { .string($0.id) == value } }
            let offered = [drafts[input.id].map(BackendValue.string), control?.selected].compactMap(option).first(where: \.isEnabled)
            // The reading itself may be an option that cannot be picked.
            return (offered ?? option(control?.value)).map { .string($0.id) }
        case .number(let count):
            guard let start = control?.start, start.numberText != nil else { return nil }
            guard let draft = drafts[input.id] else { return start }
            return (try? count.parse(draft)).map(BackendValue.init(number:))
        }
    }

    /// The number an input starts with, as text.
    func startText(_ input: Input) -> String { state?.controls[input.id]?.start?.numberText ?? "" }

    func missingReason(_ input: Input, in row: Row) -> TrainerTextToken? {
        guard value(of: input, in: row) == nil else { return nil }
        switch input.kind {
        case .choice: return choices(input, in: row).isEmpty ? .nothingToChoose : TrainerTextToken(key: "host.workbench.chooseFirst")
        case .number(let count): return startText(input).isEmpty ? .notReported : count.rejection()
        }
    }

    /// Every input would send the reading it already has.
    func changesNothing(_ row: Row) -> Bool {
        !row.inputs.isEmpty && row.inputs.allSatisfy { input in
            guard let reading = state?.controls[input.id]?.value, let value = value(of: input, in: row) else { return false }
            guard let old = reading.number, let new = value.number else { return reading == value }
            return old.bitPattern == new.bitPattern
        }
    }

    func choose(_ choice: String, for input: Input, in row: Row, generation: UInt64) {
        guard generation == controlGeneration(row.id),
              choices(input, in: row).contains(where: { $0.id == choice && $0.isEnabled }) else { return }
        drafts[input.id] = choice
        dropMissingChoices()
    }

    func type(_ text: String, for input: Input, in row: Row, generation: UInt64) {
        guard generation == controlGeneration(row.id) else { return }
        drafts[input.id] = text == startText(input) ? nil : text
    }

    /// The control describes something else now, or its action was sent.
    func dropDrafts(of id: String) {
        drafts[id] = nil
        workbench.rows.first { $0.id == id }?.inputs.forEach { drafts[$0.id] = nil }
    }

    func dropMissingChoices() {
        guard !drafts.isEmpty else { return }
        for row in workbench.rows {
            for input in row.inputs where input.kind == .choice {
                guard let draft = drafts[input.id] else { continue }
                if !choices(input, in: row).contains(where: { $0.id == draft && $0.isEnabled }) { drafts[input.id] = nil }
            }
        }
    }
}

extension WorkbenchState {
    /// A list the Worker forgot would look like nothing to choose, and two choices with one ID like one.
    func checkChoices() throws {
        func fail(_ message: String) -> DecodingError { .dataCorrupted(.init(codingPath: [], debugDescription: message)) }
        for (id, control) in controls {
            if let list = control.list, lists?[list] == nil { throw fail("\(id) names the missing list \(list)") }
        }
        for choices in controls.values.compactMap(\.choices) + (lists ?? [:]).values {
            let ids = choices.map(\.id)
            if Set(ids).count != ids.count { throw fail("two choices with the same ID in \(ids)") }
        }
    }
}

extension WorkbenchState.Control {
    /// What an input shows before the player changes it.
    var start: BackendValue? { selected ?? value }
}

extension WorkbenchState.Choice {
    var isEnabled: Bool { enabled != false }
}

/// Why Core does not send what the player entered.
struct TrainerPackRejection: Error { let reason: TrainerTextToken }

extension BackendValue {
    /// Every digit of a number, as a count field accepts it.
    var numberText: String? {
        switch self {
        case .integer(let value): String(value)
        case .unsigned(let value): String(value)
        case .real(let value) where value.isFinite: TrainerJSONNumericInput.plainNumberText(value)
        default: nil
        }
    }
}

extension GamePackWorkbench.Count {
    private func bounds(capacity: Int?) -> ClosedRange<Double> {
        minimum ... max(minimum, min(maximum, capacity.map(Double.init) ?? maximum))
    }

    func rejection(capacity: Int? = nil) -> TrainerTextToken { TrainerCountField.rejection(bounds(capacity: capacity), whole: whole) }

    func parse(_ text: String, capacity: Int? = nil) throws -> Double {
        guard let value = TrainerCountField.number(text, bounds: bounds(capacity: capacity), whole: whole) else {
            throw TrainerPackRejection(reason: rejection(capacity: capacity))
        }
        return value
    }
}

extension GamePackWorkbench.Percent {
    var field: TrainerPercentField {
        func points(_ value: Double) -> Decimal { Decimal(string: String(value), locale: Locale(identifier: "en_US_POSIX")) ?? 0 }
        return TrainerPercentField(.relativeScale, encodedAs: factor ? .factor : .percentage, basis: "declared by the pack",
                                   percent: points(minimum) ... points(maximum), step: points(step))
    }

    func parse(_ text: String) throws -> Double {
        if let reset, text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return reset }
        do { return try field.parse(text) } catch let error as TrainerPercentField.InputError {
            throw TrainerPackRejection(reason: field.rejection(error))
        }
    }
}
