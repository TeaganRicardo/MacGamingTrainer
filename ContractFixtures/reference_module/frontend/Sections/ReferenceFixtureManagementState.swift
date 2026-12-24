import Observation
import TrainerCore

/// Independent management presentation and reported metadata. Changing the
/// live target may invalidate diagnostics but must not discard profiles.
@MainActor @Observable
final class ReferenceFixtureManagementState {
    var shortcutSettingsPresented = false
    var profilesPresented = false
    var diagnosticsPresented = false
    var shortcutRegistrationFailure: TrainerHotkeyRegistrationFailure?
    var profileShortcutWarning: TrainerTextToken?
    private(set) var profiles: [TrainerProfileEntry] = []
    private(set) var diagnostics: [TrainerDiagnosticCheck] = []

    func setProfiles(_ inventory: [TrainerProfileEntry]) { profiles = inventory }
    func setDiagnostics(_ checks: [TrainerDiagnosticCheck]) { diagnostics = checks }

    func dismissPresentedActions() {
        shortcutSettingsPresented = false
        profilesPresented = false
        diagnosticsPresented = false
    }
}
