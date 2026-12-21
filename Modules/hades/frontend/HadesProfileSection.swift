import Foundation
import Observation
import TrainerCore

/// State owned by the Profile sheet. The model still admits commands and
/// installs shortcuts; the shared sheet keeps its name draft and selection.
@MainActor
@Observable
final class HadesProfileSection {
    struct Activity {
        let busy: Bool
        let error: TrainerTextToken?

        init(busy: Bool, status: TrainerBackendStatus, observationIssue: TrainerTextToken?) {
            self.busy = busy
            let token = observationIssue ?? TrainerTextToken(key: status.error, arguments: status.errorArguments)
            error = token.key.isEmpty ? nil : token
        }
    }

    var isPresented = false
    private(set) var entries: [TrainerProfileEntry] = []
    private(set) var warning: TrainerTextToken?

    func clearWarning() {
        warning = nil
    }

    func applyReply(
        _ payload: [String: Any],
        profileEntries: [TrainerProfileEntry]? = nil,
        profileShortcuts: [String: Any]? = nil,
        applyShortcuts: ([String: Any]) -> TrainerShortcutProfileApplyResult,
        installShortcuts: () -> Void
    ) throws {
        let decoded = try profileEntries ?? payload["profiles"].map(Self.decodeEntries)
        if let decoded, entries != decoded { entries = decoded }
        if let shortcuts = profileShortcuts ?? (payload["shortcuts"] as? [String: Any]) {
            let result = applyShortcuts(shortcuts)
            warning = Self.shortcutWarning(result)
            if result == .applied { installShortcuts() }
        }
    }

    private static func decodeEntries(_ rows: Any) throws -> [TrainerProfileEntry] {
        try JSONDecoder().decode([TrainerProfileEntry].self, from: JSONSerialization.data(withJSONObject: rows))
    }

    private static func shortcutWarning(_ result: TrainerShortcutProfileApplyResult) -> TrainerTextToken? {
        switch result {
        case .applied: return nil
        case .unsupportedLayoutVersion(let version):
            return TrainerTextToken(key: "hades.error.profileShortcutLayoutUnsupported", arguments: [String(version)])
        case .invalidLayoutVersion: return TrainerTextToken(key: "host.hotkeys.profileLayoutInvalid")
        case .storageUnavailable: return TrainerTextToken(key: "host.hotkeys.layoutUnavailable")
        }
    }
}
