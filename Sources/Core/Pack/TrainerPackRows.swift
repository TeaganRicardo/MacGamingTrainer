import SwiftUI

struct TrainerPackRow: View {
    let model: TrainerPackModel
    let row: GamePackWorkbench.Row
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @Environment(\.trainerTheme) private var theme

    var body: some View {
        let title = localization.string(row.title)
        let reason = model.unavailableReason(row).map { localization.string($0) }
        let help = row.help.map { localization.string($0) } ?? ""
        let tint = reason == nil ? theme.accent : theme.inactive
        let generation = model.controlGeneration(row.id)
        switch row.kind {
        case .toggle:
            if let multiplier = row.multiplier {
                TrainerPackMultiplierRow(model: model, row: row, multiplier: multiplier, helpText: help)
                    .id(model.controlGeneration(multiplier.id))
            } else if let options = row.options {
                TrainerPackOptionToggleRow(model: model, row: row, options: options)
            } else {
                TrainerFeatureToggleRow(
                    title: title, icon: .declared(row.icon),
                    state: model.togglePresentation(row).trainerControlState(using: theme, localization: localization),
                    helpText: help, shortcutText: model.shortcutText(row.id), toggleID: row.id
                ) { model.toggle(row, generation: generation) }
            }
        case .select:
            TrainerLabeledControlRow(title: title, icon: .declared(row.icon), tint: tint, emphasized: false, helpText: reason ?? help) {
                TrainerPackBoundPicker(model: model, row: row, role: .rowValue).equatable()
            }
        case .percent(let percent):
            TrainerPackPercentRow(model: model, row: row, percent: percent, reason: reason, generation: generation)
                .id(generation)
                .environment(\.trainerDraftGeneration, generation)
        case .action(_, let inputs):
            let intent = model.actionIntent(row)
            let hint = reason ?? help
            if inputs.count == 2 && inputs.allSatisfy({ $0.kind == .choice }) {
                TrainerDualPickerActionRow(title: title, icon: .declared(row.icon), tint: tint, emphasized: intent.latched, helpText: hint) {
                    TrainerPackInput(model: model, row: row, input: inputs[0], role: .layoutAllocated)
                } secondPicker: {
                    TrainerPackInput(model: model, row: row, input: inputs[1], role: .layoutAllocated)
                } shortcut: {
                    TrainerShortcutBadgeSlot(text: model.shortcutText(row.id), actionID: row.id)
                } action: {
                    action(intent, enabled: reason == nil, hint: hint)
                }
            } else {
                TrainerLabeledControlRow(title: title, icon: .declared(row.icon), tint: tint, emphasized: intent.latched, helpText: hint,
                                         layout: inputs.first?.kind == .choice ? .pickerAction : .natural) {
                    if inputs.isEmpty, let subject = model.reportedControl(row.id)?.subject {
                        Text(localization.label(of: subject).plainText)
                            .foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail).layoutPriority(-1)
                            .accessibilityIdentifier("trainer.subject.\(row.id)")
                    }
                    // The row's layout sizes a leading picker.
                    ForEach(inputs) { TrainerPackInput(model: model, row: row, input: $0, role: $0 == inputs.first ? .layoutAllocated : .rowAction) }
                    TrainerShortcutBadgeSlot(text: model.shortcutText(row.id), actionID: row.id)
                    action(intent, enabled: reason == nil, hint: hint)
                }
            }
        case .speed: EmptyView() // In a card of its own.
        }
    }

    private func action(_ intent: TrainerPackModel.ActionIntent, enabled: Bool, hint: String) -> some View {
        let generation = model.controlGeneration(row.id)
        return TrainerSecondaryActionButton(title: localization.string(intent.button), enabled: enabled, latched: intent.latched,
                                            subduedLatched: true, helpText: hint, role: intent.role) {
            if row.confirmation == nil { model.perform(row, intent: intent, generation: generation) }
            else { model.askAction(row, intent: intent, generation: generation) }
        }
        .accessibilityIdentifier("trainer.action.\(row.id)")
        .modifier(TrainerPackActionQuestion(model: model, row: row))
    }
}

/// The question of an action that declares one.
private struct TrainerPackActionQuestion: ViewModifier {
    let model: TrainerPackModel
    let row: GamePackWorkbench.Row
    @EnvironmentObject private var localization: TrainerLocalizationStore

    func body(content: Content) -> some View {
        let question = model.actionQuestion(for: row)
        content
            // Both buttons explicitly resolve the question they were rendered for;
            // SwiftUI may dismiss the native sheet before its button callback.
            .alert(row.confirmation.map { localization.string($0.title) } ?? "",
                   isPresented: .constant(question != nil), presenting: question) { asked in
                Button(localization.string(asked.intent.button), role: asked.intent.role) {
                    model.answerActionQuestion(asked.id, approved: true)
                }
                Button(localization.string("host.cancel"), role: .cancel) { model.answerActionQuestion(asked.id, approved: false) }
            } message: { _ in
                Text(row.confirmation.map { localization.string($0.message) } ?? "")
            }
            .onReceive(model.services.$targetObservation) { latest in
                if let question, question.target != latest { model.cancelActionQuestion(question.id) }
            }
            .onDisappear { if let question { model.cancelActionQuestion(question.id) } }
    }
}

