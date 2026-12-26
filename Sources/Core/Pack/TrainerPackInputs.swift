import Foundation

/// The inputs of an action. A pick stays in Core until the action is sent. It is
/// dropped when its option disappears or the action describes something else.
extension TrainerPackModel {
    typealias Input = GamePackWorkbench.Input
    typealias Choice = WorkbenchState.Choice

    struct Search {
        let text: String
        let names: TrainerLocalizationStore
        /// Nil while everything matches.
        var found: Set<String>?
    }

    /// A pick as the action's button shows it: what it sends and what that does.
    struct Pick: Equatable {
        let input: String
        let choice: String
        let button: WorkbenchState.Text?
        let destructive: Bool?
    }

    func choices(_ id: String) -> [Choice] { state?.choices(id) ?? [] }

    /// The options shown. One with a `group` follows the choice input before it, and a panel's search hides some.
    func choices(_ input: Input, in row: Row) -> [Choice] {
        var shown = choices(input.id)
        if let found = searches[input.id]?.found { shown.removeAll { !found.contains($0.id) } }
        guard shown.contains(where: { $0.group != nil }),
              let leader = row.inputs.prefix(while: { $0 != input }).last(where: { $0.kind == .choice }) else { return shown }
        let group = value(of: leader, in: row)
        return shown.filter { $0.group == nil || group == .string($0.group!) }
    }

    /// What the action would send for an input: the player's pick, else what the Worker reports.
    /// The input shows the same, so an option that is hidden or refused is neither shown as picked nor sent.
    func value(of input: Input, in row: Row) -> BackendValue? {
        let control = state?.controls[input.id]
        switch input.kind {
        case .choice:
            let options = choices(input, in: row).filter(\.isEnabled).map { BackendValue.string($0.id) }
            return [drafts[input.id].map(BackendValue.string), control?.selected, control?.value]
                .compactMap { $0 }.first(where: options.contains)
        case .number(let count):
            guard let start = control?.start, let text = start.numberText, count.holds(start) else { return nil }
            guard let draft = drafts[input.id] else {
                return (try? count.parse(text, locale: Locale(identifier: "en_US_POSIX"))) == nil ? nil : start
            }
            return (try? count.parse(draft)).map(BackendValue.init(number:))
        }
    }

    func picks(in row: Row) -> [Pick] {
        row.inputs.filter { $0.kind == .choice }.compactMap { input in
            let value = value(of: input, in: row)
            return choices(input, in: row).first { .string($0.id) == value }.map {
                Pick(input: input.id, choice: $0.id, button: $0.button, destructive: $0.destructive)
            }
        }
    }

    /// The pick that says what the action does, if any does. Only one input can.
    func picked(in row: Row) -> Pick? {
        picks(in: row).first { $0.button != nil || $0.destructive != nil }
    }

    /// The number an input starts with, as text.
    func startText(_ input: Input) -> String { state?.controls[input.id]?.start?.numberText ?? "" }

    /// Whether the player can change a number. One that the editor would round is only shown.
    func canEdit(_ input: Input) -> Bool {
        guard case .number(let count) = input.kind, let start = state?.controls[input.id]?.start else { return false }
        return count.holds(start)
    }

