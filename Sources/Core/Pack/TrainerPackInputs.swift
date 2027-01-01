import Foundation
import Observation

/// Dictionary lookup accepts canonically equivalent spellings. An editor's
/// variant and action keys must name the exact option the Worker reported.
private func editorEntry<Value>(_ values: [String: Value]?, for id: String) -> Value? {
    guard let values, let index = values.index(forKey: id), values[index].key.utf8.elementsEqual(id.utf8) else { return nil }
    return values[index].value
}

extension [WorkbenchState.Choice] {
    /// The choice that a value names, byte for byte, in its owner's group if the choice has one.
    func named(by value: BackendValue?, in group: Data?) -> Element? {
        guard case .string(let id)? = value else { return nil }
        return first {
            $0.id.utf8.elementsEqual(id.utf8) && (group == nil || $0.group == nil || $0.group.map { Data($0.utf8) } == group)
        }
    }
}

/// A closed picker displays one selected item, availability and an owner.
/// Resolve these facts separately from the native menu's full projection.
/// Resolve these derived facts outside SwiftUI's observation scope. A change
/// to an unselected option can refresh the facts without invalidating the view.
@MainActor @Observable
final class TrainerPackPickerReadout {
    struct Key: Hashable {
        let row: GamePackWorkbench.Row
        let input: GamePackWorkbench.Input?
    }

    struct Owner: Hashable {
        let row: String
        let input: String?
        let generation: UInt64
        let parents: [Data?]

        var group: Data? { parents.first ?? nil }
    }

    struct Value: Equatable {
        let owner: Owner
        let choice: WorkbenchState.Choice?
        let hasChoices: Bool
        let canChoose: Bool
        let reason: TrainerTextToken?
    }

    private(set) var value: Value
    @ObservationIgnored private let read: @MainActor () -> Value
    @ObservationIgnored private var isStale = false

    init(read: @escaping @MainActor () -> Value) {
        self.read = read
        value = read()
        refresh()
    }

    /// Resolves what changed since the last reading, if anything did.
    func settle() {
        if isStale { refresh() }
    }

    private func refresh() {
        isStale = false
        let next = withObservationTracking(read) { [weak self] in
            // Observation callbacks precede the mutation. The model settles its
            // readouts at the end of a report or a local pick, so that a menu
            // never waits for its new owner. Other changes settle on the next turn.
            MainActor.assumeIsolated { self?.isStale = true }
            DispatchQueue.main.async { self?.settle() }
        }
        if value != next { value = next }
    }
}

/// The inputs of an action. A pick stays in Core until the action is sent. It is
/// dropped when its option disappears or the action describes something else.
extension TrainerPackModel {
    typealias Input = GamePackWorkbench.Input
    typealias Choice = WorkbenchState.Choice

