import Observation

/// A complete report replaces every reading at once. SwiftUI should only
/// invalidate a reader of an ID if its value appeared, changed or disappeared.
/// An ordinary observable Dictionary tracks every subscript as one property.
@MainActor
final class TrainerKeyedFields<ID: Hashable & Sendable, Value>: Observable {
    private let observation = ObservationRegistrar()
    // Building a subscript key path on every read is expensive, especially
    // when several buttons resolve the same inputs and their owners.
    private typealias Path = KeyPath<TrainerKeyedFields, Value?>
    private var paths: [ID: Path] = [:]

    private func path(_ id: ID) -> Path {
        if let key = paths[id] { return key }
        let key: Path = \.[id]
        paths[id] = key
        return key
    }

    /// An untracked snapshot for maintenance such as rechecking active
    /// searches. UI readers use the subscript.
    private(set) var values: [ID: Value] = [:]
    private let same: (Value?, Value?) -> Bool

    init(same: @escaping (Value?, Value?) -> Bool) {
        self.same = same
    }

    convenience init() where Value: Equatable { self.init(same: ==) }

    subscript(id: ID) -> Value? {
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

    @discardableResult
    func removeValue(forKey id: ID) -> Value? {
        let old = values[id]
        self[id] = nil
        return old
    }

    func removeAll(where matches: (ID) -> Bool = { _ in true }) {
        replace(with: values.filter { !matches($0.key) })
    }

    func replace(with next: [ID: Value]) {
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

typealias TrainerPackFields<Value> = TrainerKeyedFields<String, Value>

extension TrainerKeyedFields where ID == String, Value == String {
    /// A local selection is the Worker's exact ID, even with equivalent Unicode spellings.
    static func inputValues() -> TrainerKeyedFields {
        TrainerKeyedFields { first, second in
            guard let first, let second else { return first == nil && second == nil }
            return first.utf8.elementsEqual(second.utf8)
        }
    }
}

extension TrainerKeyedFields where Value == UInt64 {
    func advance(_ id: ID) {
        self[id] = (self[id] ?? 0) &+ 1
    }
}

/// A set whose readers each follow only the member that they ask about.
typealias TrainerPackFlags = TrainerKeyedFields<String, Bool>

extension TrainerKeyedFields where Value == Bool {
    func contains(_ id: ID) -> Bool { self[id] == true }
    func insert(_ id: ID) { self[id] = true }
    func remove(_ id: ID) { self[id] = nil }
    func subtract(_ ids: some Sequence<ID>) { ids.forEach(remove) }
    /// An untracked copy, to put every member back at once.
    var members: Set<ID> {
        get { Set(values.keys) }
        set { replace(with: Dictionary(uniqueKeysWithValues: newValue.map { ($0, true) })) }
    }
}
