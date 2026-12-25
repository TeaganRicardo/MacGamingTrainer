import Foundation
import Observation

/// The model of every game whose workbench its pack declares. It knows no
/// game: it shows the state the Worker reports, keeps requests that are still
/// in flight, and sends the declared commands.
@Observable
final class TrainerPackModel: TrainerHostModel {
    typealias Action = GamePackWorkbench.Action

    let workbench: GamePackWorkbench
    @ObservationIgnored private let services: TrainerModuleServices
    @ObservationIgnored private let commands: TrainerCommandAdmissionTable
    @ObservationIgnored private var statusObserver: UUID?
    /// The Host announces only the first Worker. A replacement has to be asked too.
    @ObservationIgnored private var hadWorker = false
    @ObservationIgnored private var askedAfterStaleReply = false
    private var status: TrainerBackendStatus

    /// Nil until the Worker reports, and again once a report no longer applies.
    private(set) var state: WorkbenchState?
    private var unreadableState = false
    /// Changes when the readings stop describing the same Worker or game process.
    private(set) var generation: UInt64 = 0
    private var pendingToggles: [String: TrainerDesiredIntents<Bool>] = [:]
    var expandedSections: Set<String> = []
    var searchQuery = ""

    init(workbench: GamePackWorkbench, commands: TrainerCommandAdmissionTable, services: TrainerModuleServices) {
        self.workbench = workbench
        self.commands = commands
        self.services = services
        status = services.backendStatus
        statusObserver = services.session.observeStatus { [weak self] previous, current in
            guard let self else { return }
            if self.status != current { self.status = current }
            if self.hadWorker, !previous.backendAvailable, current.backendAvailable { self.refreshFromHost() }
        }
    }

    isolated deinit {
        if let statusObserver { services.session.removeStatusObserver(statusObserver) }
    }

    // MARK: Host

    var connected: Bool { state?.connected == true }
    var connectionStatus: TrainerConnectionStatus {
        if let text = state?.status { return .module(text.token) }
        return connected ? .connected : .disconnected
    }
    var connectionDetailText: TrainerTextToken { state?.detail?.token ?? statusTitle }
    var connectionMode: TrainerHostConnectionMode { workbench.session.connect == nil ? .offlineOnly : .attachable }
    var hostActionsEnabled: Bool { status.backendAvailable && status.protocolCompatible && !status.busy }
    var hostCurrentIssues: [TrainerCurrentIssue] {
        unreadableState ? [.init(id: "workbench.state", text: .init(key: "host.workbench.unreadable"))] : []
    }

    func connectFromHost(reason: TrainerHostConnectReason) {
        guard let connect = workbench.session.connect, hostActionsEnabled, issue(connect) == nil else { return }
        send(connect, operation: "host.connectGame", announceSuccess: false)
    }

    func disconnectFromHost() {
        guard let disconnect = workbench.session.disconnect, hostActionsEnabled, issue(disconnect) == nil else { return }
        send(disconnect, operation: "host.disconnectGame", announceSuccess: false)
    }

    func refreshFromHost() {
        guard hostActionsEnabled, issue(workbench.session.refresh) == nil else { return }
        send(workbench.session.refresh, operation: "host.refreshStatus", interaction: .observation, announceSuccess: false)
    }

    var disableAllIssue: TrainerTextToken? { workbench.session.disableAll.flatMap { issue($0, afterBarrier: true) } }

    func disableAll() {
        guard let action = workbench.session.disableAll, disableAllIssue == nil else { return }
        send(action, operation: "host.disableAll")
    }

    func backendDidStart() {
        hadWorker = true
        refreshFromHost()
    }
    func backendWillRestart() { retire() }
    func backendDidStop() { retire() }

    func hostTargetLifetimeChanged(observation: TrainerTargetObservation) {
        // Settings a Worker reports without the game outlive the process.
        if connected { retire() }
    }

    private func retire() {
        state = nil
        unreadableState = false
        pendingToggles = [:]
        generation &+= 1
    }

    func applyBackendPayload(_ payload: [String: Any]) {
        guard let report = payload[WorkbenchState.payloadKey] else { return }
        do {
            // Without fragments, a report that is not an object raises past `catch`.
            let data = try JSONSerialization.data(withJSONObject: report, options: [.fragmentsAllowed])
            let next = try JSONDecoder().decode(WorkbenchState.self, from: data)
            if next.connected != connected { generation &+= 1 }
            if state != next { state = next }
            unreadableState = false
            askedAfterStaleReply = false
        } catch {
            retire()
            unreadableState = true
            services.logSink.append("Unreadable workbench state: \(error)")
        }
    }