extension TrainerPackModel.ActionIntent {
    var role: ButtonRole? { destructive ? .destructive : nil }
}

/// Options the Worker listed, by the game's own names.
struct TrainerPackPicker: View {
    let title: String
    let choices: @MainActor () -> [WorkbenchState.Choice]
    let sorted: Bool
    private let selected: @MainActor () -> BackendValue?
    /// What the closed control shows. SwiftUI compares text that a closure
    /// captured by canonical equivalence; a choice compares its exact bytes.
    private let current: WorkbenchState.Choice?
    private let hasChoices: Bool
    let identifier: String
    let owner: AnyHashable
    let empty: String
    /// Shown on the closed control when no option brings its own description.
    let reason: String?
    private let ownerGroup: Data?
    let onIdentity: ((WorkbenchState.Choice.Identity) -> Void)?
    let onSelect: (String) -> Void
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @State private var menuCache = MenuCache()

    init(title: String, choices: @autoclosure @escaping @MainActor () -> [WorkbenchState.Choice], sorted: Bool,
         selected: @autoclosure @escaping @MainActor () -> BackendValue?, identifier: String,
         owner: AnyHashable, empty: String = "—", reason: String? = nil, ownerGroup: String? = nil,
         current: WorkbenchState.Choice?, hasChoices: Bool,
         onIdentity: ((WorkbenchState.Choice.Identity) -> Void)? = nil, onSelect: @escaping (String) -> Void) {
        self.title = title
        self.choices = choices
        self.selected = selected
        self.current = current
        self.hasChoices = hasChoices
        self.sorted = sorted
        self.identifier = identifier
        self.owner = owner
        self.empty = empty
        self.reason = reason
        self.onIdentity = onIdentity
        self.onSelect = onSelect
        // SwiftUI must also notice replacement by a canonically equivalent
        // string when every other property on the picker stays the same.
        self.ownerGroup = ownerGroup.map { Data($0.utf8) }
    }

    /// A Worker-supplied list can contain hundreds of localized names. Keep
    /// its last projection while the picker is mounted. Resolve string-table
    /// tokens afresh, since their owning module can be replaced independently.
    private final class MenuCache {
        private struct Key: Equatable {
            let language: TrainerPresentationLanguage
            let sorted: Bool
            let ownerGroup: Data?
            // Choice equality compares both group and ID byte-for-byte,
            // including the group lengths used to form menu-local IDs.
            let choices: [WorkbenchState.Choice]
        }
        private var last: (key: Key, selected: Data?, menu: [TrainerPopupMenuEntry])?
        private struct SortKey: Equatable {
            let name: String
            let id: String
        }
        private struct SortOrder {
            let language: TrainerPresentationLanguage
            let keys: [SortKey]
            let indices: [Int]

            /// Search removes choices without changing the source order.
            /// Reuse the same sort for refinements and clearing the query.
            func indices(for next: [SortKey]) -> [Int]? {
                if next.count == keys.count { return next == keys ? indices : nil }
                guard !next.isEmpty, next.count < keys.count else { return nil }
                var positions = Array<Int?>(repeating: nil, count: keys.count)
                var cursor = 0
                for i in keys.indices where keys[i] == next[cursor] {
                    positions[i] = cursor
                    cursor += 1
                    if cursor == next.count { return indices.compactMap { positions[$0] } }
                }
                return nil
            }
        }
        private var orders: [SortOrder] = []

        @MainActor
        func projection(_ picker: TrainerPackPicker) -> [TrainerPopupMenuEntry] {
            let choices = picker.choices()
            let choice = choices.named(by: picker.selected(), in: picker.ownerGroup)
            let key = Key(language: picker.localization.language, sorted: picker.sorted, ownerGroup: picker.ownerGroup, choices: choices)
            let selected = choice.map { Data(picker.menuID($0).utf8) }
            if var last, key == last.key {
                if last.selected != selected {
                    last.selected = selected
                    last.menu = Self.select(selected, in: last.menu)
                    self.last = last
                }
                return last.menu
            }
            // Each heading sorts independently. Check the previous order at
            // the same position and drop any sections that disappeared.
            let previous = orders
            var current: [SortOrder] = []
            let result = picker.entries(choices, selected: selected) { choices in
                let index = current.count
                let (order, indices) = Self.order(choices, using: picker.localization,
                                                  reusing: index < previous.count ? previous[index] : nil)
                current.append(order)
                return indices.map { choices[$0] }
            }
            orders = current
            let literal = choices.allSatisfy {
                $0.title == nil && $0.section == nil && $0.detail?.isEmpty != false && $0.warnings?.isEmpty != false
            }
            last = literal ? (key, selected, result) : nil
            return result
        }

        /// A new selection can reuse literal labels, grouping and sort order.
        private static func select(_ selected: Data?, in entries: [TrainerPopupMenuEntry]) -> [TrainerPopupMenuEntry] {
            entries.map { entry in
                switch entry {
                case let .item(id, label, enabled, checked, help) where checked != (Data(id.utf8) == selected):
                    .item(id: id, label: label, enabled: enabled, selected: Data(id.utf8) == selected, toolTip: help)
                case let .submenu(label, enabled, children):
                    .submenu(label: label, enabled: enabled, entries: select(selected, in: children))
                default: entry
                }
            }
        }

