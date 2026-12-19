import Foundation
import Observation
import TrainerCore

@Observable
final class DaveTheDiverModel: TrainerHostModel {
    private(set) var connected = false
    private(set) var liveAvailable = false
    private(set) var active: Set<String> = []
    private(set) var available: Set<String> = []
    private var restartRequired = false
    private var directState = "absent"
    @ObservationIgnored private var terminationTarget: TrainerTargetObservation?

    var connectionMode: TrainerHostConnectionMode { liveAvailable ? .attachable : .offlineOnly }
    private(set) var gameRunning: Bool
    var statusTitle: TrainerTextToken {
        TrainerTextToken(key: gameRunning ? "daveTheDiver.status.running" : "daveTheDiver.status.stopped")
    }
    var connectionDetailText: TrainerTextToken {
        if restartRequired || backendStatus.requiresTargetRestart { return .init(key: "daveTheDiver.live.restart") }
        if connected { return .init(key: "daveTheDiver.live.connected") }
        if liveAvailable { return .init(key: "daveTheDiver.live.ready") }
        if gameRunning {
            switch directState {
            case "unsupported": return .init(key: "daveTheDiver.live.unsupported")
            case "incompatible": return .init(key: "daveTheDiver.live.incompatible")
            case "verified": return .init(key: "daveTheDiver.live.verified")
            default: break
            }
        }
        return .init(key: gameRunning ? "daveTheDiver.live.missing" : "daveTheDiver.status.offline")
    }
    var searchQuery = ""
    private(set) var sources: [TrainerDiagnosticCheck] = []
    private(set) var backendStatus: TrainerBackendStatus

    private let services: TrainerModuleServices
    @ObservationIgnored private var statusObserver: UUID?
    @ObservationIgnored private var refreshing: (id: UUID, target: TrainerTargetObservation)?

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
                    guard let self, backendStatus.backendAvailable, backendStatus.protocolCompatible,
                          !restored || backendStatus.error.isEmpty else { return }
                    refreshFromHost()
                }
            }
        }
    }

    isolated deinit {
        if let statusObserver { services.session.removeStatusObserver(statusObserver) }
    }

    private func clearLive() {
        connected = false
        liveAvailable = false
        directState = "absent"
        available = []
        active = []
    }

    func connectFromHost(reason: TrainerHostConnectReason) {
        guard gameRunning, liveAvailable, !connected, unavailableReason(.connect) == nil else { return }
        send(.connect, operation: "host.connectGame")
    }

    func disconnectFromHost() {
        guard connected, unavailableReason(.disconnect) == nil else { return }
        send(.disconnect, operation: "host.disconnectGame")
    }

    func beginTerminationFromHost() { terminationTarget = services.targetObservation }

    func prepareForTermination(completion: @escaping () -> Void) {
        guard connected, terminationTarget == services.targetObservation,
              unavailableReason(.disconnect) == nil else { completion(); return }
        send(.disconnect, operation: "host.disconnectGame", completion: completion)
    }

    func backendDidStop() {
        refreshing = nil
        sources = []
        clearLive()
    }

    func hostTargetLifetimeChanged(observation: TrainerTargetObservation) {
        clearLive()
        restartRequired = false
        gameRunning = observation.isRunning
        // The Host rotates the request observation after this callback.
        Task { @MainActor [weak self] in
            guard let self, observation == services.targetObservation,
                  backendStatus.backendAvailable, terminationTarget == nil else { return }
            refreshFromHost()
        }
    }

    func hostDidBecomeActive() {
        guard gameRunning, hostActionsEnabled, terminationTarget == nil else { return }
        refreshFromHost()
    }

    var hostActionsEnabled: Bool {
        unavailableReason(liveAvailable ? (connected ? .disconnect : .connect) : .status) == nil
    }

    var canRefreshFromHost: Bool { unavailableReason(.status) == nil }

    func featureReason(_ id: String) -> TrainerTextToken? {
        if let issue = unavailableReason(.setFeature) { return issue }
        guard connected else { return connectionDetailText }
        return available.contains(id) ? nil : .init(key: "daveTheDiver.live.waiting")
    }

    func toggle(_ feature: TrainerCheatDefinition) {
        guard featureReason(feature.id) == nil else { return }
        send(.setFeature, operation: feature.label.rawKey,
             params: ["feature": feature.id, "enabled": !active.contains(feature.id)])
    }

    private func send(_ command: DaveTheDiverCommand, operation: String,
                      params: [String: Any] = [:], completion: (() -> Void)? = nil) {
        let observation = services.targetObservation
        services.session.send(command, connected: connected, params: params, operation: operation,
                              announceSuccess: false, completion: { [weak self] success in
            defer { completion?() }
            guard let self, !success, observation == services.targetObservation else { return }
            if backendStatus.errorCode == "not_ready" {
                refreshFromHost()
            } else {
                clearLive()
            }
        })
    }

    func unavailableReason(_ command: DaveTheDiverCommand) -> TrainerTextToken? {
        if restartRequired && command.requiresTrustedTarget(connected: connected) {
            return TrainerTextToken(key: "daveTheDiver.live.restart")
        }
        return backendStatus.admissionIssue(for: command, connected: connected)
            ?? (backendStatus.busy ? TrainerTextToken(key: "daveTheDiver.action.busy") : nil)
    }

    func refreshFromHost() {
        // Startup, activation and process discovery may arrive in one turn.
        // A replacement launch still needs its own observation.
        let target = services.targetObservation
        guard refreshing?.target != target else { return }
        let id = UUID()
        refreshing = (id, target)
        services.session.send(
            DaveTheDiverCommand.status, connected: connected, operation: "host.refreshStatus",
            coalesceKey: DaveTheDiverCommand.status.rawValue, announceSuccess: false,
            completion: { [weak self] success in
                guard let self, refreshing?.id == id else { return }
                refreshing = nil
                if !success && services.targetObservation == target { sources = [] }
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
        if let present = payload["liveAvailable"] as? Bool,
           let attached = payload["connected"] as? Bool {
            if present || payload["pid"] != nil {
                guard gameRunning, let pid = payload["pid"] as? Int,
                      let observed = services.targetObservation.processIdentifier,
                      pid == Int(observed) else { return }
            }
            restartRequired = payload["liveRestartRequired"] as? Bool == true
            directState = payload["directState"] as? String ?? "absent"
            liveAvailable = present
            connected = present && attached
            available = connected ? Set(payload["available"] as? [String] ?? []) : []
            active = connected ? Set(payload["active"] as? [String] ?? []).intersection(available) : []
        }
        let diagnostics = payload["diagnostics"] as? [String: Any]
        if let rows = (payload["saveSources"] ?? diagnostics?["checks"]) as? [[String: Any]] {
            sources = rows.compactMap(TrainerDiagnosticCheck.decode)
        }
    }
}
