import SwiftUI

/// Preserves the user's currently focused text draft across background
/// observation refreshes while keeping every unfocused field synchronized.
package struct TrainerObservedDrafts<Field: Hashable>: Equatable {
    package private(set) var values: [Field: String]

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

    /// Opt-in for an observation snapshot which covers every focusable field.
    /// A missing or empty reading retires that field's draft and logical focus;
    /// a still-observed focused field keeps its draft across ordinary refreshes.
    package mutating func observe(_ observed: [Field: String], releasingLostFocus focus: inout Field?) {
        if let field = focus, observed[field]?.isEmpty != false {
            values[field] = observed[field]
            focus = nil
        }
        observe(observed, focused: focus)
    }

    /// Updates a single field from an observation when it is not focused (or forced).
    package mutating func observe(_ field: Field, value: String, focused: Field?, force: Bool = false) {
        guard force || field != focused else { return }
        values[field] = value
    }

    package mutating func reset(to defaults: [Field: String] = [:]) {
        values = defaults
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
        releasingLostFocus focus: Binding<Field?>
    ) -> some View {
        onChange(of: observed, initial: true) { _, next in
            var current = focus.wrappedValue
            drafts.wrappedValue.observe(next, releasingLostFocus: &current)
            if focus.wrappedValue != current { focus.wrappedValue = current }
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