        /// Changing a detail or warning still uses fresh options.
        /// Only their order depends on the localized name and ID sequence.
        @MainActor
        private static func order(_ choices: [WorkbenchState.Choice], using strings: TrainerLocalizationStore,
                                  reusing order: SortOrder?) -> (SortOrder, [Int]) {
            let keys = choices.map { SortKey(name: strings.name(of: $0), id: $0.id) }
            if let order, order.language == strings.language, let indices = order.indices(for: keys) {
                return (order, indices)
            }
            let locale = Locale(identifier: strings.language.rawValue)
            let indices = keys.indices.sorted { lhs, rhs in
                let result = keys[lhs].name.compare(keys[rhs].name, options: [.caseInsensitive, .numeric], locale: locale)
                return result == .orderedSame ? keys[lhs].id < keys[rhs].id : result == .orderedAscending
            }
            return (SortOrder(language: strings.language, keys: keys, indices: indices), indices)
        }
    }

    private struct MenuIdentity: Hashable {
        let owner: AnyHashable
        let ownerGroup: Data?
    }

    var body: some View {
        let description = current?.help?[localization.language.rawValue] ?? ""
        TrainerNestedPopupButton(
            title: current.map { localization.label(of: $0) } ?? TrainerPopupLabel(primary: hasChoices ? localization.localized("host.workbench.choose") : empty),
            entries: menuCache.projection(self),
            menuTitle: title, accessibilityIdentifier: identifier, toolTip: description.isEmpty ? reason : description,
            selectionIdentity: MenuIdentity(owner: owner, ownerGroup: ownerGroup),
            onSelect: { id in
                // AppKit can retain a canonically equivalent string. Dispatch
                // the Worker's current bytes and keep grouped keys menu-local.
                let offered = choices()
                guard let choice = offered.first(where: { menuID($0).utf8.elementsEqual(id.utf8) }), choice.isEnabled else { return }
                if let onIdentity { onIdentity(choice.identity) }
                // Without its group, an ID that occurs twice is ambiguous.
                else if Set(offered.map(\.id)).count == offered.count { onSelect(choice.id) }
            }
        )
    }

    /// A menu-local key, never a native command parameter. A choice outside the owner's group also says
    /// which group it is in, so an open menu can't take another group's choice for the one it shows.
    private func menuID(_ choice: WorkbenchState.Choice) -> String {
        let owned = choice.group.map { group in ownerGroup?.elementsEqual(group.utf8) == true } ?? (ownerGroup == nil)
        if owned, !choice.id.contains(Self.groupMark) { return choice.id }
        return choice.id + Self.groupMark + (choice.group ?? "") + Self.groupMark + (choice.group.map { String($0.utf8.count) } ?? "")
    }

    private static let groupMark = "\u{1F}"

    private typealias SortChoices = ([WorkbenchState.Choice]) -> [WorkbenchState.Choice]

    /// A submenu stands where the Worker lists its first choice.
    private func entries(_ choices: [WorkbenchState.Choice], selected: Data?, sort: SortChoices) -> [TrainerPopupMenuEntry] {
        var menus: [(names: [String: String]?, choices: [WorkbenchState.Choice])] = []
        var namedMenus: [[String: String]: Int] = [:]
        for choice in choices {
            // Only adjacent top-level runs merge. Named submenus collect
            // subsequent options even when another menu came between them.
            let existing: Int?
            if let names = choice.menu { existing = namedMenus[names] }
            else { existing = menus.indices.last.flatMap { menus[$0].names == nil ? $0 : nil } }
            if let index = existing {
                menus[index].choices.append(choice)
            } else {
                if let names = choice.menu { namedMenus[names] = menus.count }
                menus.append((choice.menu, [choice]))
            }
        }
        return menus.flatMap { names, choices -> [TrainerPopupMenuEntry] in
            let items = items(choices, selected: selected, sort: sort)
            // It opens also when every choice is refused, because each one says why.
            return names?[localization.language.rawValue].map { [.submenu(label: .init(primary: $0), enabled: true, entries: items)] } ?? items
        }
    }

    /// Headings in the order in which the Worker first uses them.
    private func items(_ choices: [WorkbenchState.Choice], selected: Data?,
                       sort: SortChoices) -> [TrainerPopupMenuEntry] {
        struct Heading: Hashable {
            let key: String?
            let arguments: [String]?
            let names: [String: String]?
        }
        var indices: [Heading: Int] = [:]
        var sections: [(heading: WorkbenchState.Text?, names: [String: String]?, choices: [WorkbenchState.Choice])] = []
        for choice in choices {
            let heading = Heading(key: choice.section?.key, arguments: choice.section?.arguments, names: choice.sectionNames)
            if let index = indices[heading] {
                sections[index].choices.append(choice)
            } else {
                indices[heading] = sections.count
                sections.append((choice.section, choice.sectionNames, [choice]))
            }
        }
        return sections.flatMap { heading, names, choices in
            ((names?[localization.language.rawValue] ?? heading.map { localization.string($0.token) }).map { [.sectionHeader($0)] } ?? [])
                + (sorted && choices.count > 1 ? sort(choices) : choices).map {
                    .item(id: menuID($0), label: localization.label(of: $0, inMenu: true), enabled: $0.isEnabled, selected: Data(menuID($0).utf8) == selected,
                          toolTip: $0.help?[localization.language.rawValue])
                }
        }
    }
}

