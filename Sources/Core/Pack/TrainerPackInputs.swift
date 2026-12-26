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
        var found: Set<Choice.Identity>?
    }

    /// A rendered button must still mean the same thing when its callback arrives.
    /// Numeric drafts remain live until submission.
    struct ActionIntent: Equatable {
        let picks: [String: String]
        let button: TrainerTextToken
        let destructive: Bool
        let latched: Bool
    }

    func choices(_ id: String) -> [Choice] { state?.choices(id) ?? [] }

    /// Resolve the group before search so hiding one marker cannot make another unique.
    private func groupedChoices(_ input: Input, in row: Row) -> [Choice] {
        let available = choices(input.id)
        guard available.contains(where: { $0.group != nil }),
              let leader = row.inputs.prefix(while: { $0 != input }).last(where: { $0.kind == .choice }) else { return available }
        let group = value(of: leader, in: row)
        return available.filter { $0.group == nil || group == .string($0.group!) }
    }

    func choices(_ input: Input, in row: Row) -> [Choice] {
        var shown = groupedChoices(input, in: row)
        if let found = searches[input.id]?.found { shown.removeAll { !found.contains($0.identity) } }
        return shown
    }

    private func groupMarkers(_ input: Input, in row: Row, matching marker: (Choice) -> Bool) -> [Choice] {
        guard row.inputs.prefix(while: { $0 != input }).contains(where: { $0.kind == .choice }) else { return [] }
        return groupedChoices(input, in: row).filter { $0.group != nil && marker($0) }
    }

    /// What the action would send for an input: the player's pick, else what the Worker reports.
    /// The input shows the same, so an option that is hidden or refused is neither shown as picked nor sent.
    func value(of input: Input, in row: Row) -> BackendValue? {
        let control = state?.controls[input.id]
        let draft = control?.inputEnabled == false ? nil : drafts[input.id]
        switch input.kind {
        case .choice:
            let options = choices(input, in: row).filter(\.isEnabled).map { BackendValue.string($0.id) }
            if control?.inputEnabled == false {
                guard let reported = control?.value else { return nil }
                return options.contains(reported) ? reported : nil
            }
            let frozen = groupMarkers(input, in: row) { $0.inputEnabled == false }
            if !frozen.isEmpty {
                guard frozen.count == 1, options.contains(.string(frozen[0].id)) else { return nil }
                return .string(frozen[0].id)
            }
            if let explicit = [draft.map(BackendValue.string), control?.selected, control?.value]
                .compactMap({ $0 }).first(where: options.contains) { return explicit }
            let defaults = groupMarkers(input, in: row) { $0.selected == true }
            guard defaults.count == 1, options.contains(.string(defaults[0].id)) else { return nil }
            return .string(defaults[0].id)
        case .number(let count):
            guard let start = control?.start, let text = start.numberText, count.holds(start) else { return nil }
            guard let draft else {
                return (try? count.parse(text, locale: Locale(identifier: "en_US_POSIX"))) == nil ? nil : start
            }
            return (try? count.parse(draft)).map(BackendValue.init(number:))
        }
    }

    func actionIntent(_ row: Row) -> ActionIntent {
        guard case .action(let fallback, let inputs) = row.kind else { preconditionFailure("Expected an action row") }
        let control = state?.controls[row.id]
        var picks: [String: String] = [:]
        var owner: Choice?, last: Choice?
        for input in inputs where input.kind == .choice {
            let value = value(of: input, in: row)
            last = choices(input, in: row).first { .string($0.id) == value }
            picks[input.id] = last?.id
            // Only one picker can change the button. The last picker owns the plan.
            if last?.decides == true { owner = last }
        }
        return ActionIntent(picks: picks, button: control?.button?.token ?? owner?.button?.token ?? .init(key: fallback),
                            destructive: row.destructive || owner?.destructive == true,
                            latched: control?.latched ?? last?.latched ?? false)
    }

    /// The number an input starts with, as text.
    func startText(_ input: Input) -> String { state?.controls[input.id]?.start?.numberText ?? "" }

    /// An installed plan can freeze an input without preventing its action
    /// from receiving the reported value, for example to undo that very plan.
    private func inputEnabled(_ input: Input) -> Bool {
        guard let control = state?.controls[input.id] else { return false }
        return control.issue == nil && control.inputEnabled != false
    }

    func canChoose(_ input: Input, in row: Row) -> Bool {
        inputEnabled(input) && groupMarkers(input, in: row) { $0.inputEnabled == false }.isEmpty
            && !choices(input, in: row).isEmpty
    }

    /// Whether the player can change a number. One that the editor would round is only shown.
    func canEdit(_ input: Input) -> Bool {
        guard inputEnabled(input), case .number(let count) = input.kind,
              let start = state?.controls[input.id]?.start else { return false }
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
        !row.retainsSelection && !actionIntent(row).latched && !row.inputs.isEmpty && row.inputs.allSatisfy { input in
            guard let reading = state?.controls[input.id]?.value, let value = value(of: input, in: row) else { return false }
            guard let old = reading.number, let new = value.number else { return reading == value }
            return old.bitPattern == new.bitPattern
        }
    }

    func choose(_ choice: String, for input: Input, in row: Row, generation: UInt64) {
        guard let current = choices(input, in: row).first(where: { $0.id == choice }) else { return }
        choose(current.identity, for: input, in: row, generation: generation)
    }

    /// A native menu's item belongs to the group that displayed it, even if
    /// another group uses the same command ID.
    func choose(_ choice: Choice.Identity, for input: Input, in row: Row, generation: UInt64) {
        guard generation == controlGeneration(row.id), canChoose(input, in: row),
              choices(input, in: row).contains(where: { $0.identity == choice && $0.isEnabled }) else { return }
        drafts[input.id] = choice.id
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
            }.map(\.identity))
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
                if !groupMarkers(input, in: row, matching: { $0.inputEnabled == false }).isEmpty
                    || !choices(input, in: row).contains(where: { $0.id == draft && $0.isEnabled }) {
                    drafts[input.id] = nil
                }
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
        let session = workbench.session
        if session.observedReadiness {
            guard let connectionMode else { throw fail("missing observed connection readiness") }
            if connected && connectionMode != .attachable { throw fail("connected but not attachable") }
            if connectionMode == .launchOwned && (session.launch == nil || connected) { throw fail("no owned launch") }
            let offered: [String: Bool] = ["refresh": true, "connect": session.connect != nil,
                "disconnect": session.disconnect != nil, "launch": session.launch != nil, "disableAll": session.disableAll != nil]
            for name in sessionIssues?.keys.map({ $0 }) ?? [] {
                guard offered[name] == true else { throw fail("unknown session issue role \(name)") }
            }
        } else if connectionMode != nil || sessionIssues != nil {
            throw fail("undeclared observed connection readiness")
        }
        if let currentIssues {
            let ids = currentIssues.map(\.id)
            guard Set(ids).count == ids.count, ids.allSatisfy({ !$0.isEmpty }) else { throw fail("duplicate or empty current issue ID") }
        }
        for (id, control) in controls {
            // It would look like nothing to choose.
            if let list = control.list, lists?[list] == nil { throw fail("\(id) names the missing list \(list)") }
            // The Worker could not tell which subject a button was pressed for.
            if control.subject != nil, control.issue == nil, control.binding?.isEmpty != false {
                throw fail("the subject of \(id) has no binding")
            }
        }
        let dependent = Set(workbench.rows.flatMap { row in
            row.inputs.filter { input in
                input.kind == .choice && row.inputs.prefix(while: { $0 != input }).contains { $0.kind == .choice }
            }.map(\.id)
        })
        func checkIDs(_ choices: [Choice], grouped: Bool) throws {
            for options in Dictionary(grouping: choices, by: \.id).values where options.count > 1 {
                if !grouped || options.contains(where: { $0.group == nil }) || Set(options.map(\.identity)).count != options.count {
                    throw fail("two choices with the same ID in \(choices.map(\.id))")
                }
            }
        }
        for (id, control) in controls {
            if let choices = control.choices { try checkIDs(choices, grouped: dependent.contains(id)) }
        }
        for (list, choices) in lists ?? [:] {
            let users = controls.filter { $0.value.list == list }.keys
            try checkIDs(choices, grouped: !users.isEmpty && users.allSatisfy(dependent.contains))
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
    var start: BackendValue? { inputEnabled == false ? value : selected ?? value }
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
    func bounds(capacity: Int?, floor: BackendValue? = nil, ceiling: BackendValue? = nil) -> ClosedRange<Double>? {
        guard (floor == nil || floor?.number != nil), (ceiling == nil || ceiling?.number != nil) else { return nil }
        let highest = min(maximum, capacity.map(Self.number(notAbove:)) ?? maximum, ceiling?.number ?? maximum)
        let lowest = max(minimum, floor?.number ?? minimum)
        let first = whole ? lowest.rounded(.up) : lowest
        let last = whole ? highest.rounded(.down) : highest
        return last < first ? nil : first ... last
    }

    func accepts(_ value: Double, capacity: Int?, floor: BackendValue?, ceiling: BackendValue? = nil) -> Bool {
        (!whole || value.rounded() == value) && bounds(capacity: capacity, floor: floor, ceiling: ceiling)?.contains(value) == true
    }

    /// A `Double` has no room for every large integer, and rounding up would allow more than the capacity.
    private static func number(notAbove capacity: Int) -> Double {
        let number = Double(capacity)
        return Int(exactly: number).map { $0 <= capacity } == true ? number : number.nextDown
    }

    func rejection(capacity: Int? = nil, floor: BackendValue? = nil, ceiling: BackendValue? = nil) -> TrainerTextToken {
        bounds(capacity: capacity, floor: floor, ceiling: ceiling).map { TrainerCountField.rejection($0, whole: whole) } ?? .capacityTooLow
    }

    func parse(_ text: String, capacity: Int? = nil, floor: BackendValue? = nil, ceiling: BackendValue? = nil, locale: Locale = .current) throws -> Double {
        guard let bounds = bounds(capacity: capacity, floor: floor, ceiling: ceiling),
              let value = TrainerCountField.number(text, bounds: bounds, whole: whole, locale: locale) else {
            throw TrainerPackRejection(reason: rejection(capacity: capacity, floor: floor, ceiling: ceiling))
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
