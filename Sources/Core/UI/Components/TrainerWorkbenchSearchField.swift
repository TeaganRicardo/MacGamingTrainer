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
    @State private var presentation = TrainerWorkbenchSearchPresentation<Entry.ID>()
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

    private struct SelectedRow: Equatable {
        let id: Entry.ID
        let index: Int
    }

    private func selectedRow(in entries: [Entry]) -> SelectedRow? {
        guard let id = presentation.selectedID, let index = entries.firstIndex(where: { $0.id == id }) else { return nil }
        return SelectedRow(id: id, index: index)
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

    private func rowDetail(_ entry: Entry) -> String {
        let base = detail(entry)
        guard !isAvailable(entry), let reason = unavailableReason(entry), !reason.isEmpty else {
            return base
        }
        return base.isEmpty ? reason : "\(base) · \(reason)"
    }

    private func resultButton(_ entry: Entry) -> some View {
        TrainerSectionButton(
            title: title(entry), detail: rowDetail(entry), icon: icon(entry)
        ) { locate(entry) }
    }

    private func moveSelection(by offset: Int) -> Bool {
        presentation.moveSelection(by: offset, query: text, pageVisible: pageVisible, results: navigableIDs(in: results))
    }

    private func dismissResults() {
        presentation.dismiss()
        if pageVisible { searchFocused = true }
    }

    package var body: some View {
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
                                let available = isAvailable(entry)
                                let navigable = canNavigate(entry)
                                resultButton(entry)
                                // The query owns Arrow/Return selection. A
                                // result remains a native mouse action,
                                // without taking the active text editor's focus.
                                .focusable(false)
                                .disabled(!navigable)
                                .opacity(available ? 1 : theme.disabledOpacity)
                                .padding(.horizontal, 8)
                                .background {
                                    RoundedRectangle(cornerRadius: theme.compactCornerRadius)
                                        .fill(theme.accent.opacity(presentation.selectedID == entry.id ? theme.selectionHighlightOpacity : 0))
                                        .animation(TrainerMotion.animation(.selection),
                                                   value: presentation.selectedID)
                                }
                                .accessibilityIdentifier("trainer.workbench.result.\(entry.id)")
                                .id(entry.id)
                            }
                        }
                    }
                    .opacity(entries.isEmpty ? 0 : 1)
                    .allowsHitTesting(!entries.isEmpty)
                    TrainerEmptyState(text: emptyLabel)
                        .opacity(entries.isEmpty ? 1 : 0)
                        .allowsHitTesting(false)
                }
                // Keep the same native popover and scroll viewport while the
                // query changes. Only selection/empty feedback animates.
                .frame(height: 312)
                .animation(TrainerMotion.animation(.transientFeedback),
                           value: entries.isEmpty)
                // A broader query can move the same selection past hundreds
                // of rows. Count every displayed row, including disabled ones.
                .onChange(of: selectedRow(in: entries), initial: true) { _, row in
                    if let row { scroll.scrollTo(row.id) }
                }
                // Track availability on the entries being displayed. A retained
                // page with a dismissed popover has no selection to maintain.
                .onChange(of: navigableIDs(in: entries), initial: true) { _, ids in
                    presentation.resultsChanged(ids)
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
            presentation.queryChanged(query, pageVisible: pageVisible, results: navigableIDs(in: results))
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