/// Stable declaration/owner inputs let SwiftUI skip this child when its
/// enclosing action row is recomputed for some other piece of the receipt.
private struct TrainerPackBoundPicker: View, Equatable {
    let model: TrainerPackModel
    let row: GamePackWorkbench.Row
    let input: GamePackWorkbench.Input?
    let role: TrainerPickerWidthRole
    let empty: String
    let placeholderOnly: Bool
    @EnvironmentObject private var localization: TrainerLocalizationStore

    init(model: TrainerPackModel, row: GamePackWorkbench.Row, input: GamePackWorkbench.Input? = nil,
         role: TrainerPickerWidthRole, empty: String = "—", placeholderOnly: Bool = false) {
        self.model = model
        self.row = row
        self.input = input
        self.role = role
        self.empty = empty
        self.placeholderOnly = placeholderOnly
    }

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.model === rhs.model && lhs.row == rhs.row && lhs.input == rhs.input
            && lhs.role == rhs.role && lhs.empty == rhs.empty && lhs.placeholderOnly == rhs.placeholderOnly
    }

    var body: some View {
        let snapshot = model.pickerReadout(row, input: input).value
        let owner = snapshot.owner
        let current = placeholderOnly
            ? TrainerPackPickerReadout.Value(owner: owner, choice: nil, hasChoices: false, canChoose: false, reason: snapshot.reason)
            : snapshot
        let identifier = input.map { "trainer.input." + $0.id } ?? "trainer.select." + row.id
        TrainerPackPicker(title: localization.string(input?.title ?? row.title),
                          choices: !placeholderOnly && model.pickerOwner(row, input: input) == owner
                              ? model.pickerChoices(row, input: input) : [],
                          sorted: input?.sorted ?? row.sorted,
                          selected: placeholderOnly ? nil : model.pickerSelected(row, input: input),
                          identifier: identifier, owner: owner, empty: empty,
                          reason: current.reason.map { localization.string($0) },
                          ownerGroup: owner.group.flatMap { String(data: $0, encoding: .utf8) },
                          current: current.choice, hasChoices: current.hasChoices,
                          onIdentity: { identity in
                              model.pickMenuChoice(identity, row: row, input: input, owner: owner)
                          }) { _ in }
            .trainerPicker(role, state: current.canChoose ? .interactive : .unavailable)
    }
}

extension TrainerLocalizationStore {
    /// Outside its menu a choice also says which submenu it comes from.
    func label(of choice: WorkbenchState.Choice, inMenu: Bool = false) -> TrainerPopupLabel {
        let name = name(of: choice), menu = inMenu ? nil : choice.menu?[language.rawValue]
        return TrainerPopupLabel(primary: menu ?? name,
                                 metadata: (menu == nil ? [] : [name]) + (choice.detailNames?[language.rawValue] ?? [])
                                     + (choice.detail ?? []).map { string($0.token) },
                                 warnings: (choice.warnings ?? []).map { string($0.token) }, multiplicity: choice.count)
    }

    /// Never a name in another language.
    func name(of choice: WorkbenchState.Choice) -> String {
        choice.names?[language.rawValue] ?? choice.title.map { string($0.token) } ?? choice.id
    }
}

/// Setting an input sends nothing, so it stays usable while its action is not.
private struct TrainerPackInput: View {
    let model: TrainerPackModel
    let row: GamePackWorkbench.Row
    let input: GamePackWorkbench.Input
    let role: TrainerPickerWidthRole
    var placeholderOnly = false
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @Environment(\.trainerTheme) private var theme

    var body: some View {
        let identifier = "trainer.input.\(input.id)"
        switch input.kind {
        case .choice:
            TrainerPackBoundPicker(model: model, row: row, input: input, role: role,
                                   placeholderOnly: placeholderOnly).equatable()
        case .number(let count):
            let title = localization.string(input.title)
            let generation = model.inputGeneration(input, in: row)
            let start = placeholderOnly ? "" : model.startText(input, in: row)
            TrainerNumberField(
                numeric: .count(basis: "declared by the pack"),
                text: Binding(get: { placeholderOnly ? "" : model.drafts[input.id] ?? start }, set: {
                    model.type($0, for: input, in: row, generation: generation)
                }),
                placeholder: "—", accessibilityIdentifier: identifier, accessibilityLabel: title, width: theme.inlineFieldWidth, enabled: !placeholderOnly && model.canEdit(input, in: row),
                onCommit: { edit in
                    guard edit.changed else { return edit.text }
                    guard generation == model.inputGeneration(input, in: row) else { return model.startText(input, in: row) }
                    let control = model.resolvedInput(input, in: row)
                    guard let value = try? count.parse(edit.text, floor: control?.minimum, ceiling: control?.ceiling) else {
                        let reason = count.rejection(floor: control?.minimum, ceiling: control?.ceiling)
                        return edit.rejected(reason, localization: localization, restoring: model.startText(input, in: row))
                    }
                    return TrainerJSONNumericInput.plainNumberText(value)
                }
            )
            .environment(\.trainerDraftGeneration, generation) // Ends an edit that was meant for another item.
            .help(title)
            .environment(\.trainerUnavailableFieldHelp, model.unavailableReason(row).map { localization.string($0) })
        }
    }
}

