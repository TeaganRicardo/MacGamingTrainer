import Foundation
import Observation

/// The model of every game whose workbench its pack declares. It knows no
/// game: it shows the state the Worker reports, keeps requests that are still
/// in flight, and sends the declared commands.
@Observable
final class TrainerPackModel: TrainerHostModel {
    typealias Action = GamePackWorkbench.Action
    typealias Row = GamePackWorkbench.Row
    typealias Metric = GamePackWorkbench.Metric

    let workbench: GamePackWorkbench
    @ObservationIgnored let services: TrainerModuleServices
    @ObservationIgnored let commands: TrainerCommandAdmissionTable
    @ObservationIgnored private var statusObserver: UUID?
    /// The Host announces only the first Worker. A replacement has to be asked too.
    @ObservationIgnored private var hadWorker = false
    @ObservationIgnored private var askedAfterStaleReply = false
    /// Nil for a pack that works offline only.
    @ObservationIgnored let lifecycle: TrainerWorkerLifecycleSource?
    @ObservationIgnored var following = TrainerPackFollowing()
    /// The last settings a Worker reported, for the one that replaces it.
    @ObservationIgnored private var settings: BackendFields?
    private(set) var status: TrainerBackendStatus

    /// Nil until the Worker reports, and again once a report no longer applies.
    private(set) var state: WorkbenchState?
    private var unreadableState = false
    /// Changes when the readings stop describing the same Worker, game process or profile.
    private(set) var generation: UInt64 = 0
    /// A run/item/profile binding changes a control's identity independently
    /// of the Worker lifetime and the other controls on the page.
    private var bindingRevisions: [String: UInt64] = [:]

    private var pendingToggles: [String: TrainerDesiredIntents<Bool>] = [:]
    /// What the player picked or typed for an input and has not sent, by input ID.
    var drafts: [String: String] = [:]
    var inputRevisions: [String: UInt64] = [:]
    var adjustedInputs: Set<String> = []
    var retainedChoiceValues: [String: String] = [:]
    var reviewedAdjustments: Set<String> = []
    /// What the player typed in a panel's search field, by the ID of the input it narrows.
    var searches: [String: Search] = [:]
    var expandedSections: Set<String> = []
    var searchQuery = ""

    func controlGeneration(_ id: String) -> UInt64 {
        generation &+ (bindingRevisions[id] ?? 0)
    }

    var management = TrainerPackManagement()

    /// A process can start and stop without ever connecting. Keep unrelated offline drafts.
    func retireMaintenance() {
        cancelMaintenance()
        for entry in workbench.management?.maintenance ?? [] {
            bindingRevisions[entry.id, default: 0] &+= 1
        }
    }

    var shortcuts: TrainerPackShortcuts
    var shortcutSettingsPresented = false
    private(set) var shortcutRegistrationFailure: TrainerHotkeyRegistrationFailure?
    @ObservationIgnored private(set) lazy var hotkeys = services.makeHotkeys(registrationChanged: { [weak self] in
        self?.shortcutRegistrationFailure = $0
    }) { [weak self] in self?.performShortcut($0) }

    init(workbench: GamePackWorkbench, commands: TrainerCommandAdmissionTable, services: TrainerModuleServices,
         defaults: UserDefaults) {
        self.workbench = workbench
        self.commands = commands
        self.services = services
        shortcuts = TrainerPackShortcuts(workbench, gameID: services.descriptor.id, defaults: defaults)
        status = services.backendStatus
        // A Worker with a declared workbench gets every process ID, and tells replaced games apart itself.
        lifecycle = workbench.session.connect.map { _ in
            TrainerWorkerLifecycleSource(session: services.session, preserveTargetPID: true)
        }
        statusObserver = services.session.observeStatus { [weak self] previous, current in
            guard let self else { return }
            let speedWasAdmitted = self.admitsSpeed
            if self.status != current { self.status = current }
            if speedWasAdmitted, !self.admitsSpeed { self.hotkeys.invalidateHeldPresses() }
            if self.hadWorker, !previous.backendAvailable, current.backendAvailable { self.restoreAndRefresh() }
            if !current.busy { self.askAfterSignal() }
        }
        followGame()
        installShortcuts()
    }

