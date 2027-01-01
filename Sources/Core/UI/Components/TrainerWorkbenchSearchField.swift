import SwiftUI

/// Shared discovery presentation. Entries, names, icons and reveal/navigation
/// semantics stay with the module; this view does not receive a backend session.
package struct TrainerWorkbenchSearchField<Entry: Identifiable>: View {
    @State private var pageVisible = true
    @Environment(\.trainerTheme) private var theme

    @Binding var text: String
    let placeholder: String
    let clearLabel: String
    let emptyLabel: String
    let search: (String) -> [Entry]
    let title: (Entry) -> String
    let detail: (Entry) -> String
    let icon: (Entry) -> TrainerSemanticIcon
    let isAvailable: (Entry) -> Bool
    let canNavigate: (Entry) -> Bool
    let unavailableReason: (Entry) -> String?
    let onNavigate: (Entry) -> Void

    package init(
        text: Binding<String>,
        placeholder: String,
        clearLabel: String,
        emptyLabel: String,
        search: @escaping (String) -> [Entry],
        title: @escaping (Entry) -> String,
        detail: @escaping (Entry) -> String,
        icon: @escaping (Entry) -> TrainerSemanticIcon,
        isAvailable: @escaping (Entry) -> Bool = { _ in true },
        canNavigate: ((Entry) -> Bool)? = nil,
        unavailableReason: @escaping (Entry) -> String? = { _ in nil },
        onNavigate: @escaping (Entry) -> Void
    ) {
        self._text = text
        self.placeholder = placeholder
        self.clearLabel = clearLabel
        self.emptyLabel = emptyLabel
        self.search = search
        self.title = title
        self.detail = detail
        self.icon = icon
        self.isAvailable = isAvailable
        self.canNavigate = canNavigate ?? isAvailable
        self.unavailableReason = unavailableReason
        self.onNavigate = onNavigate
    }
    private typealias Presentation = TrainerWorkbenchSearchPresentation<Entry.ID>
    @State private var presentation = Presentation()
    @State private var fieldWidth: CGFloat = 420
    @FocusState private var searchFocused: Bool

    private var results: [Entry] {
        // A Pack can enumerate its entire catalog for an empty query.
        guard presentation.canSearch(text, pageVisible: pageVisible) else { return [] }
        return search(text)
    }

    private func navigableIDs(in entries: [Entry]) -> [Entry.ID] {
        entries.compactMap { canNavigate($0) ? $0.id : nil }
    }

    // Only the highlight and scroll target track the cursor. Reading it on
    // the stack would rebuild the rows and their labels on every key repeat.
    private struct Highlight: View {
        @Environment(\.trainerTheme) private var theme
        let id: Entry.ID
        let presentation: Presentation

        var body: some View {
            let selected = presentation.selectedID == id
            RoundedRectangle(cornerRadius: theme.compactCornerRadius)
                .fill(theme.accent.opacity(selected ? theme.selectionHighlightOpacity : 0))
                .animation(TrainerMotion.animation(.selection), value: selected)
        }
    }

    /// The results change with the query. What each one allows now is read here,
    /// so that a changed permission redraws one row.
    private struct Row: View {
        @Environment(\.trainerTheme) private var theme
        let entry: Entry
        let field: TrainerWorkbenchSearchField
        let locate: (Entry) -> Void

        var body: some View {
            let available = field.isAvailable(entry)
            TrainerSectionButton(
                title: field.title(entry), detail: detail(available), icon: field.icon(entry)
            ) { locate(entry) }
            // The query owns Arrow/Return selection. A
            // result remains a native mouse action,
            // without taking the active text editor's focus.
            .focusable(false)
            .disabled(!field.canNavigate(entry))
            .opacity(available ? 1 : theme.disabledOpacity)
        }

        private func detail(_ available: Bool) -> String {
            let base = field.detail(entry)
            guard !available, let reason = field.unavailableReason(entry), !reason.isEmpty else {
                return base
            }
            return base.isEmpty ? reason : "\(base) · \(reason)"
        }
    }

    private struct Reveal: View {
        let entries: [Entry]
        let presentation: Presentation
        let scroll: ScrollViewProxy

        private struct Row: Equatable {
            let id: Entry.ID
            let index: Int
        }

        // Broadening a query can move a surviving selection past hundreds
        // of rows. Count every displayed row, including disabled ones.
        private var row: Row? {
            guard let id = presentation.selectedID, let index = entries.firstIndex(where: { $0.id == id }) else { return nil }
            return Row(id: id, index: index)
        }

        var body: some View {
            Color.clear.onChange(of: row, initial: true) { _, row in
                if let row { scroll.scrollTo(row.id) }
            }
        }
    }

    // The presentation coordinator's availability predicate means eligible
    // for selection, not whether the destination's action is enabled.
    private func locate(_ entry: Entry) {
        if presentation.select(entry.id, query: text, pageVisible: pageVisible,
                               search: search, identifier: { $0.id },
                               isAvailable: canNavigate, navigate: onNavigate) {
            searchFocused = false
        }
    }

    private func submitSearch() {
        if presentation.submit(query: text, pageVisible: pageVisible, search: search,
                               identifier: { $0.id }, isAvailable: canNavigate,
                               navigate: onNavigate) {
            searchFocused = false
        } else if text.isEmpty && pageVisible {
            searchFocused = true
        }
    }

    private func moveSelection(by offset: Int) -> Bool {
        presentation.moveSelection(by: offset, query: text, pageVisible: pageVisible, results: navigableIDs(in: results))
    }

    private func dismissResults() {
        presentation.dismiss()
        if pageVisible { searchFocused = true }
    }

    package var body: some View {
        @Bindable var presentation = presentation
        TrainerSearchField(
            text: $text, placeholder: placeholder, clearLabel: clearLabel,
            focus: $searchFocused, onSubmit: submitSearch, onMoveSelection: moveSelection
        )
        .disabled(!pageVisible)
        .background {
            GeometryReader { proxy in
                Color.clear.onChange(of: proxy.size.width, initial: true) { _, width in fieldWidth = width }
            }
        }
        .popover(isPresented: $presentation.resultsPresented, arrowEdge: .bottom) {
            let entries = results
            ScrollViewReader { scroll in
                ZStack {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(entries) { entry in
                                Row(entry: entry, field: self, locate: locate)
                                .padding(.horizontal, 8)
                                .background {
                                    Highlight(id: entry.id, presentation: presentation)
                                }
                                .accessibilityIdentifier("trainer.workbench.result.\(entry.id)")
                            }
                        }
                    }
                    .opacity(entries.isEmpty ? 0 : 1)
                    .allowsHitTesting(!entries.isEmpty)
                    TrainerEmptyState(text: emptyLabel)
                        .opacity(entries.isEmpty ? 1 : 0)
                        .animation(TrainerMotion.animation(.transientFeedback), value: entries.isEmpty)
                        .allowsHitTesting(false)
                }
                // Keep the same native popover and scroll viewport while the
                // query changes. Only selection/empty feedback animates.
                .frame(height: 312)
                .background { Reveal(entries: entries, presentation: presentation, scroll: scroll) }
                .onChange(of: Presentation.Options(query: text, ids: navigableIDs(in: entries)), initial: true) { _, options in
                    presentation.resultsChanged(options)
                }
            }
            .padding(8)
            // Budget the entire content, including its padding. AppKit owns
            // the native popover's additional arrow and window decoration.
            .frame(width: max(180, min(fieldWidth, 420)))
            .onMoveCommand { direction in
                if direction == .up { _ = moveSelection(by: -1) }
                if direction == .down { _ = moveSelection(by: 1) }
            }
            .onExitCommand(perform: dismissResults)
        }
        .onChange(of: text) { _, query in
            presentation.queryChanged(query, pageVisible: pageVisible)
        }
        .background {
            TrainerGamePageVisibilityObserver { visible in
                pageVisible = visible
                presentation.pageVisibilityChanged(visible)
                if !visible { searchFocused = false }
            }
        }
        .onExitCommand(perform: dismissResults)
        .onDisappear {
            presentation.dismiss()
            searchFocused = false
        }
    }
}