/// Draws the lines its pack declares. What a line holds decides its shape, so
/// Core needs to know neither the game nor the operation.
struct TrainerPackChoiceEditor: View {
    private typealias Row = GamePackWorkbench.Row
    private typealias Input = GamePackWorkbench.Input
    private typealias Part = GamePackWorkbench.ChoiceEditor.Part

    let model: TrainerPackModel
    let editor: GamePackWorkbench.ChoiceEditor
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @Environment(\.trainerTheme) private var theme

    var body: some View {
        let selectors = selectionInputs
        let selected = editor.rows.filter { model.selectedSubject($0) != nil }
        let lines = editor.lineParts(for: model.settingsSubject(of: editor)).enumerated().map {
            if let subject = model.settingsSubject(of: editor),
               $0.element.allSatisfy({ part in
                   if case .input(let input, let reader, let actions) = part {
                       return actions.isEmpty && !selectors.contains(input.id) && reader.subjectInput != subject
                   }
                   return false
               }) { return [Part]() }
            return $0.offset == 0 || isReachable($0.element, selectors: selectors, selected: selected) ? shown($0.element) : []
        }
        TrainerAcquisitionPanel(
            title: localization.string(editor.title), icon: .declared(editor.icon), search: search,
            searchPlaceholder: localization.localized("host.workbench.searchChoices"), clearLabel: localization.localized("host.search.clear")
        ) {
            if let subject = model.settingsSubject(of: editor) {
                ForEach(editor.headerParts(for: subject)) { part in
                    if case .input(let input, let reader, _) = part {
                        adjustment(input, reader: reader, actions: [],
                                   placeholderOnly: reader.subjectInput != subject || model.inputOmitted(input, in: reader))
                            .id(reader.id)
                    }
                }
            } else {
                ForEach(shown(editor.headerParts), content: setting)
            }
        } rows: {
            VStack(alignment: .leading, spacing: editor.layout.settingsSubject == nil ? theme.compactControlSpacing : theme.sectionSpacing) {
                ForEach(lines.indices, id: \.self) { line(lines[$0]) }
            }
        }
    }

    private var search: Binding<String>? {
        guard let id = editor.searchInput, let input = editor.inputs.first(where: { $0.id == id }) else { return nil }
        return Binding(get: { model.searches[id]?.text ?? "" }, set: { model.search($0, for: input, names: localization) })
    }

    /// An omitted input takes the actions that edit only it along.
    private func shown(_ parts: [Part]) -> [Part] {
        parts.compactMap { part -> Part? in
            switch part {
            case .input(let input, let reader, let actions):
                return model.inputOmitted(input, in: reader) ? nil
                    : .input(input, reader: reader, actions: actions.filter { isShown($0) })
            case .action(let row):
                return isShown(row) ? part : nil
            }
        }
    }

    /// Subjects, search choices and their owners must be reachable before a
    /// subject is picked, regardless of which lines the pack declares.
    private var selectionInputs: Set<String> {
        var selectors = Set(editor.actions.map(\.subject))
        if let search = editor.searchInput { selectors.insert(search) }
        // Dependencies precede their input. A grouped choice can also use the
        // preceding choice in a reading action (TrainerPackInputs.groupedChoices).
        let rows = editor.rows
        for input in editor.inputs.reversed() where selectors.contains(input.id) {
            if let parent = input.dependsOn {
                selectors.insert(parent)
            } else {
                for row in rows where row.inputs.contains(input) {
                    if let parent = row.inputs.prefix(while: { $0 != input }).last(where: { $0.kind == .choice }) {
                        selectors.insert(parent.id)
                    }
                }
            }
        }
        return selectors
    }

    /// Other lines contain adjustments and actions for a picked subject.
    /// A shared input can belong to more than its first reading action.
    private func isReachable(_ parts: [Part], selectors: Set<String>, selected: [Row]) -> Bool {
        parts.contains { part in
            switch part {
            case .input(let input, _, _): selectors.contains(input.id) || selected.contains { $0.inputs.contains(input) }
            case .action(let row): selected.contains { $0.id == row.id }
            }
        }
    }

    private func isShown(_ row: Row) -> Bool { model.selectedSubjectAction(row)?.hidden != true }

    /// Two choices, then only actions.
    private func isChoicePair(_ parts: [Part]) -> Bool {
        let choices = parts.prefix(while: { part in
            if case .input(let input, _, let actions) = part { input.kind == .choice && actions.isEmpty } else { false }
        })
        return choices.count == 2 && parts.dropFirst(2).allSatisfy { if case .action = $0 { true } else { false } }
    }