    isolated deinit {
        stopFollowing()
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
        guard let connect = workbench.session.connect, !following.ending, hostActionsEnabled, issue(connect) == nil else { return }
        if reason == .manual { following.disconnected = nil }
        // macOS can report a launch late, after the player has connected and disconnected.
        if isHeld { return }
        send(connect, operation: "host.connectGame", announceSuccess: false)
    }

    func disconnectFromHost() {
        guard let disconnect = workbench.session.disconnect, hostActionsEnabled, issue(disconnect) == nil else { return }
        following.disconnected = .init(process: services.targetObservation.processIdentifier)
        send(disconnect, operation: "host.disconnectGame", announceSuccess: false)
    }

    /// The Host refuses a second launch while the first one is under way.
    var launchActionFromHost: (@MainActor () -> Void)? {
        guard let launch = workbench.session.launch else { return nil }
        return { [weak self] in
            guard let self, !self.following.ending, self.hostActionsEnabled, self.issue(launch) == nil else { return }
            self.services.launchGame { finished in
                self.following.disconnected = nil
                self.send(launch, operation: "host.launchGame", announceSuccess: false) { [weak self] success in
                    finished(success)
                    self?.searchForLaunchedGame()
                }
            }
        }
    }

    /// Says why the card's button cannot work now. Otherwise the Host's own button applies.
    var primaryConnectionAction: TrainerHostPrimaryActionState? {
        let session = workbench.session
        if waiting, !connected, !isHeld, services.targetObservation.isRunning {
            return .unavailable(title: statusTitle, reason: connectionDetailText)
        }
        let (action, title): (Action?, String) = connected ? (session.disconnect, "host.disconnectGame")
            : session.launch == nil || services.targetObservation.isRunning ? (session.connect, "host.connectGame")
            : (session.launch, "host.launchGame")
        guard let action, let reason = issue(action) else { return nil }
        return .unavailable(title: .init(key: title), reason: reason)
    }

    /// While another App owns the game, the Host uses a refresh to ask for it again.
    var canRefreshFromHost: Bool { hostActionsEnabled && (status.targetOwnershipIssue != nil || refreshIssue == nil) }
    var refreshIssue: TrainerTextToken? { issue(workbench.session.refresh, afterBarrier: true) }

    func refreshFromHost() {
        if hostActionsEnabled { refresh() }
    }

    /// Waits behind the requests already sent.
    func refresh() {
        guard !following.ending, !connectAgain(), issue(workbench.session.refresh) == nil else { return }
        send(workbench.session.refresh, operation: "host.refreshStatus", interaction: .observation, announceSuccess: false)
    }

    var disableAllIssue: TrainerTextToken? { workbench.session.disableAll.flatMap { issue($0, afterBarrier: true) } }

    func disableAll() { disableAll(completion: nil) }

    func disableAll(reply: ((BackendReply) -> Void)? = nil, failed: ((BackendFailure) -> Void)? = nil, completion: ((Bool) -> Void)?) {
        guard let action = workbench.session.disableAll, disableAllIssue == nil else { completion?(false); return }
        send(action, operation: "host.disableAll", reply: reply, failed: failed, completion: completion)
    }

    /// Only a new Worker needs the settings, and before anything else.
    private func restoreAndRefresh() {
        guard !following.ending, hostActionsEnabled else { return }
        if let settings, let restore = workbench.session.restore, issue(restore) == nil {
            send(restore, with: settings, operation: "host.refreshStatus", interaction: .observation, announceSuccess: false)
        }
        refresh()
    }

    func backendDidStart() {
        hadWorker = true
        refreshFromHost()
    }
    func backendWillRestart() { retire() }
    func backendDidStop() { retire() }

    func retire() {
        state = nil
        unreadableState = false
        management.checks = []
        retireEdits()
    }

    /// The game left what the readings describe, in the same process. The Worker is still connected to it,
    /// but no reply, queued action or edit from before may reach the page or the game.
    func retireReadings() {
        services.session.invalidateTargetObservation()
        guard var state, connected || waiting else { return }
        state.controls = [:]
        state.lists = nil
        // While the game loads, the status still says so.
        if connected { state.status = nil; state.detail = nil }
        self.state = state
        management.checks = []
        retireEdits()
    }

