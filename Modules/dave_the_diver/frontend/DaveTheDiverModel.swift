import Foundation
import Observation
import TrainerCore

@Observable
final class DaveTheDiverModel: TrainerHostModel {
    let connected = false
    let connectionMode = TrainerHostConnectionMode.offlineOnly
    private(set) var gameRunning: Bool
    var statusTitle: TrainerTextToken {
        TrainerTextToken(key: gameRunning ? "daveTheDiver.status.running" : "daveTheDiver.status.stopped")
    }
    let connectionDetailText = TrainerTextToken(key: "daveTheDiver.status.offline")
    var searchQuery = ""
    private(set) var sources: [TrainerDiagnosticCheck] = []
    private(set) var backendStatus: TrainerBackendStatus

    private let services: TrainerModuleServices
    @ObservationIgnored private var statusObserver: UUID?

    init(services: TrainerModuleServices) {
        self.services = services
        gameRunning = services.targetObservation.isRunning
        backendStatus = services.backendStatus
        statusObserver = services.session.observeStatus { [weak self] previous, current in
            guard let self else { return }
            backendStatus = current
            // Core owns restore replies. Refresh only after the receipt has settled,
            // without sending from inside the session's status notification.
            let restored = previous.busy && !current.busy && previous.operation.key == "host.save.operation.restore"
            if current.backendAvailable && (!previous.backendAvailable || restored) {
                Task { @MainActor [weak self] in
                    guard let self, backendStatus.backendAvailable, backendStatus.error.isEmpty else { return }
                    refreshFromHost()
                }
            }
        }
    }

    isolated deinit {
        if let statusObserver { services.session.removeStatusObserver(statusObserver) }
    }

    func connectFromHost(reason: TrainerHostConnectReason) {}
    func disconnectFromHost() {}
    func backendDidStop() { sources = [] }

    func hostTargetLifetimeChanged(observation: TrainerTargetObservation) {
        gameRunning = observation.isRunning
        if !observation.isRunning && backendStatus.backendAvailable { refreshFromHost() }
    }

    var hostActionsEnabled: Bool { unavailableReason(.status) == nil }

    func unavailableReason(_ command: DaveTheDiverCommand) -> TrainerTextToken? {
        backendStatus.admissionIssue(for: command, connected: connected)
            ?? (backendStatus.busy ? TrainerTextToken(key: "daveTheDiver.action.busy") : nil)
    }

    func refreshFromHost() {
        services.session.send(
            DaveTheDiverCommand.status, connected: connected, operation: "host.refreshStatus",
            coalesceKey: DaveTheDiverCommand.status.rawValue, announceSuccess: false,
            completion: { [weak self] success in
                if !success { self?.sources = [] }
            }
        )
    }

    func exportDiagnostics(saveHandler: TrainerDiagnosticsService.ExportSaveHandler? = nil) {
        guard unavailableReason(.diagnostics) == nil else { return }
        services.session.send(
            DaveTheDiverCommand.diagnostics, connected: connected, operation: "daveTheDiver.diagnostics.export",
            announceSuccess: false, reply: { [weak self] reply in
                guard let self else { return }
                services.exportDiagnosticReply(reply, report: { payload in
                    guard var report = payload["diagnostics"] as? [String: Any] else { return nil }
                    report["gameRunning"] = self.gameRunning
                    report["connected"] = self.connected
                    report["liveControlsAvailable"] = self.connected && self.connectionMode != .offlineOnly
                    return report
                }, saveHandler: saveHandler)
            }
        )
    }

    func applyBackendPayload(_ payload: [String: Any]) {
        let diagnostics = payload["diagnostics"] as? [String: Any]
        if let rows = (payload["saveSources"] ?? diagnostics?["checks"]) as? [[String: Any]] {
            sources = rows.compactMap(TrainerDiagnosticCheck.decode)
        }
    }
}