    private var pairedCaptions: [Input] {
        editor.lineParts.filter(isChoicePair).flatMap { line in
            line.compactMap { if case .input(let input, _, _) = $0 { input } else { nil } }
        }
    }

    /// An input beside the title. The searched one needs no caption: the title names it.
    @ViewBuilder
    private func setting(_ part: Part) -> some View {
        if case .input(let input, let reader, _) = part {
            if input.id == editor.searchInput {
                TrainerPackInput(model: model, row: reader, input: input, role: .expanding)
                    .trainerControlTarget(input.id)
            } else {
                adjustment(input, reader: reader, actions: [])
            }
        }
    }

    @ViewBuilder
    private func line(_ parts: [Part]) -> some View {
        if isChoicePair(parts) {
            TrainerDualInlinePickerLayout(minimumPickerWidth: 144, maximumPickerWidth: theme.pickerActionMaxWidth,
                                          minimumShortcutWidth: 0, minimumActionWidth: theme.compactActionWidth) {
                // The layout measures each caption, picker and button itself.
                ForEach(parts) { part in
                    switch part {
                    case .input(let input, let reader, _):
                        if editor.layout.settingsSubject != nil {
                            ZStack(alignment: .leading) {
                                ForEach(pairedCaptions) { caption($0).hidden() }
                                caption(input)
                            }.fixedSize(horizontal: true, vertical: false)
                        } else { caption(input) }
                        TrainerPackInput(model: model, row: reader, input: input, role: .layoutAllocated)
                            .trainerControlTarget(input.id)
                    case .action(let row): button(row, width: .compactRow)
                    }
                }
            }
        } else if !parts.isEmpty {
            // Beside inputs a button keeps the managed rows' column. Alone it has room for its whole title.
            let width: TrainerActionWidthRole = parts.contains { if case .input = $0 { true } else { false } } ? .managedRow : .automatic
            TrainerInlineWrapLayout(pinsFirst: false) {
                ForEach(parts) { part in
                    switch part {
                    case .input(let input, let reader, let actions): adjustment(input, reader: reader, actions: actions)
                    case .action(let row): button(row, width: width).fixedSize(horizontal: true, vertical: false)
                    }
                }
            }
        }
    }

    /// With its own action an input takes the managed rows' column, or more for a long caption.
    private func adjustment(_ input: Input, reader: Row, actions: [Row], placeholderOnly: Bool = false) -> some View {
        let column = input.kind == .choice
            ? TrainerManagedRowLayout.pickerAdjustmentWidth(compactActionWidth: theme.compactActionWidth, pickerWidth: theme.pickerCompactWidth)
            : TrainerManagedRowLayout.numericAdjustmentWidth(compactActionWidth: theme.compactActionWidth, fieldWidth: theme.inlineFieldWidth)
        return HStack(spacing: TrainerTheme.inlinePairSpacing) {
            caption(input)
            TrainerPackInput(model: model, row: reader, input: input, role: .compactValue, placeholderOnly: placeholderOnly)
                .trainerControlTarget(input.id, active: !placeholderOnly)
            ForEach(actions) { button($0, width: .compactRow) }
        }
        .frame(minWidth: actions.isEmpty ? 0 : column, alignment: .trailing)
        .fixedSize(horizontal: true, vertical: false)
    }

    private func caption(_ input: Input) -> some View {
        Text(localization.string(input.title)).font(.caption).foregroundStyle(.secondary)
            .fixedSize(horizontal: true, vertical: false)
    }

    private func button(_ row: Row, width: TrainerActionWidthRole) -> some View {
        let intent = model.actionIntent(row)
        let generation = model.controlGeneration(row.id)
        let issue = model.unavailableReason(row)
        return TrainerSecondaryActionButton(
            title: intent.buttonNames?[localization.language.rawValue] ?? localization.string(intent.button), enabled: issue == nil,
            latched: intent.latched, subduedLatched: true, widthRole: width,
            helpText: issue.map { localization.string($0) } ?? row.help.map { localization.string($0) } ?? "",
            role: intent.role
        ) {
            if row.confirmation == nil { model.perform(row, intent: intent, generation: generation, keepingInputs: true) }
            else { model.askAction(row, intent: intent, generation: generation, keepingInputs: true) }
        }
        .accessibilityIdentifier("trainer.action." + row.id)
        .modifier(TrainerPackActionQuestion(model: model, row: row))
        .trainerControlTarget(row.id)
    }
}

private struct TrainerPackPercentRow: View {
    let model: TrainerPackModel
    let row: GamePackWorkbench.Row
    let percent: GamePackWorkbench.Percent
    let reason: String?
    let generation: UInt64
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @Environment(\.trainerGamePageVisibility) private var visibility
    @State private var draft: String?
    @State private var editing = false
    @State private var editingActionGeneration: UInt64?
    @State private var handledPair = false