    func missingReason(_ input: Input, in row: Row) -> TrainerTextToken? {
        guard value(of: input, in: row) == nil else { return nil }
        switch input.kind {
        case .choice: return choices(input, in: row).isEmpty ? .nothingToChoose : TrainerTextToken(key: "host.workbench.chooseFirst")
        case .number(let count): return startText(input).isEmpty ? .notReported : canEdit(input) ? count.rejection() : .precision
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
        guard generation == controlGeneration(row.id), canEdit(input) else { return }
        drafts[input.id] = text == startText(input) ? nil : text
    }

    /// Narrow the items of a panel by their names in either language. A hidden item cannot be taken by accident.
    func search(_ text: String, for input: Input, names: TrainerLocalizationStore) {
        searches[input.id] = Search(text: text, names: names)
        findChoices()
    }

    /// The Worker's list or the search changed.
    func findChoices() {
        for (id, search) in searches {
            let blank = search.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            searches[id]!.found = blank ? nil : Set(TrainerWorkbenchSearch.matches(search.text, entries: choices(id)) { choice in
                (choice.names.map { Array($0.values) } ?? []) + TrainerPresentationLanguage.allCases.compactMap { language in
                    choice.title.map { search.names.string($0.key, arguments: $0.arguments ?? [], language: language) }
                }
            }.map(\.id))
        }
        dropMissingChoices()
    }

    /// The control describes something else now, or its action was sent.
    func dropDrafts(of id: String) {
        for id in [id] + (workbench.rows.first { $0.id == id }?.inputs.map(\.id) ?? []) {
            drafts[id] = nil
            searches[id] = nil
        }
    }

    private func dropMissingChoices() {
        guard !drafts.isEmpty else { return }
        for row in workbench.rows {
            for input in row.inputs where input.kind == .choice {
                guard let draft = drafts[input.id] else { continue }
                if !choices(input, in: row).contains(where: { $0.id == draft && $0.isEnabled }) { drafts[input.id] = nil }
            }
        }
    }
}

private extension WorkbenchState.Choice {
    /// Says what the action does, instead of its row.
    var decides: Bool { button != nil || destructive != nil }
}

extension WorkbenchState {
    /// Refuse what the page could only show or send wrongly.
    func check(for workbench: GamePackWorkbench) throws {
        func fail(_ message: String) -> DecodingError { .dataCorrupted(.init(codingPath: [], debugDescription: message)) }
        for (id, control) in controls {
            // It would look like nothing to choose.
            if let list = control.list, lists?[list] == nil { throw fail("\(id) names the missing list \(list)") }
            // The Worker could not tell which subject a button was pressed for.
            if control.subject != nil, control.issue == nil, control.binding?.isEmpty != false {
                throw fail("the subject of \(id) has no binding")
            }
        }
        for choices in controls.values.compactMap(\.choices) + (lists ?? [:]).values {
            let ids = choices.map(\.id)
            if Set(ids).count != ids.count { throw fail("two choices with the same ID in \(ids)") }
        }
        for row in workbench.rows {
            // Only the row's binding is sent, so an input's own would be lost without a word.
            for input in row.inputs where controls[input.id]?.binding != nil { throw fail("the input \(input.id) has a binding") }
        }
        // An action in `rows` shows its subject if it has no inputs. Otherwise one of its pickers can say what its button does.
        let actions = workbench.sections.flatMap(\.groups).flatMap { group -> [GamePackWorkbench.Row] in
            if case .rows(let rows) = group { rows } else { [] }
        }.filter { if case .action = $0.kind { true } else { false } }
        let pickers = actions.map { Set($0.inputs.filter { $0.kind == .choice }.map(\.id)) }
        for id in controls.keys.sorted() {
            if controls[id]!.subject != nil, !actions.contains(where: { $0.id == id && $0.inputs.isEmpty }) {
                throw fail("\(id) has no place for a subject")
            }
            if choices(id).contains(where: \.decides), !pickers.contains(where: { $0.contains(id) }) {
                throw fail("the choices of \(id) cannot change a button")
            }
        }
        for inputs in pickers where inputs.filter({ choices($0).contains(where: \.decides) }).count > 1 {
            throw fail("both of \(inputs.sorted()) change one button")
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
    /// Nil if the capacity leaves no number to set.
    func bounds(capacity: Int?, floor: BackendValue? = nil) -> ClosedRange<Double>? {
        let highest = min(maximum, capacity.map(Self.number(notAbove:)) ?? maximum)
        guard floor == nil || floor?.number != nil else { return nil }
        let lowest = max(minimum, floor?.number ?? minimum)
        let first = whole ? lowest.rounded(.up) : lowest
        let last = whole ? highest.rounded(.down) : highest
        return last < first ? nil : first ... last
    }

    func accepts(_ value: Double, capacity: Int?, floor: BackendValue?) -> Bool {
        (!whole || value.rounded() == value) && bounds(capacity: capacity, floor: floor)?.contains(value) == true
    }

    /// A `Double` has no room for every large integer, and rounding up would allow more than the capacity.
    private static func number(notAbove capacity: Int) -> Double {
        let number = Double(capacity)
        return Int(exactly: number).map { $0 <= capacity } == true ? number : number.nextDown
    }

    func rejection(capacity: Int? = nil, floor: BackendValue? = nil) -> TrainerTextToken {
        bounds(capacity: capacity, floor: floor).map { TrainerCountField.rejection($0, whole: whole) } ?? .capacityTooLow
    }

    func parse(_ text: String, capacity: Int? = nil, floor: BackendValue? = nil, locale: Locale = .current) throws -> Double {
        guard let bounds = bounds(capacity: capacity, floor: floor),
              let value = TrainerCountField.number(text, bounds: bounds, whole: whole, locale: locale) else {
            throw TrainerPackRejection(reason: rejection(capacity: capacity, floor: floor))
        }
        return value
    }

    /// Whether the count editor reads its own text of a value back unchanged, whatever the declared bounds.
    func holds(_ value: BackendValue) -> Bool {
        guard let number = value.number, let text = value.numberText else { return false }
        return TrainerCountField.number(text, bounds: -Double.greatestFiniteMagnitude ... Double.greatestFiniteMagnitude, whole: whole,
                                        locale: Locale(identifier: "en_US_POSIX"))?.bitPattern == number.bitPattern
    }
}

extension TrainerPercentField {
    /// The percentage of a reported value with every digit, and whether the editor reads that text back unchanged.
    func reading(_ value: BackendValue) -> (text: String, isEditable: Bool)? {
        guard let digits = value.numberText else { return nil }
        if let number = value.number {
            let anyPercent = TrainerPercentField(meaning, encodedAs: unit, basis: basis,
                                                 percent: -Decimal.greatestFiniteMagnitude ... Decimal.greatestFiniteMagnitude)
            let text = editable(number)
            if (try? anyPercent.parse(text, locale: Locale(identifier: "en_US_POSIX")))?.bitPattern == number.bitPattern { return (text, true) }
        }
        return (unit == .factor ? Self.hundredfold(digits) : digits, false)
    }

    /// Move the decimal point, because no number type here holds every digit.
    private static func hundredfold(_ digits: String) -> String {
        let sign = digits.hasPrefix("-") ? "-" : ""
        let parts = digits.dropFirst(sign.count).split(separator: ".", omittingEmptySubsequences: false)
        let fraction = parts.count == 2 ? String(parts[1]) : ""
        let whole = (parts[0] + (fraction + "00").prefix(2)).drop { $0 == "0" }
        return sign + (whole.isEmpty ? "0" : whole) + (fraction.count > 2 ? "." + fraction.dropFirst(2) : "")
    }
}

extension GamePackWorkbench.Percent {
    /// A pack whose percentages the editor cannot hold does not open.
    var field: TrainerPercentField { editor! }

    func floorIssue(_ floor: BackendValue?) -> TrainerTextToken? {
        guard let floor else { return nil }
        guard let number = floor.number else { return .precision }
        guard let display = field.reading(floor)?.text, let lower = Decimal(string: display, locale: Locale(identifier: "en_US_POSIX")),
              number.isFinite, lower <= field.bounds.upperBound else { return .capacityTooLow }
        return nil
    }

    func accepts(_ value: Double, floor: BackendValue?) -> Bool {
        guard let floor else { return true }
        return floor.number.map { value >= $0 } == true
    }

    func parse(_ text: String) throws -> Double { try parse(text, floor: nil) }

    func parse(_ text: String, floor: BackendValue?) throws -> Double {
        let value: Double
        if let reset, text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { value = reset }
        else {
            do { value = try field.parse(text) } catch let error as TrainerPercentField.InputError {
                throw TrainerPackRejection(reason: field.rejection(error))
            }
        }
        if let issue = floorIssue(floor) { throw TrainerPackRejection(reason: issue) }
        if let floor, !accepts(value, floor: floor) {
            throw TrainerPackRejection(reason: .init(key: "host.percent.range",
                arguments: [field.reading(floor)!.text, field.bounds.upperBound.description]))
        }
        return value
    }
}
