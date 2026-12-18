import Foundation
import Observation
import TrainerCore

/// Presentation state for the profile sheet. Commands, shortcut installation
/// and session admission are still owned by the game coordinator.
@MainActor
@Observable
final class DeadCellsProfileSection {
    struct Activity: Equatable {
        let busy: Bool
        let error: TrainerTextToken?

        init(_ status: TrainerBackendStatus) {
            busy = status.busy
            error = status.error.isEmpty ? nil : TrainerTextToken(key: status.error, arguments: status.errorArguments)
        }
    }

    var isPresented = false
    private(set) var entries: [TrainerProfileEntry] = []
    private(set) var warning: TrainerTextToken?
    private(set) var activity: Activity

    init(status: TrainerBackendStatus) {
        activity = Activity(status)
    }

    func observeStatus(_ status: TrainerBackendStatus) {
        let next = Activity(status)
        if activity != next { activity = next }
    }

    func clearWarning() {
        warning = nil
    }

    func applyReply(
        _ payload: [String: Any],
        applyShortcuts: ([String: Any]) -> TrainerShortcutProfileApplyResult,
        installShortcuts: () -> Void
    ) {
        if let decoded = Self.decodeEntries(payload["profiles"]), entries != decoded {
            entries = decoded
        }
        if let shortcuts = payload["shortcuts"] as? [String: Any] {
            let outcome = applyShortcuts(shortcuts)
            warning = Self.shortcutWarning(outcome)
            if outcome == .applied { installShortcuts() }
        }
        if let path = payload["profileRecoveryPath"] as? String {
            warning = TrainerTextToken(key: "deadcells.profile.corruptCopySaved", arguments: [path])
        }
    }

    private static func decodeEntries(_ value: Any?) -> [TrainerProfileEntry]? {
        guard let value, JSONSerialization.isValidJSONObject(value),
              let data = try? JSONSerialization.data(withJSONObject: value) else { return nil }
        return try? JSONDecoder().decode([TrainerProfileEntry].self, from: data)
    }

    private static func shortcutWarning(_ outcome: TrainerShortcutProfileApplyResult) -> TrainerTextToken? {
        switch outcome {
        case .applied: return nil
        case .unsupportedLayoutVersion(let version):
            return TrainerTextToken(key: "deadcells.error.profileShortcutLayoutUnsupported", arguments: [String(version)])
        case .invalidLayoutVersion: return TrainerTextToken(key: "host.hotkeys.profileLayoutInvalid")
        case .storageUnavailable: return TrainerTextToken(key: "host.hotkeys.layoutUnavailable")
        }
    }
}
