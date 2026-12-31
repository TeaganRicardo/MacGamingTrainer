import SwiftUI

/// Preserves the user's currently focused text draft across background
/// observation refreshes while keeping every unfocused field synchronized.
package struct TrainerObservedDrafts<Field: Hashable>: Equatable {
    package private(set) var values: [Field: String]
    private var readingsBeforeEditRefresh: [Field: String] = [:]

    package init(_ values: [Field: String] = [:]) {
        self.values = values
    }

    package subscript(field: Field) -> String {
        get { values[field] ?? "" }
        set { values[field] = newValue }
    }

    package subscript(field: Field, default defaultValue: String) -> String {
        get { values[field] ?? defaultValue }
        set { values[field] = newValue }
    }

    /// Updates unfocused fields from an observation snapshot. Pass `force: true`
    /// only for initial population or an explicit draft-reset barrier.
    package mutating func observe(_ observed: [Field: String], focused: Field?, force: Bool = false) {
        for (field, text) in observed where force || field != focused {
            values[field] = text
        }
    }

    /// Opt-in for a complete snapshot covering every focusable field.
    /// An absent key retires its old owner even if native focus has already ended.
    /// An empty reading releases focus unless the same field remains editable
    /// without a reading. Update only changed readings after initial population, so an
    /// unrelated observation cannot overwrite a disclosure-suspended draft.
    package mutating func observe(_ observed: [Field: String], previous: [Field: String]? = nil,
                                  releasingLostFocus focus: inout Field?, canEditEmpty: Bool = false) {
        values = values.filter { observed[$0.key] != nil }
        if let field = focus, observed[field] == nil || (!canEditEmpty && observed[field]?.isEmpty == true) {
            values[field] = observed[field]
            focus = nil
        } else if let field = focus, let prior = previous?[field], prior != observed[field],
                  readingsBeforeEditRefresh[field] == nil {
            readingsBeforeEditRefresh[field] = prior
        }
        for (field, text) in observed where field != focus {
            if previous?[field] != text || values[field] == nil {
                values[field] = text
            }
        }
    }

    /// When the binding already supplies the current reading as its default,
    /// only edits need storage. A suspended or rejected draft can differ from
    /// the reading even after focus has moved elsewhere.
    fileprivate mutating func discardDefaults(_ observed: [Field: String], focused: Field?) {
        values = values.filter { $0.key == focused || observed[$0.key] != $0.value }
    }

    /// A background refresh left the native draft alone. If Escape or an
    /// unchanged blur put the old reading back, catch up now. Rejected text
    /// and suspended drafts belong to the user and must survive focus loss.
    fileprivate mutating func endEditing(_ field: Field, observed: [Field: String]) {
        guard let initial = readingsBeforeEditRefresh.removeValue(forKey: field),
              values[field] == initial, let latest = observed[field] else { return }
        values[field] = latest
    }

    /// Updates a single field from an observation when it is not focused (or forced).
    package mutating func observe(_ field: Field, value: String, focused: Field?, force: Bool = false) {
        guard force || field != focused else { return }
        values[field] = value
    }

    package mutating func reset(to defaults: [Field: String] = [:]) {
        values = defaults
        readingsBeforeEditRefresh.removeAll()
    }
}

extension Binding {
    package func binding<Field: Hashable>(
        _ field: Field,
        default defaultValue: String = ""
    ) -> Binding<String> where Value == TrainerObservedDrafts<Field> {
        Binding<String>(
            get: { wrappedValue[field, default: defaultValue] },
            set: { wrappedValue[field] = $0 }
        )
    }
}

extension View {
    /// Replace only drafts belonging to the retired owner. A different owner
    /// (for example, an offline setting) keeps both its text and its focus.
    package func trainerResetDrafts<Field: Hashable>(
        _ drafts: Binding<TrainerObservedDrafts<Field>>,
        focus: Binding<Field?>,
        on generation: UInt64,
        to observed: [Field: String],
        preserving keep: @escaping (Field) -> Bool = { _ in false }
    ) -> some View {
        onChange(of: generation) { _, _ in
            var next = observed
            for (field, text) in drafts.wrappedValue.values where keep(field) {
                next[field] = text
            }
            drafts.wrappedValue.reset(to: next)
            if let field = focus.wrappedValue, !keep(field) { focus.wrappedValue = nil }
        }
    }

    /// Opt-in: use a complete observed snapshot so that a disappearing reading
    /// releases the logical focus instead of preserving a stale focused draft.
    package func trainerObservedDrafts<Field: Hashable>(
        _ drafts: Binding<TrainerObservedDrafts<Field>>,
        observed: [Field: String],
        releasingLostFocus focus: Binding<Field?>,
        usesReadingDefaults: Bool = false,
        canEditEmpty: @escaping (Field) -> Bool = { _ in false }
    ) -> some View {
        onChange(of: observed, initial: true) { previous, next in
            var current = focus.wrappedValue
            var updated = drafts.wrappedValue
            // Keep tracking the full reading even while idle. An edit and a
            // refresh can start in the same turn, and Escape needs the prior
            // reading. Avoid writing live text back through @State twice.
            if usesReadingDefaults, current == nil, updated.values.isEmpty { return }
            let editable = current.map { next[$0]?.isEmpty == true && canEditEmpty($0) } ?? false
            // SwiftUI supplies equal old/new values for the initial callback.
            updated.observe(next, previous: previous == next ? nil : previous,
                            releasingLostFocus: &current, canEditEmpty: editable)
            if usesReadingDefaults { updated.discardDefaults(next, focused: current) }
            if !usesReadingDefaults || updated != drafts.wrappedValue { drafts.wrappedValue = updated }
            if focus.wrappedValue != current { focus.wrappedValue = current }
        }
        .onChange(of: focus.wrappedValue) { previous, _ in
            if let previous { drafts.wrappedValue.endEditing(previous, observed: observed) }
        }
    }

    package func trainerObservedDrafts<Field: Hashable>(
        _ drafts: Binding<TrainerObservedDrafts<Field>>,
        observed: [Field: String],
        focused: Field?
    ) -> some View {
        onChange(of: observed, initial: true) { _, next in
            drafts.wrappedValue.observe(next, focused: focused)
        }
    }
}