    var body: some View {
        let value = model.reading(row.id)
        let paired = row.pairedAction
        let actionGeneration = paired.map { model.controlGeneration($0.id) }
        let actionIssue = paired.flatMap(model.pairedIssue)
        let newest = model.newestNumeric(row.id)
        let hasOverride = newest.map { $0 != .null && (percent.reset == nil || $0.number != percent.reset) } ?? false
        TrainerPercentageSettingRow(
            title: localization.string(row.title), identifier: "trainer.percent.\(row.id)", icon: .declared(row.icon),
            input: Binding(get: { draft ?? reading }, set: { draft = $0 }),
            hasOverride: hasOverride, enabled: reason == nil,
            nativeLabel: value == nil && model.reportedControl(row.id)?.value != .null ? "—" : localization.localized("host.percent.native"),
            resetLabel: localization.localized("host.control.reset"),
            probabilityHelp: reason ?? row.help.map { localization.string($0) } ?? "",
            onEditingChanged: { active in
                editing = active
                editingActionGeneration = active ? actionGeneration : nil
            },
            onCommit: { edit in
                guard !edit.changed || generation == model.controlGeneration(row.id) else { return reading }
                @MainActor func submit(_ value: BackendValue) {
                    if edit.followsPairedAction, let actionGeneration {
                        handledPair = true
                        model.commitPairedProbability(row, value: value, generation: generation,
                                                      actionGeneration: actionGeneration, page: visibility)
                    } else if value == .null {
                        model.resetNative(row, generation: generation)
                    } else if let number = value.number {
                        model.set(row, to: number, generation: generation)
                    }
                }
                if percent.resetsToNative && edit.changed && edit.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    submit(.null); return reading
                }
                return edit.finished(showing: reading, localization: localization, parse: percent.parse) {
                    submit(BackendValue(number: $0))
                }
            },
            onReset: {
                draft = nil
                if percent.resetsToNative { model.resetNative(row, generation: generation) }
                else if let reset = percent.reset { model.set(row, to: reset, generation: generation) }
            },
            actionLabel: paired.map { localization.string($0.button) },
            actionShortcutText: paired.flatMap { model.shortcutText($0.id) },
            actionShortcutID: paired?.id,
            actionHelp: actionIssue.map { localization.string($0) } ?? paired?.help.map { localization.string($0) } ?? "",
            actionEnabled: paired != nil && actionIssue == nil,
            onAction: paired.map { action in {
                if handledPair { handledPair = false; return }
                if let actionGeneration { model.performPaired(action, generation: actionGeneration) }
            } },
            actionEditIsCurrent: paired.map { _ in {
                generation == model.controlGeneration(row.id) && editingActionGeneration == actionGeneration
            } }
        )
        .onChange(of: value) { if !editing { draft = nil } }
    }
    private var reading: String {
        if let reset = percent.reset, model.number(row.id) == reset { return "" }
        return model.percentage(row)?.text ?? ""
    }
}

/// The compact option row of the boon-rarity panels.
private struct TrainerPackOptionToggleRow: View {
    let model: TrainerPackModel
    let row: GamePackWorkbench.Row
    let options: [GamePackWorkbench.Row]
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @Environment(\.trainerTheme) private var theme
    @Environment(\.trainerWorkbenchCompact) private var compact

    private func checkbox(_ option: GamePackWorkbench.Row) -> some View {
        let generation = model.controlGeneration(option.id)
        let state = model.togglePresentation(option).trainerControlState(using: theme, localization: localization)
        return TrainerCheckboxControl(title: localization.string(option.title), isOn: state.isOn,
                                      enabled: state.isInteractive) { _ in
            model.toggle(option, generation: generation)
        }
        .help(state.helpText.isEmpty ? option.help.map { localization.string($0) } ?? "" : state.helpText)
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityIdentifier("trainer.option.\(option.id)")
    }

    var body: some View {
        let title = localization.string(row.title)
        let state = model.togglePresentation(row).trainerControlState(using: theme, localization: localization)
        let toggles = Array(options.dropLast())
        let picker = options.last!
        let generation = model.controlGeneration(row.id)
        let help = row.help.map { localization.string($0) } ?? ""
        // One set of children, including the AppKit picker, survives a width
        // change. The layout places the options below the title when compact.
        TrainerRow(opacity: state.opacity) {
            TrainerInlineWrapLayout(pinsFirst: true, wrapsTitle: true, lowerLine: compact ? 1..<(1 + toggles.count) : nil,
                                    spacing: theme.rowContentSpacing) {
                TrainerIconLabel(title: title, icon: .declared(row.icon), tint: state.indicatorColor, emphasized: state.isOn)
                    .help(help)
                ForEach(toggles, content: checkbox)
                TrainerPackBoundPicker(model: model, row: picker, role: .compactValue).equatable()
                TrainerShortcutBadgeSlot(text: model.shortcutText(row.id), actionID: row.id)
                TrainerToggleControl(title: title, isOn: state.isOn, enabled: state.isInteractive,
                                     helpText: state.helpText, tint: state.indicatorColor, identifier: "trainer.toggle.\(row.id)") {
                    model.toggle(row, generation: generation)
                }
            }
            .padding(.vertical, compact ? theme.inlineRowVerticalPadding : 0)
        }
    }
}

private struct TrainerPackMultiplierRow: View {
    let model: TrainerPackModel
    let row: GamePackWorkbench.Row
    let multiplier: GamePackWorkbench.Multiplier
    let helpText: String
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @Environment(\.trainerTheme) private var theme
    @State private var draft: String?
    @State private var editing = false

