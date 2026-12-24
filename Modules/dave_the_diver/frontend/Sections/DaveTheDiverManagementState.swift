import Observation
import TrainerCore

/// Presentation and diagnostic state belongs to the management section, not
/// to the live target/value lifecycle.
@MainActor @Observable
final class DaveTheDiverManagementState {
    var showShortcuts = false
    var showDiagnostics = false
    var confirmSetup: DaveTheDiverCommand?
    private(set) var diagnosticsBusy = false
    private(set) var diagnosticsError: TrainerTextToken?
    private(set) var sources: [TrainerDiagnosticCheck] = []

    func dismissPresentedActions() {
        showShortcuts = false
        showDiagnostics = false
        confirmSetup = nil
    }

    func beginDiagnostics() {
        diagnosticsBusy = true
        diagnosticsError = nil
    }

    func finishDiagnostics(error: TrainerTextToken?) {
        diagnosticsBusy = false
        if let error { diagnosticsError = error }
    }

    func setChecks(_ checks: [TrainerDiagnosticCheck]) { sources = checks }
}