    struct Search: Equatable {
        let text: String
        let names: TrainerLocalizationStore
        /// Nil while everything matches.
        var found: Set<Choice.Identity>?

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.text.utf8.elementsEqual(rhs.text.utf8) && lhs.names === rhs.names && lhs.found == rhs.found
        }
    }

    /// A rendered button must still mean the same thing when its callback arrives.
    /// Ordinary numeric drafts remain live until submission. A confirmation
    /// also owns the numbers displayed for review.
    struct ActionIntent: Equatable {
        let picks: [String: String]
        let reviewedNumbers: [String: UInt64]
        var inputRevision: UInt64 = 0
        let button: TrainerTextToken
        var buttonNames: [String: String]? = nil
        let destructive: Bool
        let latched: Bool

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.button == rhs.button && lhs.buttonNames == rhs.buttonNames
                && lhs.destructive == rhs.destructive && lhs.latched == rhs.latched
                && lhs.reviewedNumbers == rhs.reviewedNumbers && lhs.inputRevision == rhs.inputRevision
                && lhs.picks.count == rhs.picks.count
                && lhs.picks.allSatisfy { key, id in rhs.picks[key]?.utf8.elementsEqual(id.utf8) == true }
        }
    }

    func settingsSubject(of editor: GamePackWorkbench.ChoiceEditor) -> String? {
        editorSettingsSubjects[editor.id] ?? editor.layout.settingsSubject
    }

    /// Selections stay in their own rows. Only the active subject owns the header.
    /// Returning to a subject is a new edit, not a way to revive its old level draft.
    @discardableResult
    func activateSettings(for row: Row) -> (switched: Bool, needsReview: Bool) {
        guard let subject = row.subjectInput,
              let editor = workbench.editors.first(where: { $0.layout.settingsSubject != nil && $0.actions.contains { $0.id == row.id } }),
              let old = settingsSubject(of: editor), old != subject else { return (false, false) }
        func settings(_ subject: String) -> [String: BackendValue] {
            var result = [String: BackendValue]()
            for reader in editor.rows where reader.subjectInput == subject {
                for input in reader.inputs where editor.layout.header.contains(input.id) && !inputOmitted(input, in: reader) {
                    result[input.param] = value(of: input, in: reader)
                }
            }
            return result
        }
        let before = settings(old)
        for reader in editor.rows where reader.subjectInput == old {
            for input in reader.inputs where input.retainChoice && !input.retainsOwnerChoice && editor.layout.header.contains(input.id)
                && retainedChoiceValues[input.preferenceKey] == nil {
                if case .string(let choice) = before[input.param] { retainedChoiceValues[input.preferenceKey] = choice }
            }
        }
        for input in editor.inputs where editor.layout.header.contains(input.id) {
            if case .number = input.kind { drafts[input.id] = nil }
            inputRevisions.advance(input.id)
            if input.kind == .choice { choiceMenuRevisions.advance(input.id) }
        }
        editorSettingsSubjects[editor.id] = subject
        reviewedAdjustments.subtract(editor.rows.map(\.id))
        return (true, editor.layout.confirmSettingsChange && !WorkbenchState.Control.sameBinding(before, settings(subject)))
    }

    func choices(_ id: String) -> [Choice] {
        guard let control = reportedControl(id) else { return [] }
        return control.choices ?? control.list.flatMap(reportedList) ?? []
    }

    func pickerOwner(_ row: Row, input: Input?) -> TrainerPackPickerReadout.Owner {
        let revision = input.flatMap { choiceMenuRevisions[$0.id] } ?? 0
        return .init(row: row.id, input: input?.id, generation: controlGeneration(row.id) &+ revision,
                     parents: input.map { pickerParents($0, in: row) } ?? [])
    }

    /// Preserve the entire declared ancestor chain. The older grouped rows
    /// (world exits and mutations) use the preceding choice as their owner.
    private func pickerParents(_ input: Input, in row: Row) -> [Data?] {
        guard input.kind == .choice else { return [] }
        var parents: [Data?] = [], child = input
        while let parent = child.dependsOn, let leader = row.inputs.first(where: { $0.id == parent }) {
            parents.append(inputOwner(child, in: row).map { Data($0.utf8) })
            child = leader
        }
        if let parent = row.inputs.prefix(while: { $0 != child }).last(where: { $0.kind == .choice }),
           choices(child.id).contains(where: { $0.group != nil }) {
            let group: Data?
            if case .string(let id) = value(of: parent, in: row) { group = Data(id.utf8) }
            else { group = nil }
            parents.append(group)
        }
        return parents
    }

    func pickerParentOwners(in rows: [Row]) -> [TrainerPackPickerReadout.Key: [Data?]] {
        var owners: [TrainerPackPickerReadout.Key: [Data?]] = [:]
        for row in rows {
            for input in row.inputs where input.kind == .choice {
                let parents = pickerParents(input, in: row)
                if !parents.isEmpty { owners[.init(row: row, input: input)] = parents }
            }
        }
        return owners
    }

    func retireChangedPickerParents(_ previous: [TrainerPackPickerReadout.Key: [Data?]], in rows: [Row]) {
        let current = pickerParentOwners(in: rows)
        for key in Set(previous.keys).union(current.keys) where previous[key] != current[key] {
            choiceMenuRevisions.advance(key.input!.id)
        }
    }

    func pickerChoices(_ row: Row, input: Input?) -> [Choice] {
        input.map { displayedChoices($0, in: row) } ?? choices(row.id)
    }

    func pickerSelected(_ row: Row, input: Input?) -> BackendValue? {
        if let input { return value(of: input, in: row) }
        return reportedControl(row.id)?.value
    }

    func pickerValue(_ row: Row, input: Input?) -> TrainerPackPickerReadout.Value {
        let owner = pickerOwner(row, input: input)
        let choices = pickerChoices(row, input: input)
        let selected = pickerSelected(row, input: input)
        // Its name, notes and help. Only the menu, its search and the action use the rest.
        let current = choices.named(by: selected, in: owner.group).map {
            Choice(id: $0.id, names: $0.names, title: $0.title, detail: $0.detail, detailNames: $0.detailNames, group: $0.group,
                   help: $0.help, count: $0.count, menu: $0.menu, warnings: $0.warnings)
        }
        let reason = unavailableReason(row)
        return .init(owner: owner, choice: current, hasChoices: !choices.isEmpty,
                     canChoose: input.map { canChoose($0, in: row) } ?? (reason == nil), reason: reason)
    }

    func installPickerReadouts() {
        for row in declaredRows {
            let inputs: [Input?]
            if row.kind == .select { inputs = [nil] }
            else { inputs = row.inputs.filter { $0.kind == .choice }.map(Optional.some) }
            for input in inputs { _ = pickerReadout(row, input: input) }
        }
    }

    /// Every declared picker has one from the start. A view can also draw a row that the pack doesn't declare.
    func pickerReadout(_ row: Row, input: Input?) -> TrainerPackPickerReadout {
        let key = TrainerPackPickerReadout.Key(row: row, input: input)
        if let known = pickerReadouts[key] { return known }
        let readout = TrainerPackPickerReadout { [weak self] in
            self?.pickerValue(row, input: input)
                ?? .init(owner: .init(row: row.id, input: input?.id, generation: 0, parents: []), choice: nil, hasChoices: false, canChoose: false, reason: nil)
        }
        pickerReadouts[key] = readout
        return readout
    }

    func settlePickers() {
        for readout in pickerReadouts.values { readout.settle() }
    }

    /// A closed projection can lag a receipt by one main-queue turn. Validate
    /// the actual owner and latest item before using the current input revision.
    func pickMenuChoice(_ identity: Choice.Identity, row: Row, input: Input?, owner: TrainerPackPickerReadout.Owner) {
        guard pickerOwner(row, input: input) == owner else { return }
        if let input {
            chooseDisplayed(identity, for: input, in: row, owner: owner)
        } else {
            select(identity.id, in: row, generation: controlGeneration(row.id))
        }
    }

    /// The single declared parent owns a dependent input's effective reading.
    private func inputVariant(_ input: Input, in row: Row) -> WorkbenchState.InputVariant? {
        guard let owner = inputOwner(input, in: row) else { return nil }
        return editorEntry(reportedControl(input.id)?.variants, for: owner)
    }

    func resolvedInput(_ input: Input, in row: Row) -> WorkbenchState.Control? {
        resolvedInput(input, owner: inputOwner(input, in: row))
    }

    private func resolvedInput(_ input: Input, owner: String?) -> WorkbenchState.Control? {
        guard let control = reportedControl(input.id) else { return nil }
        guard input.dependsOn != nil else { return control }
        guard let owner, let v = editorEntry(control.variants, for: owner), v.omitted != true else { return nil }
        return .init(value: v.value, issue: v.issue, choices: v.choices ?? v.list.flatMap(reportedList), selected: v.selected,
                     minimum: v.minimum, ceiling: v.ceiling, inputEnabled: v.inputEnabled)
    }

    func inputOmitted(_ input: Input, in row: Row) -> Bool {
        input.optional && inputVariant(input, in: row)?.omitted == true
    }

    func inputGeneration(_ input: Input, in row: Row) -> UInt64 {
        controlGeneration(row.id) &+ (inputRevisions[input.id] ?? 0)
    }

    func inputOwner(_ input: Input, in row: Row) -> String? {
        guard let parent = input.dependsOn,
              let leader = row.inputs.first(where: { $0.id == parent }),
              case .string(let id) = value(of: leader, in: row) else { return nil }
        return id
    }

    private func ownedChoices(_ input: Input, owner: String?) -> [Choice] {
        guard input.dependsOn != nil else { return choices(input.id) }
        guard let owner else { return [] }
        return (resolvedInput(input, owner: owner)?.choices ?? []).map {
            var choice = $0
            choice.group = owner
            return choice
        }
    }

    /// Search the full editor directory, not only the current source. The
    /// result carries its actual parent and changes only local selections.
    private func editorSearchCatalog(_ input: Input, in row: Row) -> [Choice] {
        guard let parent = input.dependsOn, let leader = row.inputs.first(where: { $0.id == parent }),
              let variants = reportedControl(input.id)?.variants else { return choices(input.id) }
        return choices(leader, in: row, applySearch: false).flatMap { choice -> [Choice] in
            guard let variant = editorEntry(variants, for: choice.id), variant.omitted != true else { return [] }
            return (variant.choices ?? variant.list.flatMap(reportedList) ?? []).map {
                var result = $0
                result.group = choice.id
                return result
            }
        }
    }

    func displayedChoices(_ input: Input, in row: Row) -> [Choice] {
        guard let found = searches[input.id]?.found,
              workbench.editors.contains(where: { $0.searchInput == input.id }) else { return choices(input, in: row) }
        return editorSearchCatalog(input, in: row).filter { found.contains($0.identity) }
    }

    func chooseDisplayed(_ choice: Choice.Identity, for input: Input, in row: Row, owner: TrainerPackPickerReadout.Owner) {
        guard owner == pickerOwner(row, input: input),
              displayedChoices(input, in: row).contains(where: { $0.identity == choice && $0.isEnabled }) else { return }
        if workbench.editors.contains(where: { $0.searchInput == input.id }),
           let parent = input.dependsOn, let leader = row.inputs.first(where: { $0.id == parent }),
           let owner = choice.group, inputOwner(input, in: row)?.utf8.elementsEqual(owner.utf8) != true {
            guard choices(leader, in: row).contains(where: { $0.id.utf8.elementsEqual(owner.utf8) && $0.isEnabled }) else { return }
            choose(owner, for: leader, in: row, generation: inputGeneration(leader, in: row))
            guard inputOwner(input, in: row)?.utf8.elementsEqual(owner.utf8) == true else { return }
        }
        guard choices(input, in: row).contains(where: { $0.identity == choice && $0.isEnabled }) else { return }
        choose(choice, for: input, in: row, generation: inputGeneration(input, in: row))
    }

    /// Resolve the group before search so hiding one marker cannot make another unique.
    private func groupedChoices(_ input: Input, in row: Row, submitted: [String: String]? = nil) -> [Choice] {
        let owner = if let submitted { input.dependsOn.flatMap { submitted[$0] } } else { inputOwner(input, in: row) }
        let available = ownedChoices(input, owner: owner)
        guard available.contains(where: { $0.group != nil }),
              let leader = input.dependsOn.flatMap({ parent in row.inputs.first { $0.id == parent } })
                ?? row.inputs.prefix(while: { $0 != input }).last(where: { $0.kind == .choice }) else { return available }
        let group = if let submitted { submitted[leader.id].map(BackendValue.string) } else { value(of: leader, in: row) }
        return available.filter { choice in
            guard let owner = choice.group else { return true }
            return group?.sameWireIdentity(as: .string(owner)) == true
        }
    }

    func choices(_ input: Input, in row: Row, applySearch: Bool = true) -> [Choice] {
        var shown = groupedChoices(input, in: row)
        if applySearch, let found = searches[input.id]?.found { shown.removeAll { !found.contains($0.identity) } }
        return shown
    }

    private func groupMarkers(_ input: Input, in row: Row, within grouped: [Choice]? = nil,
                              matching marker: (Choice) -> Bool) -> [Choice] {
        guard row.inputs.prefix(while: { $0 != input }).contains(where: { $0.kind == .choice }) else { return [] }
        return (grouped ?? groupedChoices(input, in: row)).filter { $0.group != nil && marker($0) }
    }

    /// Local intent survives a form reset. Bounds, availability and group
    /// markers always come from the latest report, including for queued actions.
    private struct InputDraft {
        let draft: String?
        let retained: String?
        let found: Set<Choice.Identity>?
    }

    private func inputDraft(_ input: Input) -> InputDraft {
        .init(draft: drafts[input.id], retained: retainedChoiceValues[input.preferenceKey], found: searches[input.id]?.found)
    }

    private func choiceValue(_ input: Input, in row: Row, control: WorkbenchState.Control?,
                             grouped: [Choice], form: InputDraft) -> BackendValue? {
        let options = grouped.compactMap { $0.isEnabled && form.found?.contains($0.identity) != false ? $0.id : nil }
        func accepts(_ value: BackendValue) -> Bool {
            guard case .string(let id) = value else { return false }
            return options.contains { $0.utf8.elementsEqual(id.utf8) }
        }
        if control?.inputEnabled == false {
            guard let reported = control?.value else { return nil }
            return accepts(reported) ? reported : nil
        }
        let frozen = groupMarkers(input, in: row, within: grouped) { $0.inputEnabled == false }
        if !frozen.isEmpty {
            guard frozen.count == 1, accepts(.string(frozen[0].id)) else { return nil }
            return .string(frozen[0].id)
        }
        if input.retainChoice, let previous = form.retained {
            if input.retainsOwnerChoice {
                if WorkbenchState.canRetainSelection(previous, connected: connected, input: control, choices: choices(input.id)),
                   accepts(.string(previous)) { return .string(previous) }
            } else if accepts(.string(previous)) { return .string(previous) }
            if !input.retainsOwnerChoice, let order = reportedControl(input.id)?.choiceOrder {
                if let next = TrainerOrderedOptionReconciler.resolve(previous: previous, supported: options, preferredOrder: order).option,
                   accepts(.string(next)) {
                    return .string(next)
                }
            }
        }
        if let explicit = [form.draft.map(BackendValue.string), control?.selected, control?.value]
            .compactMap({ $0 }).first(where: accepts) { return explicit }
        let defaults = groupMarkers(input, in: row, within: grouped) { $0.selected == true }
        guard defaults.count == 1, accepts(.string(defaults[0].id)) else { return nil }
        return .string(defaults[0].id)
    }

    private func numberValue(_ count: GamePackWorkbench.Count, control: WorkbenchState.Control?,
                             draft: String?) -> BackendValue? {
        guard let control, let start = control.start, let text = start.numberText, count.holds(start) else { return nil }
        if control.inputEnabled != false, let draft {
            return (try? count.parse(draft, floor: control.minimum, ceiling: control.ceiling)).map(BackendValue.init(number:))
        }
        return (try? count.parse(text, floor: control.minimum, ceiling: control.ceiling,
                                 locale: Locale(identifier: "en_US_POSIX"))) == nil ? nil : start
    }

    /// What the action would send for an input: the player's pick, else what the Worker reports.
    /// The input shows the same, so an option that is hidden or refused is neither shown as picked nor sent.
    func value(of input: Input, in row: Row) -> BackendValue? {
        let control = resolvedInput(input, in: row)
        switch input.kind {
        case .choice:
            return choiceValue(input, in: row, control: control, grouped: groupedChoices(input, in: row), form: inputDraft(input))
        case .number(let count):
            return numberValue(count, control: control, draft: drafts[input.id])
        }
    }

    func selectedSubjectAction(_ row: Row) -> WorkbenchState.SubjectAction? {
        selectedSubject(row).flatMap { editorEntry(reportedControl(row.id)?.subjectActions, for: $0) }
    }

    func selectedSubject(_ row: Row) -> String? {
        guard let subject = row.subjectInput, let input = row.inputs.first(where: { $0.id == subject }),
              case .string(let choice) = value(of: input, in: row) else { return nil }
        return choice
    }

    func actionIntent(_ row: Row) -> ActionIntent {
        // Input revisions advance monotonically when a field is retired.
        // Returning to a former subject must not revive a rendered button.
        var intent = currentAction(row)
        for input in row.inputs { intent.inputRevision &+= inputRevisions[input.id] ?? 0 }
        return intent
    }

    private func currentAction(_ row: Row) -> ActionIntent {
        actionIntent(row) { input in
            let value = value(of: input, in: row)
            return choices(input, in: row).first { value?.sameWireIdentity(as: .string($0.id)) == true }
        }
    }

    private func actionIntent(_ row: Row, resolving choice: (Input) -> Choice?) -> ActionIntent {
        guard case .action(let fallback, let inputs) = row.kind else { preconditionFailure("Expected an action row") }
        let control = reportedControl(row.id)
        var picks: [String: String] = [:]
        var owner: Choice?, last: Choice?
        for input in inputs where input.kind == .choice {
            last = choice(input)
            picks[input.id] = last?.id
            // Only one picker can change the button. The last picker owns the plan.
            if last?.decides == true { owner = last }
        }
        let reviewButton = reviewedAdjustments.contains(row.id) ? row.confirmAdjustment.map { TrainerTextToken(key: $0) } : nil
        var reviewedNumbers: [String: UInt64] = [:]
        if reviewButton != nil {
            for input in inputs {
                guard case .number = input.kind else { continue }
                reviewedNumbers[input.id] = value(of: input, in: row)?.number?.bitPattern
            }
        }
        let subject = row.subjectInput.flatMap { picks[$0] }.flatMap { editorEntry(control?.subjectActions, for: $0) }
        return ActionIntent(picks: picks, reviewedNumbers: reviewedNumbers,
                            button: reviewButton ?? subject?.button?.token ?? control?.button?.token ?? owner?.button?.token ?? .init(key: fallback),
                            buttonNames: reviewButton == nil ? subject?.buttonNames : nil,
                            destructive: subject?.destructive ?? (row.destructive || owner?.destructive == true),
                            latched: reviewButton != nil || (subject?.latched ?? control?.latched ?? last?.latched ?? false))
    }

    /// A queued action owns its submitted inputs. The form may already have
    /// cleared them, or the player may be preparing a different request.
    func checkAction(_ row: Row, generation: UInt64, sending values: BackendFields) -> () -> Bool {
        let submitted = currentAction(row)
        let fields = row.inputs.map { ($0, inputOmitted($0, in: row), inputDraft($0)) }
        return { [weak self] in
            guard let self, generation == self.controlGeneration(row.id), let state = self.state,
                  let action = state.controls[row.id], action.issue == nil else { return false }
            if let subject = row.subjectInput {
                guard let id = submitted.picks[subject], action.admitsSubject(id) else { return false }
            }
            var choices: [String: Choice] = [:]
            for (input, omitted, form) in fields {
                guard let report = state.controls[input.id] else { return false }
                let owner = input.dependsOn.flatMap { submitted.picks[$0] }
                if omitted {
                    guard let owner, editorEntry(report.variants, for: owner)?.omitted == true else { return false }
                    continue
                }
                guard report.issue == nil, let control = self.resolvedInput(input, owner: owner),
                      control.issue == nil else { return false }
                if case .number(let count) = input.kind {
                    // A reading may change between 6 and 6.0. Preserve the
                    // actual number including the sign of a reported zero.
                    guard let sent = values[input.param]?.number,
                          let current = self.numberValue(count, control: control, draft: form.draft)?.number,
                          current.bitPattern == sent.bitPattern else { return false }
                    continue
                }
                let grouped = self.groupedChoices(input, in: row, submitted: submitted.picks)
                let value = self.choiceValue(input, in: row, control: control, grouped: grouped, form: form)
                guard let id = submitted.picks[input.id], value?.sameWireIdentity(as: .string(id)) == true,
                      let choice = grouped.first(where: { $0.id.utf8.elementsEqual(id.utf8) }) else { return false }
                choices[input.id] = choice
            }
            return self.actionIntent(row) { choices[$0.id] } == submitted
        }
    }

    /// The number an input starts with, as text.
    func startText(_ input: Input, in row: Row) -> String { resolvedInput(input, in: row)?.start?.numberText ?? "" }

    /// An installed plan can freeze an input without preventing its action
    /// from receiving the reported value, for example to undo that very plan.
    private func inputEnabled(_ input: Input, in row: Row) -> Bool {
        guard let control = resolvedInput(input, in: row) else { return false }
        return control.issue == nil && control.inputEnabled != false
    }

    func canChoose(_ input: Input, in row: Row) -> Bool {
        if searches[input.id]?.found != nil, workbench.editors.contains(where: { $0.searchInput == input.id }) {
            return reportedControl(input.id)?.issue == nil && !displayedChoices(input, in: row).isEmpty
        }
        return inputEnabled(input, in: row) && groupMarkers(input, in: row) { $0.inputEnabled == false }.isEmpty
            && !choices(input, in: row).isEmpty
    }

    /// Whether the player can change a number. One that the editor would round is only shown.
    func canEdit(_ input: Input, in row: Row) -> Bool {
        guard inputEnabled(input, in: row), case .number(let count) = input.kind,
              let control = resolvedInput(input, in: row), let start = control.start else { return false }
        return count.holds(start) && count.bounds(capacity: nil, floor: control.minimum, ceiling: control.ceiling) != nil
    }

    func missingReason(_ input: Input, in row: Row) -> TrainerTextToken? {
        guard !inputOmitted(input, in: row), value(of: input, in: row) == nil else { return nil }
        switch input.kind {
        case .choice: return choices(input, in: row).isEmpty ? .nothingToChoose : TrainerTextToken(key: "host.workbench.chooseFirst")
        case .number(let count):
            let control = resolvedInput(input, in: row)
            return startText(input, in: row).isEmpty ? .notReported : canEdit(input, in: row) ? count.rejection(floor: control?.minimum, ceiling: control?.ceiling) : .precision
        }
    }

    /// Every input would send the reading it already has.
    func changesNothing(_ row: Row) -> Bool {
        let edited = row.changedInputs.map { ids in row.inputs.filter { ids.contains($0.id) } } ?? row.inputs
        let included = edited.filter { !inputOmitted($0, in: row) }
        return !row.retainsSelection && !actionIntent(row).latched && !included.isEmpty && included.allSatisfy { input in
            guard let reading = resolvedInput(input, in: row)?.value, let value = value(of: input, in: row) else { return false }
            guard let old = reading.number, let new = value.number else { return reading.sameWireIdentity(as: value) }
            return old.bitPattern == new.bitPattern
        }
    }

    func choose(_ choice: String, for input: Input, in row: Row, generation: UInt64) {
        guard let current = choices(input, in: row).first(where: { $0.id.utf8.elementsEqual(choice.utf8) }) else { return }
        choose(current.identity, for: input, in: row, generation: generation)
    }

    /// A native menu's item belongs to the group that displayed it, even if
    /// another group uses the same command ID.
    func choose(_ identity: Choice.Identity, for input: Input, in row: Row, generation: UInt64) {
        guard generation == inputGeneration(input, in: row), canChoose(input, in: row),
              choices(input, in: row).contains(where: { $0.identity == identity && $0.isEnabled }) else { return }
        let parentOwners = pickerParentOwners(in: declaredRows)
        defer {
            retireChangedPickerParents(parentOwners, in: declaredRows)
            settlePickers()
        }
        activateSettings(for: row)
        let choice = identity.id
        let editor = workbench.editors.first { $0.inputs.contains(where: { $0.id == input.id }) }
        let old: [(Input, Row, BackendValue?)] = editor?.inputs.compactMap { child in
            editor?.reader(of: child, subject: editor.flatMap { settingsSubject(of: $0) }).map { parentRow in
                (child, parentRow, value(of: child, in: parentRow))
            }
        } ?? []
        let was = value(of: input, in: row)
        drafts[input.id] = choice
        if input.retainsOwnerChoice {
            retainedChoiceValues[input.preferenceKey] = state?.canRetainSelection(choice, inputID: input.id) == true ? choice : nil
        } else if input.retainChoice {
            retainedChoiceValues[input.preferenceKey] = choice
            for other in workbench.editors where other.inputs.contains(where: { $0.preferenceKey == input.preferenceKey }) {
                for dependent in other.inputs where dependent.preferenceKey == input.preferenceKey {
                    drafts[dependent.id] = nil
                    adjustedInputs.remove(dependent.id)
                }
                reviewedAdjustments.subtract(other.rows.map(\.id))
            }
            drafts[input.id] = choice
        }
        adjustedInputs.remove(input.id)
        if let editor { reviewedAdjustments.subtract(editor.rows.map(\.id)) }
        if was?.sameWireIdentity(as: .string(choice)) != true {
            var changed = Set([input.id])
            for (child, parentRow, previous) in old where child.dependsOn.map(changed.contains) == true {
                drafts[child.id] = nil
                adjustedInputs.remove(child.id)
                inputRevisions.advance(child.id)
                if child.retainChoice {
                    if retainedChoiceValues[child.preferenceKey] == nil, case .string(let previous) = previous {
                        retainedChoiceValues[child.preferenceKey] = previous
                    }
                    if let option = retainedChoiceValues[child.preferenceKey] {
                        if choices(child, in: parentRow, applySearch: false).contains(where: { $0.id.utf8.elementsEqual(option.utf8) && $0.isEnabled }) {
                            drafts[child.id] = option
                        } else if value(of: child, in: parentRow) != nil {
                            adjustedInputs.insert(child.id)
                        }
                    }
                }
                changed.insert(child.id)
            }
        }
        findChoices()
    }

    func type(_ text: String, for input: Input, in row: Row, generation: UInt64) {
        guard generation == inputGeneration(input, in: row), canEdit(input, in: row) else { return }
        drafts[input.id] = text == startText(input, in: row) ? nil : text
        if !reviewedAdjustments.isEmpty, let editor = workbench.editors.first(where: { $0.inputs.contains(input) }) {
            reviewedAdjustments.subtract(editor.rows.map(\.id))
        }
    }

    func needsAdjustmentReview(_ row: Row) -> Bool {
        row.inputs.contains { input in
            if adjustedInputs.contains(input.id) { return true }
            guard input.retainChoice, !input.retainsOwnerChoice, !inputOmitted(input, in: row),
                  let preferred = retainedChoiceValues[input.preferenceKey],
                  let actual = value(of: input, in: row) else { return false }
            return !actual.sameWireIdentity(as: .string(preferred))
        }
    }

    /// Narrow the items of a panel by their names in either language. A hidden item cannot be taken by accident.
    func search(_ text: String, for input: Input, names: TrainerLocalizationStore) {
        let scopes = editorInputScopes()
        let parentOwners = pickerParentOwners(in: declaredRows)
        searches[input.id] = Search(text: text, names: names)
        findChoices()
        retireChangedEditorScopes(scopes)
        retireChangedPickerParents(parentOwners, in: declaredRows)
        settlePickers()
    }

    /// The Worker's list or the search changed.
    func findChoices() {
        for (id, search) in searches.values {
            let blank = search.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            let editorRow = workbench.editors.flatMap(\.rows).first { $0.inputs.contains(where: { $0.id == id }) }
            let entries = editorRow.flatMap { row in row.inputs.first(where: { $0.id == id }).map { editorSearchCatalog($0, in: row) } } ?? choices(id)
            searches[id]!.found = blank ? nil : Set(TrainerWorkbenchSearch.matches(search.text, entries: entries) { choice in
                var terms = (choice.names.map { Array($0.values) } ?? []) + TrainerPresentationLanguage.allCases.compactMap { language in
                    choice.title.map { search.names.string($0.key, arguments: $0.arguments ?? [], language: language) }
                }
                terms += (choice.searchTerms ?? []) + Array(choice.menu?.values ?? [:].values)
                if editorRow != nil {
                    terms += [choice.id] + Array(choice.help?.values ?? [:].values) + Array(choice.sectionNames?.values ?? [:].values)
                    if let group = choice.group, let row = editorRow,
                       let parent = row.inputs.first(where: { $0.id == id })?.dependsOn,
                       let source = choices(parent).first(where: { $0.id == group }) {
                        terms += [group] + Array(source.names?.values ?? [:].values)
                        if let title = source.title {
                            terms += TrainerPresentationLanguage.allCases.map {
                                search.names.string(title.key, arguments: title.arguments ?? [], language: $0)
                            }
                        }
                    }
                    if let title = choice.section {
                        terms += TrainerPresentationLanguage.allCases.map {
                            search.names.string(title.key, arguments: title.arguments ?? [], language: $0)
                        }
                    }
                }
                return terms
            }.map(\.identity))
        }
        dropMissingChoices()
    }

    /// The control describes something else now, or its action was sent.
    func dropDrafts(of id: String) {
        let rows = declaredRows.filter { $0.id == id }
        let parentOwners = pickerParentOwners(in: rows)
        for id in [id] + (rows.first?.inputs.map(\.id) ?? []) {
            drafts[id] = nil
            searches[id] = nil
            adjustedInputs.remove(id)
            reviewedAdjustments.remove(id)
        }
        retireChangedPickerParents(parentOwners, in: rows)
    }

    /// Retention is limited to declared top-level choices. The same owner can
    /// change its native action bindings, but never resurrect a stale callback
    /// or preserve a value/operation draft from those bindings.
    func ownerRetainedSelections(in next: WorkbenchState) -> [String: String] {
        guard let previous = state else { return [:] }
        var retained: [String: String] = [:]
        for input in declaredRows.flatMap(\.inputs) where input.retainsOwnerChoice {
            guard let choice = retainedChoiceValues[input.preferenceKey] else { continue }
            if next.retainsSelection(choice, inputID: input.id, from: previous) {
                retained[input.preferenceKey] = choice
            } else if let replacement = next.replacementSelection(of: choice, inputID: input.id, from: previous) {
                retained[input.preferenceKey] = replacement
            }
        }
        return retained
    }

    struct EditorInputScope: Equatable {
        let effective: BackendValue?
        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.owner == rhs.owner && lhs.choices == rhs.choices && lhs.floor == rhs.floor && lhs.ceiling == rhs.ceiling
                && lhs.enabled == rhs.enabled && lhs.issue == rhs.issue && lhs.omitted == rhs.omitted
        }
        let owner: Choice.Identity?
        let choices: [Choice]?
        let floor: BackendValue?
        let ceiling: BackendValue?
        let enabled: Bool?
        let issue: WorkbenchState.Text?
        let omitted: Bool
    }

    func editorInputScopes() -> [String: EditorInputScope] {
        guard state != nil else { return [:] }
        var scopes: [String: EditorInputScope] = [:]
        for editor in workbench.editors {
            for input in editor.inputs where input.dependsOn != nil {
                let row = editor.reader(of: input, subject: settingsSubject(of: editor))!
                let owner = inputOwner(input, in: row).map { Choice.Identity(group: nil, id: $0) }
                let variant = inputVariant(input, in: row)
                scopes[input.id] = .init(effective: value(of: input, in: row), owner: owner, choices: resolvedInput(input, in: row)?.choices,
                    floor: variant?.minimum, ceiling: variant?.ceiling, enabled: variant?.inputEnabled,
                    issue: variant?.issue, omitted: variant?.omitted == true)
            }
        }
        return scopes
    }

    func retireEditorDrafts() {
        editorSettingsSubjects.removeAll()
        adjustedInputs.removeAll()
        reviewedAdjustments.removeAll()
        retainedChoiceValues.replace(with: [:])
        // Input revisions are monotonic across owner retirement. Resetting
        // one would alias a captured callback after the global epoch advances.
    }

    func retireChangedEditorScopes(_ previous: [String: EditorInputScope], excluding retiredEditors: Set<String> = []) {
        let now = editorInputScopes()
        for editor in workbench.editors where !retiredEditors.contains(editor.id) {
            for input in editor.inputs {
                guard let old = previous[input.id], let scope = now[input.id], old != scope else { continue }
                let ownerChanged = old.owner != scope.owner || old.enabled != scope.enabled || old.omitted != scope.omitted
                    || (old.issue == nil) != (scope.issue == nil)
                // The current choice may still be valid when an unrelated
                // option's label or availability changes. Keep its local pick;
                // action/edit revisions still advance for the changed input.
                if input.kind != .choice || ownerChanged || drafts[input.id].map({ scope.effective?.sameWireIdentity(as: .string($0)) != true }) == true {
                    drafts[input.id] = nil
                }
                adjustedInputs.remove(input.id)
                inputRevisions.advance(input.id)
                if input.kind == .choice && ownerChanged { choiceMenuRevisions.advance(input.id) }
                reviewedAdjustments.subtract(editor.rows.map(\.id))
                guard input.retainChoice, case .string(let prior) = old.effective else { continue }
                if retainedChoiceValues[input.preferenceKey] == nil { retainedChoiceValues[input.preferenceKey] = prior }
                let row = editor.reader(of: input, subject: settingsSubject(of: editor))!
                if let resolved = value(of: input, in: row), !resolved.sameWireIdentity(as: .string(prior)) {
                    adjustedInputs.insert(input.id)
                }
            }
        }
    }

    private func dropMissingChoices() {
        guard !drafts.isEmpty else { return }
        for row in declaredRows {
            for input in row.inputs where input.kind == .choice {
                guard let draft = drafts[input.id] else { continue }
                if !groupMarkers(input, in: row, matching: { $0.inputEnabled == false }).isEmpty
                    || !choices(input, in: row).contains(where: { $0.id.utf8.elementsEqual(draft.utf8) && $0.isEnabled }) {
                    drafts[input.id] = nil
                    inputRevisions.advance(input.id)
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
        let preEntryIDs = Set(workbench.sections.flatMap(\.groups).flatMap { group -> [String] in
            guard case .metrics(let metrics, _, _) = group else { return [] }
            return metrics.flatMap { metric in
                [metric.edit == nil ? nil : metric.id, metric.maximumEdit?.id, metric.lock?.id].compactMap { $0 }
            }
        })
        for (id, control) in controls {
            guard let grant = control.preEntry else { continue }
            guard preEntryIDs.contains(id), control.subject == nil, control.issue == nil,
                  control.inputEnabled != false else { throw fail("invalid pre-entry scope for \(id)") }
            switch grant.phase {
            case .awaitingOwner:
                guard control.binding == nil, control.value == nil, control.active != true else {
                    throw fail("unobserved pre-entry scope carries an owner or value for \(id)")
                }
            case .eligibleOwner:
                guard connected, control.binding?.isEmpty == false else {
                    throw fail("eligible pre-entry scope has no live binding for \(id)")
                }
            }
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
        func checkIDs(_ choices: [Choice], grouped: Bool, implicitGroup: Bool = false) throws {
            try checkSectionNames(choices)
            if choices.contains(where: { ($0.selected != nil || $0.inputEnabled != nil) && !implicitGroup && (!grouped || $0.group == nil) }) {
                throw fail("group choice markers without a dependent group")
            }
            for options in Dictionary(grouping: choices, by: \.id).values where options.count > 1 {
                // Reject ambiguous display keys even when their wire bytes differ.
                if !grouped || options.contains(where: { $0.group == nil }) || Set(options.map(\.group)).count != options.count {
                    throw fail("two choices with the same ID in \(choices.map(\.id))")
                }
            }
        }
        if let scene, scene.phase == .ready ? scene.owners?.isEmpty != false : scene.owners != nil {
            throw fail("a \(scene.phase.rawValue) scene with the wrong owners")
        }
        for (id, control) in controls {
            if let choices = control.choices { try checkIDs(choices, grouped: dependent.contains(id)) }
            // A single global reading cannot identify which group's choice
            // is acknowledged when the preceding picker changes. Grouped
            // plans use their per-group marker; ungrouped freezes and scoped
            // variant-level freezes retain their existing value semantics.
            if control.inputEnabled == false, dependent.contains(id), choices(id).contains(where: { $0.group != nil }) {
                throw fail("global freeze of grouped input \(id)")
            }
        }
        for (list, choices) in lists ?? [:] {
            let users = controls.filter { $0.value.list == list }.keys
            // A scoped variant supplies its own group even when its entries
            // have no explicit group. A flat direct consumer cannot do so.
            let scopedUsers = controls.filter { $0.value.variants?.values.contains(where: { $0.list == list }) == true }.keys
            try checkIDs(choices, grouped: !users.isEmpty && users.allSatisfy(dependent.contains),
                         implicitGroup: users.isEmpty && !scopedUsers.isEmpty && scopedUsers.allSatisfy(dependent.contains))
        }
        for row in workbench.rows {
            // Only the row's binding is sent, so an input's own would be lost without a word.
            for input in row.inputs where controls[input.id]?.binding != nil { throw fail("the input \(input.id) has a binding") }
        }
        func checkSectionNames(_ choices: [Choice]) throws {
            for item in choices {
                if let names = item.sectionNames,
                   item.section != nil || Set(names.keys) != ["en", "zh-CN"] || names.values.contains(where: { $0.isEmpty }) {
                    throw fail("invalid localized choice section")
                }
                if let names = item.menu, Set(names.keys) != ["en", "zh-CN"] || names.values.contains(where: { $0.isEmpty }) {
                    throw fail("invalid localized choice menu")
                }
            }
        }
        let scoped = Dictionary(uniqueKeysWithValues: workbench.editors.flatMap(\.inputs).map { ($0.id, $0) })
        let editorActions = Dictionary(uniqueKeysWithValues: workbench.editors.flatMap(\.rows).map { ($0.id, $0) })
        func allChoices(_ id: String) -> [Choice] {
            choices(id) + (controls[id]?.variants?.values.flatMap { variant in
                variant.choices ?? variant.list.flatMap { lists?[$0] } ?? []
            } ?? [])
        }
        // Variants and actions can share a large parent menu. Index its
        // exact wire IDs once per input for this report only.
        var idsByInput: [String: Set<Data>] = [:]
        func knownIDs(_ id: String) -> Set<Data> {
            if let ids = idsByInput[id] { return ids }
            let ids = Set(allChoices(id).map { Data($0.id.utf8) })
            idsByInput[id] = ids
            return ids
        }
        for (id, control) in controls {
            if let variants = control.variants {
                guard let input = scoped[id], let parent = input.dependsOn else { throw fail("unscoped variants for \(id)") }
                guard control.inputEnabled == nil else { throw fail("unscoped freeze for \(id)") }
                let known = knownIDs(parent)
                guard variants.keys.allSatisfy({ known.contains(Data($0.utf8)) }) else { throw fail("unknown variant owner for \(id)") }
                for (owner, variant) in variants {
                    if variant.omitted == true, !input.optional || variant.value != nil || variant.selected != nil || variant.choices != nil || variant.list != nil {
                        throw fail("invalid omitted input \(id)")
                    }
                    if let list = variant.list, lists?[list] == nil || variant.choices != nil { throw fail("invalid variant list for \(id)") }
                    let options = variant.choices ?? variant.list.flatMap { lists?[$0] } ?? []
                    if options.contains(where: { $0.group?.utf8.elementsEqual(owner.utf8) == false }) { throw fail("variant choice belongs to another owner") }
                    try checkIDs(options, grouped: false, implicitGroup: dependent.contains(id))
                    if variant.inputEnabled == false, options.contains(where: { $0.selected != nil || $0.inputEnabled != nil }) {
                        throw fail("conflicting freeze of scoped input \(id)")
                    }
                    if let minimum = variant.minimum, minimum.numberText == nil { throw fail("invalid variant floor for \(id)") }
                    if let ceiling = variant.ceiling, ceiling.numberText == nil { throw fail("invalid variant ceiling for \(id)") }
                    if case .number = input.kind, variant.choices != nil || variant.list != nil { throw fail("numeric variant has choices for \(id)") }
                }
            }
            if let input = scoped[id], input.dependsOn != nil, control.variants == nil,
               control.value != nil || control.selected != nil || control.choices != nil || control.list != nil {
                throw fail("dependent input \(id) has no scoped reading")
            }
            if control.choiceOrder != nil, scoped[id]?.retainChoice != true || scoped[id]?.dependsOn == nil {
                throw fail("choice order has no retained dependent input")
            }
            if let owner = control.selectionOwner {
                guard connected, !owner.isEmpty,
                      workbench.rows.contains(where: { $0.inputs.contains { $0.id == id && $0.retainsOwnerChoice } }),
                      choices(id).allSatisfy({ $0.group == nil }) else {
                    throw fail("invalid retained selection owner for \(id)")
                }
            }
            if let replacement = control.selectionReplacement {
                guard !replacement.previous.isEmpty, !choices(id).contains(where: { $0.id.utf8.elementsEqual(replacement.previous.utf8) }),
                      canRetainSelection(replacement.successor, inputID: id) else {
                    throw fail("invalid replacement selection for \(id)")
                }
            }
            if control.allowedSubjects != nil || control.subjectActions != nil {
                guard let subject = editorActions[id]?.subjectInput else { throw fail("unexpected subject permissions for \(id)") }
                let known = knownIDs(subject), allowed = control.allowedSubjects ?? []
                func reported(_ id: String) -> Bool { known.contains(Data(id.utf8)) }
                guard Set(allowed).count == allowed.count, allowed.allSatisfy(reported),
                      control.subjectActions?.keys.allSatisfy(reported) != false else {
                    throw fail("unknown action subject for \(id)")
                }
                if !allowed.isEmpty, control.binding?.isEmpty != false { throw fail("action \(id) is missing its owner binding") }
                for presentation in control.subjectActions?.values ?? [:].values {
                    if let names = presentation.buttonNames,
                       presentation.button != nil || Set(names.keys) != ["en", "zh-CN"] || names.values.contains(where: { $0.isEmpty }) {
                        throw fail("invalid localized action name")
                    }
                }
            }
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

    /// What a card or a list shows for a reading.
    var readingText: String? { numberText.map(TrainerJSONNumericInput.readingText) }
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

    /// What a card shows for a reported value, without the percent sign.
    func readingText(_ value: BackendValue) -> String? { reading(value).map { TrainerJSONNumericInput.readingText($0.text) } }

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
                throw TrainerPackRejection(reason: field.declaredRejection(error))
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
