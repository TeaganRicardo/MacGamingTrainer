import Foundation

/// Desired values the player asked for while their requests are queued. A
/// control shows the newest queued value, else the acknowledged one. A request
/// that settles, including one refused before it reached the worker, removes
/// only its own entry, so it never replaces the acknowledged value or a later
/// queued request. The module updates `acknowledged` from observed replies and
/// drops the value once nothing is pending.
package struct TrainerDesiredIntents<Value: Equatable>: Equatable {
    package struct Entry: Equatable {
        package let id: UUID
        package let value: Value

        package init(id: UUID, value: Value) {
            self.id = id
            self.value = value
        }
    }

    package var acknowledged: Value
    package private(set) var pending: [Entry] = []

    package init(acknowledged: Value) {
        self.acknowledged = acknowledged
    }

    package var visible: Value { pending.last?.value ?? acknowledged }

    package mutating func enqueue(_ entry: Entry) {
        pending.append(entry)
    }

    /// Removes `id`'s entry. False when it was already settled or never queued.
    @discardableResult
    package mutating func settle(_ id: UUID) -> Bool {
        guard let index = pending.firstIndex(where: { $0.id == id }) else { return false }
        pending.remove(at: index)
        return true
    }
}
