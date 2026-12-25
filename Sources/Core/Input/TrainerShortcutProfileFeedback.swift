extension TrainerShortcutProfileApplyResult {
    /// The profile's ordinary settings may load even when shortcut import is refused.
    /// All profile sheets present the same reason while leaving current shortcuts intact.
    package var warningToken: TrainerTextToken? {
        switch self {
        case .applied: return nil
        case .unsupportedLayoutVersion(let version):
            return .init(key: "host.hotkeys.profileLayoutUnsupported", arguments: [String(version)])
        case .invalidLayoutVersion: return .init(key: "host.hotkeys.profileLayoutInvalid")
        case .storageUnavailable: return .init(key: "host.hotkeys.layoutUnavailable")
        }
    }
}
