import Foundation

/// Matches supplied aliases without reordering the module's destinations.
package enum TrainerWorkbenchSearch {
    package static func matches<Entry>(
        _ query: String, entries: [Entry], terms: (Entry) -> [String]
    ) -> [Entry] {
        let query = Query(query)
        guard query.canMatch else { return [] }
        return entries.filter { query.matches(Text(terms($0))) }
    }

    struct Text {
        fileprivate let value: String
        private let bytes: Data?

        init(_ terms: [String]) {
            self.init(terms.joined(separator: " "))
        }

        fileprivate init(_ input: String) {
            value = normalized(input)
            // ASCII and unified ideographs are complete characters here. For
            // other scripts and joined emoji keep Swift's grapheme matching.
            bytes = value.unicodeScalars.allSatisfy { $0.isASCII || $0.properties.isUnifiedIdeograph }
                ? Data(value.utf8) : nil
        }

        fileprivate func contains(_ word: Text, followedBy suffix: String = "") -> Bool {
            if let bytes, let needle = word.bytes { return bytes.range(of: needle) != nil }
            return (value + suffix).contains(word.value)
        }
    }

    struct Query {
        private var words: [Text]
        private var aliasSuffix = ""
        fileprivate var canMatch: Bool

        init(_ input: String) {
            words = input.split(whereSeparator: \.isWhitespace).map { Text(String($0)) }
            canMatch = !words.isEmpty
        }

        // A blank catalog query enumerates every entry. Keep the same blank
        // test as the search field, including zero-width spaces.
        init(catalog input: String) {
            self.init(input)
            if input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                words = []
                canMatch = true
            }
        }

        var matchesAll: Bool { canMatch && words.isEmpty }

        func matches(_ text: Text) -> Bool {
            canMatch && words.allSatisfy { text.contains($0, followedBy: aliasSuffix) }
        }

        func excludingMatches(in aliases: [String]) -> Self {
            guard !aliases.isEmpty else { return self }
            // Preserve the original separator for grapheme comparisons.
            // A mark on either side can form a character with the space.
            let text = Text([""] + aliases)
            var remaining = self
            remaining.words.removeAll { text.contains($0) }
            // Only a word containing the separator can span both parts.
            let spansSeparator = remaining.words.contains { $0.value.unicodeScalars.contains(" ") }
            remaining.aliasSuffix = spansSeparator ? text.value : " "
            return remaining
        }
    }

    private static func normalized(_ value: String) -> String {
        value.folding(options: [.caseInsensitive, .diacriticInsensitive],
                      locale: Locale(identifier: "en_US_POSIX"))
    }
}

/// Transient presentation never owns the query or a game action. The module
/// keeps its input when hidden and supplies a navigation-only destination handler.
/// Selection tracks only IDs that the current results allow the user to open.
struct TrainerWorkbenchSearchPresentation<ID: Hashable> {
    var resultsPresented = false
    private(set) var selectedID: ID?

    mutating func queryChanged(_ query: String, pageVisible: Bool, results: [ID]) {
        guard canSearch(query, pageVisible: pageVisible) else { dismiss(); return }
        resultsPresented = true
        resultsChanged(results)
    }

    mutating func resultsChanged(_ results: [ID]) {
        guard resultsPresented else { selectedID = nil; return }
        if let selectedID, results.contains(selectedID) { return }
        selectedID = results.first
    }

    @discardableResult
    mutating func moveSelection(by offset: Int, query: String, pageVisible: Bool, results: [ID]) -> Bool {
        guard canSearch(query, pageVisible: pageVisible) else { dismiss(); return false }
        let wasPresented = resultsPresented
        resultsPresented = true
        resultsChanged(results)
        guard !results.isEmpty else { return false }
        if !wasPresented {
            selectedID = offset < 0 ? results.last : results.first
        } else if let selectedID, let index = results.firstIndex(of: selectedID) {
            self.selectedID = results[min(max(index + offset, 0), results.count - 1)]
        }
        return true
    }

    mutating func pageVisibilityChanged(_ visible: Bool) {
        if !visible { dismiss() }
    }

    mutating func dismiss() {
        resultsPresented = false
        selectedID = nil
    }

    @discardableResult
    mutating func select<Entry>(
        _ id: ID, query: String, pageVisible: Bool, search: (String) -> [Entry],
        identifier: (Entry) -> ID,
        isAvailable: (Entry) -> Bool = { _ in true },
        navigate: (Entry) -> Void
    ) -> Bool {
        // A removed row can still have a queued native action. Resolve its
        // identity against today's query and current page before navigating.
        guard resultsPresented, canSearch(query, pageVisible: pageVisible) else {
            dismiss(); return false
        }
        guard let entry = search(query).first(where: { identifier($0) == id }),
              isAvailable(entry) else { return false }
        dismiss()
        navigate(entry)
        return true
    }

    @discardableResult
    mutating func submit<Entry>(
        query: String, pageVisible: Bool, search: (String) -> [Entry],
        identifier: (Entry) -> ID,
        isAvailable: (Entry) -> Bool = { _ in true },
        navigate: (Entry) -> Void
    ) -> Bool {
        // Re-read the current input. The clear button submits before SwiftUI
        // recomputes its body, so a captured result array could navigate stale input.
        guard canSearch(query, pageVisible: pageVisible) else { dismiss(); return false }
        let results = search(query)
        guard !results.isEmpty else { dismiss(); return false }
        let available = results.filter(isAvailable)
        guard let firstAvailable = available.first else {
            resultsPresented = true
            selectedID = nil
            return false
        }
        let selected = resultsPresented ? selectedID : nil
        let entry = selected.flatMap { id in available.first { identifier($0) == id } } ?? firstAvailable
        dismiss()
        navigate(entry)
        return true
    }

    func canSearch(_ query: String, pageVisible: Bool) -> Bool {
        pageVisible && !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}