    /// A reply about an earlier process is not shown, but its command may have
    /// changed a setting. Ask once: a second stale answer means that the Host and
    /// the Worker see different processes, and asking again would never end.
    func applyStaleBackendPayload(_ payload: [String: Any]) {
        guard payload[WorkbenchState.payloadKey] != nil, !askedAfterStaleReply else { return }
        askedAfterStaleReply = true
        refreshFromHost()
    }

    func prepareForTermination(completion: @escaping () -> Void) {
        guard let quit = workbench.session.quit, status.backendAvailable, issue(quit) == nil else { completion(); return }
        send(quit, operation: "host.disableAll", announceSuccess: false) { _ in completion() }
    }

    // MARK: Controls

    /// Core answers for the Worker, target ownership and an unknown outcome.
    /// A control, its lock button, and its search result all read this.
    private func issue(_ action: Action, afterBarrier: Bool = false) -> TrainerTextToken? {
        status.admissionIssue(forCommandName: action.command, using: commands, connected: connected)
            ?? (afterBarrier && status.blocksFollowingAction ? TrainerTextToken(key: "host.workbench.busy") : nil)
    }

    /// Why a control cannot be used. A control the Worker does not report stays
    /// unavailable: Core never assumes a value for it.
    func unavailableReason(_ id: String, _ action: Action?) -> TrainerTextToken? {
        if let action, let issue = issue(action, afterBarrier: true) { return issue }
        guard let control = state?.controls[id] else { return TrainerTextToken(key: "host.workbench.notReported") }
        return control.issue?.token
    }

    func togglePresentation(_ row: GamePackWorkbench.Row) -> TrainerFeaturePresentation {
        let control = state?.controls[row.id]
        var chosen: Bool?
        if case .bool(let value)? = control?.value { chosen = value }
        return TrainerFeaturePresentation(
            acknowledged: chosen ?? false,
            pending: pendingToggles[row.id],
            // Without a reading the switch is dimmed, not shown as off.
            supported: chosen != nil,
            connected: connected,
            observedActive: control?.active == true,
            canActivate: connected,
            unavailableReason: unavailableReason(row.id, row.action)
                ?? (chosen == nil ? TrainerTextToken(key: "host.workbench.notReported") : nil)
        )
    }

    func toggle(_ row: GamePackWorkbench.Row) {
        guard case .bool(let chosen)? = state?.controls[row.id]?.value,
              unavailableReason(row.id, row.action) == nil else { return }
        let next = !(pendingToggles[row.id]?.visible ?? chosen)
        let request = TrainerDesiredIntents.enqueue(next, in: &pendingToggles[row.id], acknowledged: chosen)
        send(row.action, control: row.id, value: next, operation: row.title, interaction: .queuedEdit) { [weak self] _ in
            // The reply has been applied; only this request's entry retires.
            if let self { TrainerDesiredIntents.settle(request, in: &self.pendingToggles[row.id]) }
        }
    }

    func perform(_ row: GamePackWorkbench.Row) {
        guard unavailableReason(row.id, row.action) == nil else { return }
        send(row.action, control: row.id, operation: row.title)
    }

    func reading(_ metric: GamePackWorkbench.Metric) -> Double? {
        switch state?.controls[metric.id]?.value {
        case .integer(let value): Double(value)
        case .unsigned(let value): Double(value)
        case .real(let value) where value.isFinite: value
        default: nil
        }
    }

    func set(_ metric: GamePackWorkbench.Metric, to value: Double) {
        guard let edit = metric.edit, let current = reading(metric), value != current,
              unavailableReason(metric.id, edit.action) == nil else { return }
        send(edit.action, control: metric.id, value: Int(exactly: value) ?? value, operation: metric.title,
             interaction: .queuedEdit)
    }

    private func send(
        _ action: Action, control: String? = nil, value: Any? = nil, operation: String,
        interaction: TrainerRequestInteraction = .barrier, announceSuccess: Bool = true,
        completion: ((Bool) -> Void)? = nil
    ) {
        // The declaration wins over the Worker's own binding for the same name.
        var params = control.flatMap { state?.controls[$0]?.binding }?.mapValues(\.foundation) ?? [:]
        for (name, constant) in action.params { params[name] = constant.foundation }
        if let name = action.valueParam { params[name] = value }
        services.session.send(
            commandName: action.command, using: commands, connected: connected, params: params, operation: operation,
            interaction: interaction, announceSuccess: announceSuccess, completion: completion
        )
    }
}

private extension WorkbenchState.Text {
    var token: TrainerTextToken { TrainerTextToken(key: key, arguments: arguments ?? []) }
}

private extension GamePackWorkbench.Constant {
    var foundation: Any {
        switch self {
        case .bool(let value): value
        case .integer(let value): value
        case .string(let value): value
        }
    }
}
