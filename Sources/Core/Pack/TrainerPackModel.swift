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
    /// A run/item/profile binding changes a control's identity independently
    /// of the Worker lifetime and the other controls on the page.
    private var bindingRevisions: [String: UInt64] = [:]

    private var pendingToggles: [String: TrainerDesiredIntents<Bool>] = [:]
    var expandedSections: Set<String> = []
    var searchQuery = ""

    func controlGeneration(_ id: String) -> UInt64 {
        generation &+ (bindingRevisions[id] ?? 0)
    }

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
            var next = try JSONDecoder().decode(WorkbenchState.self, from: data)
            // Codable validates the report's structure. Retain original wire
            // values and binding parameters rather than reinterpreting them
            // through Foundation's integral-Double/negative-zero JSON spelling.
            let controls = (report as! [String: Any])["controls"] as! [String: [String: Any]]
            for (id, raw) in controls {
                if next.controls[id]!.value != nil {
                    next.controls[id]!.value = try BackendValue(raw["value"]!)
                }
                if next.controls[id]!.binding != nil {
                    next.controls[id]!.binding = try (raw["binding"] as! [String: Any]).mapValues(BackendValue.init)
                }
            }
            if next.connected != connected { generation &+= 1 }
            if let previous = state {
                for id in Set(previous.controls.keys).union(next.controls.keys) {
                    let old = previous.controls[id], new = next.controls[id]
                    if (old == nil) != (new == nil) || !WorkbenchState.Control.sameBinding(old?.binding, new?.binding) {
                        bindingRevisions[id, default: 0] &+= 1
                        pendingToggles[id] = nil
                    }
                }
            }
            if state != next { state = next }
            unreadableState = false
            askedAfterStaleReply = false
        } catch {
            invalidateReport("Unreadable workbench state: \(error)")
        }
    }

    private func invalidateReport(_ diagnostic: String) {
        retire()
        unreadableState = true
        services.logSink.append(diagnostic)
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
    func unavailableReason(_ row: GamePackWorkbench.Row) -> TrainerTextToken? {
        let hasReading: Bool
        switch row.kind {
        case .toggle:
            if case .bool(_)? = state?.controls[row.id]?.value { hasReading = true }
            else { hasReading = false }
        case .action:
            hasReading = true // Actions need a control report, not a scalar value.
        }
        return unavailableReason(row.id, row.action, hasReading: hasReading)
    }

    func unavailableReason(_ metric: GamePackWorkbench.Metric) -> TrainerTextToken? {
        if let reason = unavailableReason(metric.id, metric.edit?.action, hasReading: reading(metric) != nil) {
            return reason
        }
        if metric.edit != nil, editableReading(metric) == nil {
            return TrainerTextToken(key: "host.workbench.precision")
        }
        return nil
    }

    private func unavailableReason(_ id: String, _ action: Action?, hasReading: Bool) -> TrainerTextToken? {
        if let action, let issue = issue(action, afterBarrier: true) { return issue }
        guard let control = state?.controls[id] else { return TrainerTextToken(key: "host.workbench.notReported") }
        if let issue = control.issue { return issue.token }
        guard hasReading else { return TrainerTextToken(key: "host.workbench.notReported") }
        if let action, let binding = control.binding,
           !Set(binding.keys).isDisjoint(with: action.params.keys)
            || action.valueParam.map({ binding[$0] != nil }) == true {
            // The binding belongs to the Worker. Neither constants nor a new
            // value are allowed to replace a parameter carrying its identity.
            return TrainerTextToken(key: "host.workbench.unreadable")
        }
        return nil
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
            unavailableReason: unavailableReason(row)
        )
    }

    func toggle(_ row: GamePackWorkbench.Row, generation: UInt64) {
        guard generation == controlGeneration(row.id),
              case .bool(let chosen)? = state?.controls[row.id]?.value,
              unavailableReason(row) == nil else { return }
        let next = !(pendingToggles[row.id]?.visible ?? chosen)
        let request = TrainerDesiredIntents.enqueue(next, in: &pendingToggles[row.id], acknowledged: chosen)
        send(row.action, control: row.id, value: next, operation: row.title, interaction: .queuedEdit) { [weak self] _ in
            // The reply has been applied; only this request's entry retires.
            if let self { TrainerDesiredIntents.settle(request, in: &self.pendingToggles[row.id]) }
        }
    }

    func perform(_ row: GamePackWorkbench.Row, generation: UInt64) {
        guard generation == controlGeneration(row.id), unavailableReason(row) == nil else { return }
        send(row.action, control: row.id, operation: row.title)
    }

    func reading(_ metric: GamePackWorkbench.Metric) -> BackendValue? {
        guard let value = state?.controls[metric.id]?.value else { return nil }
        switch value {
        case .integer, .unsigned: return value
        case .real(let number) where number.isFinite: return value
        default: return nil
        }
    }

    func readingText(_ metric: GamePackWorkbench.Metric) -> String? {
        switch reading(metric) {
        case .integer(let value): String(value)
        case .unsigned(let value): String(value)
        case .real(let value): TrainerJSONNumericInput.plainNumberText(value)
        default: nil
        }
    }

    // The v1 count editor accepts only values its existing numeric grammar
    // can round-trip. Preserve an exact reported reading even when the edit
    // path cannot represent it; never silently round it through Double.
    private func editableReading(_ metric: GamePackWorkbench.Metric) -> Double? {
        guard let count = metric.edit?.count, let observed = reading(metric),
              let text = readingText(metric),
              let number = TrainerCountField.number(text, bounds: -Double.greatestFiniteMagnitude ... Double.greatestFiniteMagnitude,
                                                   whole: count.whole, locale: Locale(identifier: "en_US_POSIX")) else { return nil }
        switch observed {
        case .integer(let value) where Double(exactly: value) == number: return number
        case .unsigned(let value) where Double(exactly: value) == number: return number
        case .real(let value) where value.bitPattern == number.bitPattern: return number
        default: return nil
        }
    }

    func set(_ metric: GamePackWorkbench.Metric, to value: Double, generation: UInt64) {
        guard generation == controlGeneration(metric.id), let edit = metric.edit,
              let current = editableReading(metric), value.bitPattern != current.bitPattern,
              unavailableReason(metric) == nil else { return }
        // Keep signed zero a real wire value; an ordinary whole value retains
        // the integer representation accepted by existing pack commands.
        let parameter: Any
        if value == 0 && value.sign == .minus { parameter = value }
        else if let integer = Int(exactly: value) { parameter = integer }
        else { parameter = value }
        send(edit.action, control: metric.id, value: parameter, operation: metric.title, interaction: .queuedEdit)
    }

    private func send(
        _ action: Action, control: String? = nil, value: Any? = nil, operation: String,
        interaction: TrainerRequestInteraction = .barrier, announceSuccess: Bool = true,
        completion: ((Bool) -> Void)? = nil
    ) {
        // Admission above rejects any overlap between binding and declared parameters.
        var params = control.flatMap { state?.controls[$0]?.binding }?.mapValues(\.foundation) ?? [:]
        for (name, constant) in action.params { params[name] = constant.foundation }
        if let name = action.valueParam { params[name] = value }
        services.session.send(
            commandName: action.command, using: commands, connected: connected, params: params, operation: operation,
            interaction: interaction, announceSuccess: announceSuccess,
            reply: { [weak self] reply in
                // This callback runs even when a successful reply has no result.
                // Other session replies (hello, management, failures) are not
                // workbench commands and need not include the report.
                if reply.success, reply.isForCurrentTarget, reply.result?[WorkbenchState.payloadKey] == nil {
                    self?.invalidateReport("Workbench command \(action.command) returned no state.")
                }
            },
            completion: completion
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