    /// What the player has not sent, a captured action and a held shortcut belong to the readings they started from.
    func retireEdits() {
        pendingToggles = [:]
        drafts = [:]
        searches = [:]
        retireEditorDrafts()
        cancelMaintenance()
        generation &+= 1
    }

    /// Profiles and diagnostics arrive beside the state, which is applied as usual.
    func applyDecodedBackendReply(_ reply: BackendReply) -> Bool {
        applyManagementReply(reply)
        return false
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
                if let value = raw["value"] {
                    next.controls[id]!.value = try BackendValue(value)
                }
                if next.controls[id]!.selected != nil {
                    next.controls[id]!.selected = try BackendValue(raw["selected"]!)
                }
                if let report = next.controls[id]!.readback, report.value != nil {
                    let value = try BackendValue((raw["readback"] as! [String: Any])["value"]!)
                    guard report.kind == .configured, value.numberText != nil else {
                        throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "invalid reported coefficient for \(id)"))
                    }
                    next.controls[id]!.readback!.value = value
                }
                if let ceiling = raw["ceiling"] {
                    let value = try BackendValue(ceiling)
                    guard value.numberText != nil else { throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "invalid ceiling for \(id)")) }
                    next.controls[id]!.ceiling = value
                }
                if next.controls[id]!.minimum != nil {
                    let floor = try BackendValue(raw["minimum"]!)
                    guard floor.numberText != nil else {
                        throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "the minimum of \(id) is not a number"))
                    }
                    next.controls[id]!.minimum = floor
                }
                if next.controls[id]!.maximum != nil {
                    let maximum = try BackendValue(raw["maximum"]!)
                    guard maximum.numberText != nil else {
                        throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "the maximum of \(id) is not a number"))
                    }
                    next.controls[id]!.maximum = maximum
                }
                if let rawVariants = raw["variants"] as? [String: [String: Any]] {
                    for (owner, wire) in rawVariants {
                        var variant = next.controls[id]!.variants![owner]!
                        if variant.value != nil { variant.value = try BackendValue(wire["value"]!) }
                        if variant.selected != nil { variant.selected = try BackendValue(wire["selected"]!) }
                        if variant.minimum != nil { variant.minimum = try BackendValue(wire["minimum"]!) }
                        if variant.ceiling != nil { variant.ceiling = try BackendValue(wire["ceiling"]!) }
                        next.controls[id]!.variants![owner] = variant
                    }
                }
                if next.controls[id]!.binding != nil {
                    next.controls[id]!.binding = try (raw["binding"] as! [String: Any]).mapValues(BackendValue.init)
                }
            }
            if next.settings != nil {
                next.settings = try ((report as! [String: Any])["settings"] as! [String: Any]).mapValues(BackendValue.init)
            }
            try next.check(for: workbench)
            let connectedChanged = next.connected != connected
            let oldScopes = connectedChanged ? [:] : editorInputScopes()
            var retiredEditors = Set<String>()
            if connectedChanged {
                drafts = [:]
                searches = [:]
                retireEditorDrafts()
                generation &+= 1
            }
            if let previous = state {
                for id in Set(previous.controls.keys).union(next.controls.keys) {
                    let old = previous.controls[id], new = next.controls[id]
                    if (old == nil) != (new == nil) || old?.subject?.id != new?.subject?.id
                        || !WorkbenchState.Control.sameBinding(old?.binding, new?.binding)
                        || (old?.inputEnabled != false) != (new?.inputEnabled != false) {
                        // An input that goes and comes back may belong to another item, like its action.
                        if let editor = workbench.editors.first(where: { editor in
                            editor.inputs.contains(where: { $0.id == id }) || editor.rows.contains(where: { $0.id == id })
                        }) {
                            if retiredEditors.insert(editor.id).inserted {
                                for row in editor.rows {
                                    bindingRevisions[row.id, default: 0] &+= 1
                                    dropDrafts(of: row.id)
                                }
                                for input in editor.inputs where input.preference == nil {
                                    retainedChoiceValues[input.preferenceKey] = nil
                                }
                            }
                        } else {
                            let owner = workbench.rows.first { $0.inputs.contains { $0.id == id } }?.id ?? id
                            bindingRevisions[owner, default: 0] &+= 1
                            pendingToggles[owner] = nil
                            dropDrafts(of: owner)
                        }
                    }
                }
            }
            if let question = management.confirming,
               question.generation != controlGeneration(question.entry.id) || next.controls[question.entry.id]?.issue != nil {
                cancelMaintenance()
            }
            if next.waiting == true, !waiting { following.connects = true }
            settings = next.settings ?? settings
            if state != next {
                state = next
                findChoices()
                retireChangedEditorScopes(oldScopes, excluding: retiredEditors)
            }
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
        guard payload[WorkbenchState.payloadKey] != nil, following.signalled || !askedAfterStaleReply else { return }
        // A signal that retired the reply is no such disagreement. This question answers it too.
        if following.signalled { following.signalled = false } else { askedAfterStaleReply = true }
        refreshFromHost()
    }

    func prepareForTermination(completion: @escaping () -> Void) {
        guard let quit = workbench.session.quit, status.backendAvailable, issue(quit) == nil else { completion(); return }
        send(quit, operation: "host.disableAll", announceSuccess: false) { _ in completion() }
    }

    // MARK: Controls

    /// Core answers for the Worker, target ownership and an unknown outcome.
    /// A control, its lock button, its shortcut and its search result all read this.
    func issue(_ action: Action, afterBarrier: Bool = false) -> TrainerTextToken? {
        issue(action.request(connected: connected).command, afterBarrier: afterBarrier)
    }

    func issue(_ command: String, afterBarrier: Bool) -> TrainerTextToken? {
        status.admissionIssue(forCommandName: command, using: commands, connected: connected)
            ?? (afterBarrier && status.blocksFollowingAction ? .busy : nil)
    }

    /// Not whether it can be sent now: an edit in flight keeps a held shortcut alive.
    var admitsSpeed: Bool { workbench.speed.map { issue($0.action) == nil } ?? false }

    /// Why a control cannot be used. A control the Worker does not report stays
    /// unavailable: Core never assumes a value for it.
    func unavailableReason(_ id: String, _ action: Action?, inputs: [Input] = [], hasReading: Bool) -> TrainerTextToken? {
        if let action, let issue = issue(action, afterBarrier: true) { return issue }
        guard let control = state?.controls[id] else { return .notReported }
        if let issue = control.issue { return issue.token }
        guard hasReading else { return .notReported }
        if let request = action?.request(connected: connected), let binding = control.binding {
            // The binding belongs to the Worker. No constant, input or new value
            // is allowed to replace a parameter carrying its identity.
            let sent = Array(request.params.keys) + inputs.map(\.param) + [request.valueParam].compactMap { $0 }
            if sent.contains(where: { binding[$0] != nil }) { return TrainerTextToken(key: "host.workbench.unreadable") }
        }
        return nil
    }

    func unavailableReason(_ metric: Metric) -> TrainerTextToken? {
        unavailableReason(metric.id, metric.edit?.action, hasReading: reading(metric) != nil)
            ?? editReason(metric)
    }

    func unavailableReason(_ row: Row) -> TrainerTextToken? {
        let hasReading = switch row.kind {
        case .toggle: chosen(row.id) != nil
        case .percent(let percent): reading(row.id) != nil || (percent.resetsToNative && state?.controls[row.id]?.value == .null)
        case .speed: reading(row.id) != nil
        case .action, .select: true // These need a control report, not a scalar value.
        }
        if let reason = unavailableReason(row.id, row.action, inputs: row.inputs, hasReading: hasReading) { return reason }
        switch row.kind {
        case .toggle: return nil
        case .percent(let percent) where percent.resetsToNative && state?.controls[row.id]?.value == .null: return nil
        case .percent, .speed: return percentage(row)?.isEditable == true ? nil : .precision
        case .select: return choices(row.id).isEmpty ? .nothingToChoose : nil
        case .action(_, let inputs):
            if let subject = row.subjectInput {
                if let issue = selectedSubjectAction(row)?.issue { return issue.token }
                guard selectedSubjectAction(row)?.hidden != true, let input = inputs.first(where: { $0.id == subject }),
                      case .string(let selected) = value(of: input, in: row),
                      state?.controls[row.id]?.allowedSubjects?.contains(selected) == true else { return .nothingToChoose }
            }
            return inputs.lazy.compactMap {
                if self.inputOmitted($0, in: row) { return nil }
                return self.resolvedInput($0, in: row)?.issue?.token
                    ?? self.unavailableReason($0.id, nil, hasReading: true) ?? self.missingReason($0, in: row)
            }.first ?? (changesNothing(row) ? .unchanged : nil)
        }
    }

    /// Nil without a reading that a `Double` holds exactly. That is neither zero nor a default.
    func number(_ id: String) -> Double? { state?.controls[id]?.value?.number }

    private func chosen(_ id: String) -> Bool? {
        if case .bool(let value)? = state?.controls[id]?.value { value } else { nil }
    }

    func togglePresentation(_ row: Row) -> TrainerFeaturePresentation {
        togglePresentation(id: row.id, reason: unavailableReason(row))
    }

    func lockPresentation(_ lock: Metric.Lock) -> TrainerFeaturePresentation {
        togglePresentation(id: lock.id, reason: lockIssue(lock))
    }

    private func lockIssue(_ lock: Metric.Lock) -> TrainerTextToken? {
        unavailableReason(lock.id, lock.action, hasReading: chosen(lock.id) != nil)
    }

    private func togglePresentation(id: String, reason: TrainerTextToken?) -> TrainerFeaturePresentation {
        let chosen = chosen(id)
        return TrainerFeaturePresentation(
            acknowledged: chosen ?? false,
            pending: pendingToggles[id],
            // Without a reading the switch is dimmed, not shown as off.
            supported: chosen != nil,
            connected: connected,
            observedActive: state?.controls[id]?.active == true,
            dormant: state?.controls[id]?.dormant == true,
            canActivate: connected,
            unavailableReason: reason
        )
    }

    func toggle(_ row: Row, generation: UInt64, reply: ((BackendReply) -> Void)? = nil, failed: ((BackendFailure) -> Void)? = nil, completion: ((Bool) -> Void)? = nil) {
        toggle(row.id, action: row.action, title: row.title, generation: generation,
               reason: unavailableReason(row), reply: reply, failed: failed, completion: completion)
    }

    func toggle(_ lock: Metric.Lock, title: String, generation: UInt64) {
        toggle(lock.id, action: lock.action, title: title, generation: generation, reason: lockIssue(lock))
    }

    private func toggle(_ id: String, action: Action, title: String, generation: UInt64,
                        reason: TrainerTextToken?, reply: ((BackendReply) -> Void)? = nil, failed: ((BackendFailure) -> Void)? = nil, completion: ((Bool) -> Void)? = nil) {
        guard generation == controlGeneration(id), let chosen = chosen(id), reason == nil else { completion?(false); return }
        let next = !(pendingToggles[id]?.visible ?? chosen)
        let request = TrainerDesiredIntents.enqueue(next, in: &pendingToggles[id], acknowledged: chosen)
        send(action, with: binding(id), value: next, operation: title, interaction: .queuedEdit, reply: reply, failed: failed) { [weak self] success in
            // The reply has been applied; only this request's entry retires.
            if let self { TrainerDesiredIntents.settle(request, in: &self.pendingToggles[id]) }
            completion?(success)
        }
    }

    /// Send an action with its inputs. A panel keeps them, so the player can take the same item again.
    /// A confirmed action retains the original rendered intent and target.
    func perform(_ row: Row, intent: ActionIntent, generation: UInt64, keepingInputs: Bool = false,
                 confirmationTarget: TrainerTargetObservation? = nil, reply: ((BackendReply) -> Void)? = nil, failed: ((BackendFailure) -> Void)? = nil, completion: ((Bool) -> Void)? = nil) {
        if row.confirmation != nil {
            services.refreshTargetPresence()
            guard confirmationTarget == services.targetObservation else { completion?(false); return }
        }
        guard generation == controlGeneration(row.id), intent == actionIntent(row), unavailableReason(row) == nil else {
            completion?(false)
            return
        }
        if row.confirmAdjustment != nil, needsAdjustmentReview(row),
           !reviewedAdjustments.contains(row.id) {
            reviewedAdjustments.insert(row.id)
            completion?(false)
            return
        }
        var values: [String: Any] = [:]
        for input in row.inputs where !inputOmitted(input, in: row) {
            values[input.param] = value(of: input, in: row)?.foundation
        }
        reviewedAdjustments.remove(row.id)
        adjustedInputs.subtract(row.inputs.map(\.id))
        for input in row.inputs where input.retainChoice {
            if case .string(let chosen) = value(of: input, in: row) { retainedChoiceValues[input.preferenceKey] = chosen }
        }
        send(row.action, with: binding(row.id), inputs: values, operation: row.title, reply: reply, failed: failed, completion: completion)
        if !keepingInputs { dropDrafts(of: row.id) }
    }

    /// The choice may change what other controls describe, so they wait for the answer.
    func select(_ choice: String, in row: Row, generation: UInt64) {
        guard generation == controlGeneration(row.id), unavailableReason(row) == nil,
              state?.controls[row.id]?.value != .string(choice),
              choices(row.id).contains(where: { $0.id == choice && $0.isEnabled }) else { return }
        send(row.action, with: binding(row.id), value: choice, operation: row.title)
    }

    func reading(_ metric: Metric) -> BackendValue? { reading(metric.id) }
    func readingText(_ metric: Metric) -> String? { reading(metric)?.numberText }

    func reading(_ id: String) -> BackendValue? {
        guard let value = state?.controls[id]?.value, value.numberText != nil else { return nil }
        return value
    }

    /// An editor accepts only values that its own text brings back unchanged.
    /// Any other reading still shows every digit; it is never rounded through Double.
    private func editReason(_ metric: Metric) -> TrainerTextToken? {
        guard let edit = metric.edit, let value = reading(metric.id) else { return nil }
        switch edit.bounds {
        case .count(let count):
            if metric.style == .clock {
                guard let seconds = value.number, seconds.isFinite, abs(seconds) <= 999_999 else { return .precision }
            } else if !count.holds(value) { return .precision }
            return count.bounds(capacity: state?.controls[metric.id]?.capacity, floor: state?.controls[metric.id]?.minimum, ceiling: state?.controls[metric.id]?.ceiling) == nil ? .capacityTooLow : nil
        case .percent(let percent): return percent.field.reading(value)?.isEditable == true
            ? percent.floorIssue(state?.controls[metric.id]?.minimum) : .precision
        }
    }

    /// What the percentage or game speed field of a row shows.
    func percentage(_ row: Row) -> (text: String, isEditable: Bool)? {
        let field = if case .percent(let percent) = row.kind { percent.field } else { row.speedField }
        return reading(row.id).flatMap(field.reading)
    }

    func clearIssue(_ relative: Metric.Relative) -> TrainerTextToken? {
        unavailableReason(relative.clear.id, relative.clear.action, hasReading: true)
    }
    func clear(_ relative: Metric.Relative, title: String, generation: UInt64) {
        guard generation == controlGeneration(relative.clear.id), clearIssue(relative) == nil else { return }
        send(relative.clear.action, with: binding(relative.clear.id), operation: title, interaction: .queuedEdit)
    }
    func resetNative(_ row: Row, generation: UInt64, reply: ((BackendReply) -> Void)? = nil, completion: ((Bool) -> Void)? = nil) {
        guard generation == controlGeneration(row.id), case .percent(let percent) = row.kind,
              percent.resetsToNative, unavailableReason(row) == nil, state?.controls[row.id]?.value != .null else { completion?(false); return }
        send(row.action, with: binding(row.id), value: NSNull(), operation: row.title, interaction: .queuedEdit, reply: reply, completion: completion)
    }
    func pairedIssue(_ paired: GamePackWorkbench.PairedAction) -> TrainerTextToken? {
        unavailableReason(paired.id, paired.action, hasReading: true)
    }
    func performPaired(_ paired: GamePackWorkbench.PairedAction, generation: UInt64, reply: ((BackendReply) -> Void)? = nil, failed: ((BackendFailure) -> Void)? = nil, completion: ((Bool) -> Void)? = nil) {
        guard generation == controlGeneration(paired.id), pairedIssue(paired) == nil else { completion?(false); return }
        send(paired.action, with: binding(paired.id), operation: paired.button, reply: reply, failed: failed, completion: completion)
    }
    func commitPairedProbability(_ row: Row, value: BackendValue, generation: UInt64,
                                 actionGeneration: UInt64, page: TrainerGamePageVisibility?) {
        guard let paired = row.pairedAction, generation == controlGeneration(row.id),
              actionGeneration == controlGeneration(paired.id), pairedIssue(paired) == nil else { return }
        let target = services.targetObservation
        let reported = state?.controls[row.id]?.value
        if value == .null ? reported == .null : value.number != nil && reported?.number == value.number {
            performPaired(paired, generation: actionGeneration); return
        }
        var confirmed = false
        let receipt: (BackendReply) -> Void = { [weak self] reply in
            guard let self, reply.success, self.services.session.acceptsCurrentReply(reply),
                  self.services.targetObservation == target,
                  let report = reply.result?[WorkbenchState.payloadKey] as? [String: Any],
                  let controls = report["controls"] as? [String: [String: Any]],
                  let raw = controls[row.id]?["value"], let returned = try? BackendValue(raw) else { return }
            confirmed = value == .null ? returned == .null : value.number != nil && returned.number == value.number
        }
        let follow: (Bool) -> Void = { [weak self] success in
            guard success, confirmed else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, page?.isVisible != false, self.services.targetObservation == target,
                      generation == self.controlGeneration(row.id), actionGeneration == self.controlGeneration(paired.id) else { return }
                let reported = self.state?.controls[row.id]?.value
                guard value == .null ? reported == .null : value.number != nil && reported?.number == value.number else { return }
                self.performPaired(paired, generation: actionGeneration)
            }
        }
        if value == .null { resetNative(row, generation: generation, reply: receipt, completion: follow) }
        else if let number = value.number { set(row, to: number, generation: generation, reply: receipt, completion: follow) }
    }
    func multiplierIssue(_ multiplier: GamePackWorkbench.Multiplier) -> TrainerTextToken? {
        if let issue = unavailableReason(multiplier.id, multiplier.action, hasReading: reading(multiplier.id) != nil) { return issue }
        return reading(multiplier.id).flatMap(multiplier.percent.field.reading)?.isEditable == true ? nil : .precision
    }
    func setMultiplier(_ multiplier: GamePackWorkbench.Multiplier, to value: Double, title: String, generation: UInt64) {
        guard generation == controlGeneration(multiplier.id), multiplierIssue(multiplier) == nil,
              (try? multiplier.percent.field.parse(multiplier.percent.field.editable(value), locale: Locale(identifier: "en_US_POSIX"))) == value else { return }
        set(multiplier.id, multiplier.action, to: value, operation: title)
    }
    func speedReadback(_ row: Row) -> TrainerValueReadback {
        guard let control = state?.controls[row.id], reading(row.id) != nil else { return .unavailable }
        guard let report = control.readback else { return connected ? .coefficient : .setting }
        switch report.kind {
        case .setting: return .setting
        case .coefficient: return .coefficient
        case .previous: return .previous
        case .unavailable: return .unavailable
        case .configured: return .configured(reportedCoefficient: report.value.flatMap(row.speedField.reading).map { $0.text + "%" })
        }
    }

    func set(_ metric: Metric, to value: Double, generation: UInt64) {
        guard generation == controlGeneration(metric.id), let edit = metric.edit, unavailableReason(metric) == nil else { return }
        if case .count(let count) = edit.bounds,
           !count.accepts(value, capacity: state?.controls[metric.id]?.capacity, floor: state?.controls[metric.id]?.minimum, ceiling: state?.controls[metric.id]?.ceiling) { return }
        if case .percent(let percent) = edit.bounds, !percent.accepts(value, floor: state?.controls[metric.id]?.minimum) { return }
        set(metric.id, edit.action, to: value, operation: metric.title)
    }

    func maximumIssue(_ maximum: Metric.MaximumEdit) -> TrainerTextToken? {
        let control = state?.controls[maximum.id]
        if let issue = unavailableReason(maximum.id, maximum.action, hasReading: reading(maximum.id) != nil) { return issue }
        guard let value = reading(maximum.id), maximum.count.holds(value) else { return .precision }
        return maximum.count.bounds(capacity: control?.capacity, floor: control?.minimum, ceiling: control?.ceiling) == nil ? .capacityTooLow : nil
    }

    func set(_ maximum: Metric.MaximumEdit, to value: Double, title: String, generation: UInt64) {
        let control = state?.controls[maximum.id]
        guard generation == controlGeneration(maximum.id), maximumIssue(maximum) == nil,
              maximum.count.accepts(value, capacity: control?.capacity, floor: control?.minimum, ceiling: control?.ceiling) else { return }
        set(maximum.id, maximum.action, to: value, operation: title)
    }

    func set(_ row: Row, to value: Double, generation: UInt64, reply: ((BackendReply) -> Void)? = nil, failed: ((BackendFailure) -> Void)? = nil, completion: ((Bool) -> Void)? = nil) {
        guard generation == controlGeneration(row.id), unavailableReason(row) == nil else { completion?(false); return }
        if row.kind == .speed, (try? row.speedField.parse(row.speedField.editable(value), locale: Locale(identifier: "en_US_POSIX"))) != value {
            completion?(false); return
        }
        // The slider already shows the outcome of each step.
        set(row.id, row.action, to: value, operation: row.title, announceSuccess: row.kind != .speed, reply: reply, failed: failed, completion: completion)
    }

    private func set(_ id: String, _ action: Action, to value: Double, operation: String,
                     announceSuccess: Bool = true, reply: ((BackendReply) -> Void)? = nil, failed: ((BackendFailure) -> Void)? = nil, completion: ((Bool) -> Void)? = nil) {
        guard number(id)?.bitPattern != value.bitPattern else { completion?(false); return }
        send(action, with: binding(id), value: BackendValue(number: value).foundation, operation: operation,
             interaction: .queuedEdit, announceSuccess: announceSuccess, reply: reply, failed: failed, completion: completion)
    }

    func binding(_ id: String) -> BackendFields { state?.controls[id]?.binding ?? [:] }

    /// `fields` go back to the Worker as it reported them.
    func send(
        _ action: Action, with fields: BackendFields = [:], value: Any? = nil, inputs: [String: Any] = [:], operation: String,
        interaction: TrainerRequestInteraction = .barrier, announceSuccess: Bool = true,
        reply: ((BackendReply) -> Void)? = nil, failed: ((BackendFailure) -> Void)? = nil, completion: ((Bool) -> Void)? = nil
    ) {
        let request = action.request(connected: connected)
        // Admission above rejects any overlap between binding and declared parameters.
        var params = fields.mapValues(\.foundation)
        for (name, constant) in request.params { params[name] = constant.foundation }
        params.merge(inputs) { $1 }
        if let name = request.valueParam { params[name] = value }
        let connects = action == workbench.session.connect
        send(request.command, params: params, operation: operation, interaction: interaction, announceSuccess: announceSuccess, reply: reply, failed: failed) { [weak self] in
            // Its own answer already says whether the game was ready.
            if connects { self?.following.connects = false }
            completion?($0)
        }
    }

    /// Every command that reads or changes what the page shows answers with the complete state.
    func send(
        _ command: String, params: [String: Any], operation: String, interaction: TrainerRequestInteraction = .barrier,
        announceSuccess: Bool = true, reply: ((BackendReply) -> Void)? = nil, failed: ((BackendFailure) -> Void)? = nil, completion: ((Bool) -> Void)? = nil
    ) {
        let replyCallback = reply
        services.session.send(
            commandName: command, using: commands, connected: connected, params: params, operation: operation,
            interaction: interaction, announceSuccess: announceSuccess,
            reply: { [weak self] reply in
                // This callback runs even when a successful reply has no result.
                // Other session replies (hello, management, failures) are not
                // workbench commands and need not include the report.
                if reply.success, reply.isForCurrentTarget, reply.result?[WorkbenchState.payloadKey] == nil {
                    self?.invalidateReport("Workbench command \(command) returned no state.")
                }
                replyCallback?(reply)
            },
            failed: failed,
            completion: { [weak self] success in
                completion?(success)
                self?.connectIfNewlyWaiting()
            }
        )
    }
}

extension WorkbenchState.Text {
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

extension TrainerTextToken {
    static let busy = TrainerTextToken(key: "host.workbench.busy")
    static let notReported = TrainerTextToken(key: "host.workbench.notReported")
    static let precision = TrainerTextToken(key: "host.workbench.precision")
    static let capacityTooLow = TrainerTextToken(key: "host.workbench.capacityTooLow")
    fileprivate static let unchanged = TrainerTextToken(key: "host.workbench.unchanged")
    static let nothingToChoose = TrainerTextToken(key: "host.workbench.nothingToChoose")
}
