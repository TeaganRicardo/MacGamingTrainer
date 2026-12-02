import Foundation

/// A native sheet may retain its controls during dismissal. A captured action
/// belongs to one presentation, even when the same view is opened again.
package struct TrainerSheetLifetime {
    package private(set) var id = UUID()
    package private(set) var isActive = true

    package init() {}

    package mutating func appear() {
        guard !isActive else { return }
        id = UUID()
        isActive = true
    }

    package mutating func invalidate() { isActive = false }

    package func accepts(_ id: UUID) -> Bool { isActive && self.id == id }
}