    var body: some View {
        let toggle = model.togglePresentation(row).trainerControlState(using: theme, localization: localization)
        let issue = model.multiplierIssue(multiplier)
        let reading = model.reading(multiplier.id)
        let text = reading.flatMap(multiplier.percent.field.reading)?.text ?? ""
        let generation = model.controlGeneration(multiplier.id), owner = model.controlGeneration(row.id)
        let state = TrainerFeatureControlState(isOn: toggle.isOn, isInteractive: toggle.isInteractive,
                                               canEditValue: issue == nil, opacity: toggle.opacity,
                                               indicatorColor: toggle.indicatorColor, helpText: toggle.helpText, isWarning: toggle.isWarning)
        TrainerFeatureMultiplierRow(title: localization.string(row.title), icon: .declared(row.icon), state: state,
            helpText: helpText, text: Binding(get: { draft ?? text }, set: { draft = $0 }),
            valueID: multiplier.id, valueAccessibilityLabel: multiplier.title.map { localization.string($0) }, toggleID: row.id,
            percentPreset: multiplier.percent.field.editable(multiplier.preset),
            reset: multiplier.resetTitle.flatMap { label in multiplier.percent.reset.map { reset in
                (localization.string(label, arguments: [localization.string(row.title)]), !editing && model.newestNumeric(multiplier.id)?.number != reset, {
                    model.setMultiplier(multiplier, to: reset, title: row.title, generation: generation)
                    draft = nil
                })
            } }, onCommit: { input in
                guard generation == model.controlGeneration(multiplier.id) else { return text }
                return input.finished(showing: text, localization: localization, parse: multiplier.percent.parse) {
                    model.setMultiplier(multiplier, to: $0, title: row.title, generation: generation)
                }
            }, onEditingChanged: { editing = $0 }, shortcutText: model.shortcutText(row.id)) {
                model.toggle(row, generation: owner)
            }
            .environment(\.trainerDraftGeneration, generation)
            .environment(\.trainerUnavailableFieldHelp, issue.map { localization.string($0) })
            .onChange(of: reading) { if !editing { draft = nil } }
    }
}

struct TrainerPackAcquisition: View {
    let model: TrainerPackModel
    let row: GamePackWorkbench.Row
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @Environment(\.trainerTheme) private var theme

    var body: some View {
        if case .action(_, let inputs) = row.kind, let item = inputs.last {
            let reason = model.unavailableReason(row).map { localization.string($0) }
            let search = Binding(get: { model.searches[item.id]?.text ?? "" }, set: { model.search($0, for: item, names: localization) })
            let generation = model.controlGeneration(row.id), intent = model.actionIntent(row)
            TrainerAcquisitionPanel(
                title: localization.string(row.title), icon: .declared(row.icon), search: search,
                searchPlaceholder: localization.localized("host.workbench.searchChoices"), clearLabel: localization.localized("host.search.clear"),
                searchIdentifier: "trainer.input.\(item.id).search"
            ) {
                HStack(spacing: TrainerTheme.inlineGroupSpacing) {
                    ForEach(inputs.dropLast()) { input in
                        HStack(spacing: TrainerTheme.inlinePairSpacing) {
                            Text(localization.string(input.title)).font(.caption).foregroundStyle(.secondary)
                                .fixedSize(horizontal: true, vertical: false)
                            TrainerPackInput(model: model, row: row, input: input, role: .compactValue)
                        }
                    }
                }
            } rows: {
                HStack(spacing: theme.rowContentSpacing) {
                    TrainerPackBoundPicker(model: model, row: row, input: item, role: .expanding,
                        empty: search.wrappedValue.isEmpty ? "—" : localization.localized("host.resource.noMatches")).equatable()
                    let title = localization.string(intent.button)
                    TrainerSecondaryActionButton(title: title, enabled: reason == nil, latched: intent.latched,
                                                 subduedLatched: true, widthRole: .compactRow,
                                                 helpText: reason ?? row.help.map { localization.string($0) }) {
                        model.perform(row, intent: intent, generation: generation, keepingInputs: true)
                    }
                    .accessibilityIdentifier("trainer.action.\(row.id)")
                }
            }
        }
    }
}

struct TrainerPackShortcutSettings: View {
    let model: TrainerPackModel
    @EnvironmentObject private var localization: TrainerLocalizationStore

    var body: some View {
        TrainerShortcutSettingsView(
            isPresented: Bindable(model).shortcutSettingsPresented,
            entries: model.shortcuts.entries.map {
                TrainerShortcutSettingsEntry(id: $0.action.rawValue, title: localization.string($0.title), icon: $0.icon,
                                             chordText: model.shortcuts.store.chord($0.action).displayText,
                                             isEditable: !model.shortcuts.isFixed($0))
            },
            registrationFailure: model.shortcutRegistrationFailure,
            keysChanged: !model.shortcuts.store.overrides.isEmpty,
            resetTitle: localization.localized("host.hotkeys.resetDefaults"), onReset: model.resetShortcuts,
            onAssign: { model.setShortcut($0, chord: $1) }
        )
    }
}
