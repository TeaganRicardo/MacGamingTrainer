import Foundation

package struct TrainerProfileEntry: Identifiable, Equatable {
    package let id: String
    let name: String
    let updatedAt: String

    package init(id: String, name: String, updatedAt: String) {
        self.id = id
        self.name = name
        self.updatedAt = updatedAt
    }
    var title: String { updatedAt.isEmpty ? name : "\(name) · \(updatedAt)" }
}

/// The draft is independent of the selected stored profile. A save's own
/// acknowledgement and refreshed inventory must agree before selecting its name.
struct TrainerProfileSelection {
    struct SaveRequest: Equatable {
        let id = UUID()
        let name: String
    }

    var draftName = ""
    var selectedID = ""
    private(set) var pendingSave: SaveRequest?
    private(set) var savedNameToSelect: String?

    var trimmedName: String { draftName.trimmingCharacters(in: .whitespacesAndNewlines) }
    var saving: Bool { pendingSave != nil }

    mutating func beginSave() -> SaveRequest? {
        guard !saving, !trimmedName.isEmpty else { return nil }
        let request = SaveRequest(name: trimmedName)
        pendingSave = request
        savedNameToSelect = nil
        return request
    }

    mutating func completeSave(_ request: SaveRequest, succeeded: Bool) {
        guard pendingSave == request else { return }
        pendingSave = nil
        savedNameToSelect = succeeded ? request.name : nil
    }

    mutating func invalidateSave() {
        pendingSave = nil
        savedNameToSelect = nil
    }

    func selectedEntry(in entries: [TrainerProfileEntry]) -> TrainerProfileEntry? {
        entries.first { $0.id == selectedID }
    }

    mutating func reconcile(_ entries: [TrainerProfileEntry]) {
        // Swift String equality merges canonically equivalent names. The
        // backend stores their UTF-8 spellings as distinct existing profiles.
        if let savedNameToSelect,
           let saved = entries.first(where: { $0.name.utf8.elementsEqual(savedNameToSelect.utf8) }) {
            selectedID = saved.id
            self.savedNameToSelect = nil
        }
        if selectedEntry(in: entries) == nil { selectedID = entries.first?.id ?? "" }
    }
}
