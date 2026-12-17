import Foundation
import Observation
import TrainerCore

/// Presentation owned by the Profile sheet. The coordinator still admits
/// commands and installs shortcuts; the shared sheet owns draft and selection.
@MainActor
@Observable
final class Hades2ProfileSection {
    struct Activity {
        let busy: Bool
        let error: TrainerTextToken?

        init(busy: Bool, error: TrainerTextToken, backendError: TrainerTextToken) {
            self.busy = busy
            let token = error.key.isEmpty ? backendError : error
            self.error = token.key.isEmpty ? nil : token
        }
    }

    var isPresented = false
    private(set) var entries: [TrainerProfileEntry] = []
    private(set) var warning: TrainerTextToken?

    func applyEntries(_ entries: [TrainerProfileEntry]) {
        if self.entries != entries { self.entries = entries }
    }

    func clearWarning() {
        warning = nil
    }

    func applyShortcutResult(_ result: TrainerShortcutProfileApplyResult) {
        switch result {
        case .applied: clearWarning()
        case .unsupportedLayoutVersion(let version):
            warning = TrainerTextToken(key: "hades2.error.profileShortcutLayoutUnsupported", arguments: [String(version)])
        case .invalidLayoutVersion: warning = TrainerTextToken(key: "host.hotkeys.profileLayoutInvalid")
        case .storageUnavailable: warning = TrainerTextToken(key: "host.hotkeys.layoutUnavailable")
        }
    }

    nonisolated static func decodeEntries(_ value: Any?) -> [TrainerProfileEntry]? {
        (value as? [[String: Any]])?.compactMap(decodeProfile)
    }

    private nonisolated static func decodeProfile(_ row: [String: Any]) -> TrainerProfileEntry? {
        guard let id = row["id"] as? String, let name = row["name"] as? String else { return nil }
        return TrainerProfileEntry(id: id, name: name, updatedAt: row["updatedAt"] as? String ?? "",
            newerSchemaVersion: row["newerSchemaVersion"] as? String,
            newerPayloadVersion: row["newerPayloadVersion"] as? String)
    }
}
