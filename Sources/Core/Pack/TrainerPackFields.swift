import Observation

/// A complete report replaces every reading at once. SwiftUI should only
/// invalidate a reader of an ID if its value appeared, changed or disappeared.
/// An ordinary observable Dictionary tracks every subscript as one property.
@MainActor
final class TrainerPackFields<Value: Equatable>: Observable {
    private let observation = ObservationRegistrar()
    // Building a subscript key path on every read is expensive, especially
    // when several buttons resolve the same inputs and their owners.
    private typealias Path = KeyPath<TrainerPackFields, Value?>
    private var paths: [String: Path] = [:]

    private func path(_ id: String) -> Path {
        if let key = paths[id] { return key }
        let key: Path = \.[id]
        paths[id] = key
        return key
    }

    /// An untracked snapshot for maintenance such as rechecking active
    /// searches. UI readers use the subscript.
    private(set) var values: [String: Value] = [:]
    private let same: (Value?, Value?) -> Bool

    init(same: @escaping (Value?, Value?) -> Bool = (==)) {
        self.same = same
    }

    subscript(id: String) -> Value? {
        get {
            observation.access(self, keyPath: path(id))
            return values[id]
        }
        set {
            guard !same(values[id], newValue) else { return }
            observation.withMutation(of: self, keyPath: path(id)) { values[id] = newValue }
            if newValue == nil { paths[id] = nil }
        }
    }

    func replace(with next: [String: Value]) {
        let changed = values.keys.filter { !same(values[$0], next[$0]) } + next.keys.filter { values[$0] == nil }
        for id in changed { observation.willSet(self, keyPath: path(id)) }
        values = next
        for id in changed {
            observation.didSet(self, keyPath: path(id))
            if next[id] == nil { paths[id] = nil }
        }
    }

    var isEmpty: Bool { values.isEmpty }
}

extension TrainerPackFields where Value == String {
    /// A local selection is the Worker's exact ID, even with equivalent Unicode spellings.
    static func inputValues() -> TrainerPackFields {
        TrainerPackFields { first, second in
            guard let first, let second else { return first == nil && second == nil }
            return first.utf8.elementsEqual(second.utf8)
        }
    }
}

extension TrainerPackFields where Value == UInt64 {
    func advance(_ id: String) {
        self[id] = (self[id] ?? 0) &+ 1
    }
}
