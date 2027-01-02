import Foundation

typealias SelectedWorkerAdapter = VampireSurvivorsWorker

final class VampireSurvivorsWorker: WorkerAdapter {
    private let target: VampireSurvivorsTarget
    private let session: VampireSurvivorsSession
    private let saves: WorkerSave<VampireSurvivorsSaveCodec>
    private let profiles: VampireSurvivorsProfiles
    private let catalog: VampireSurvivorsCatalog
    private let diagnostics = WorkerDiagnosticsReport()
    private var errorState: WorkerErrorObservation?

    init(dataDirectory: URL) throws {
        let manifestURL = WorkerConfiguration.manifestURL
        target = try VampireSurvivorsTarget(manifestURL: manifestURL, dataDirectory: dataDirectory)
        session = VampireSurvivorsSession(target: target, dataDirectory: dataDirectory)
        profiles = VampireSurvivorsProfiles(dataDirectory: dataDirectory)
        catalog = try VampireSurvivorsCatalog.load(nextTo: manifestURL)
        saves = try WorkerSave(dataDirectory: dataDirectory,
            codec: VampireSurvivorsSaveCodec(catalog: catalog),
            provider: VampireSurvivorsSaveProvider())
    }

    static func helper(_ mode: String) -> Int32 {
        VampireSurvivorsSession.bootstrap.serve(mode)
    }

    func configureSessionIdentity(_ identity: BackendProtocolExpectation) {
        diagnostics.configure(identity: identity)
    }

    func close() {
        session.close()
        saves.editor.close()
    }

    func recoverOutcome(requestID: String) throws -> Bool {
        errorState = nil
        session.resetErrorObservation()
        return try session.recoverOutcome(requestID: requestID)
    }

    func stateForError() -> WorkerErrorObservation? {
        defer { errorState = nil }
        return errorState
    }

    private struct WorkbenchEnvelope: Codable {
        let state: WorkbenchState
        let feedback: String?
        private enum Keys: String, CodingKey { case shortcutFeedback }

        init(_ state: WorkbenchState, feedback: WorkbenchState.ShortcutFeedback?) {
            self.state = state
            self.feedback = feedback?.rawValue
        }

        init(from decoder: Decoder) throws {
            state = try WorkbenchState(from: decoder)
            feedback = try decoder.container(keyedBy: Keys.self).decodeIfPresent(String.self, forKey: .shortcutFeedback)
        }

        func encode(to encoder: Encoder) throws {
            try state.encode(to: encoder)
            var extra = encoder.container(keyedBy: Keys.self)
            try extra.encodeIfPresent(feedback, forKey: .shortcutFeedback)
        }
    }

    private struct ReplyBody: Codable {
        let workbench: WorkbenchEnvelope
        var profiles: BackendValue? = nil
        var shortcuts: BackendValue? = nil
    }

    private func reply(_ observation: VampireSurvivorsSession.Observation,
                       notice: WorkbenchState.ReceiptNotice? = nil,
                       shortcutFeedback: WorkbenchState.ShortcutFeedback? = nil,
                       profilesPayload: BackendValue? = nil,
                       shortcutsPayload: BackendValue? = nil) -> TypedWorkerReply<ReplyBody> {
        let (state, native, scope) = observation
        var observed = WorkbenchState(connected: false, controls: [:])
        observed.notice = notice
        observed.connected = native?.runtimeReady == true
        observed.status = .init("vampireSurvivors.status." + (observed.connected ? "connected" : state.rawValue))
        observed.gameVersion = state == .verified ? target.version : nil
        observed.connectionMode = .attachable

        var issues: [String: WorkbenchState.Text] = [:]
        if state != .verified {
            issues["connect"] = .init("vampireSurvivors.status." + state.rawValue)
        }
        if state == .absent && !target.launchAvailable() {
            issues["launch"] = .init("vampireSurvivors.status.notInstalled")
        }
        observed.sessionIssues = issues.isEmpty ? nil : issues
        let unsupported = target.unsupportedBuild(state)
        observed.currentIssues = unsupported.map {
            [.unsupportedGame("vampireSurvivors.status.incompatible", installed: $0)]
        }

        VampireSurvivorsProjection.project(&observed, status: native, writable: session.mutationReady, catalog: catalog)
        session.desiredSettings.project(&observed, status: native)
        observed.settings = session.desiredSettings.fields
        if observed.connected && session.hasRestorableSettings(native) {
            observed.waiting = true
        }

        let availability = state == .absent && unsupported == nil ? target.maintenanceAvailability() : (prepare: false, restore: false)
        for (id, enabled) in [("prepare", availability.prepare), ("restore", availability.restore)] {
            observed.controls[id] = .init(issue: enabled ? nil : .init("vampireSurvivors.status.maintenanceUnavailable"))
        }

        return TypedWorkerReply(
            body: ReplyBody(
                workbench: WorkbenchEnvelope(observed, feedback: shortcutFeedback),
                profiles: profilesPayload,
                shortcuts: shortcutsPayload
            ),
            target: scope
        )
    }

    func response(_ request: WorkerInvocation) throws -> any WorkerResponse {
        errorState = nil
        session.resetErrorObservation()
        do {
            return try dispatch(request)
        } catch let failure as WorkerFailure {
            if let observation = session.refusalObservation, !failure.outcomeUnknown {
                let report = reply(observation, notice: .init(text: .init(failure.presentation,
                    arguments: failure.presentationArguments), tone: .warning))
                if let data = try? JSONEncoder().encode(report.body),
                   let fields = try? JSONDecoder().decode(BackendFields.self, from: data) {
                    errorState = .init(fields: fields, target: report.target)
                }
            }
            throw failure
        }
    }

    private func dispatch(_ request: WorkerInvocation) throws -> any WorkerResponse {
        if request.command.hasPrefix("core.save.") {
            return try saves.service.managementReply(request.command, fields: request.params)
        }
        if request.command.hasPrefix("save_editor_"), SelectedWorkerCommand(rawValue: request.command) != nil {
            return WorkerReply(try saves.dispatch(request.command, params: request.moduleParameters())).wireResponse
        }
        guard let command = SelectedWorkerCommand(rawValue: request.command) else {
            throw WorkerFailure.invalid("Unknown command")
        }

        switch command {
        case .listProfiles, .saveProfile, .loadProfile, .deleteProfile, .manageNewerProfile:
            return try handleProfile(command, request: request)
        case .status, .diagnostics, .launch, .connect, .disconnect, .localDisconnect,
             .prepare, .restore, .disableAll, .localDisableAll, .quit, .localQuit:
            guard request.params.isEmpty else { throw WorkerFailure.invalid("Unsupported command parameters") }
        default:
            break
        }

        if let delta = try VampireSurvivorsSettings.delta(command: command.rawValue, fields: request.params) {
            let deadline = request.replyDeadline(timeout: command.timeout)
            let observation = try session.setPreference(delta, method: command.rawValue, requestID: request.id, until: deadline)
            let live = observation.1.flatMap { $0.runtimeReady ? delta.key.effectivePoints($0) : nil }
            let feedback: WorkbenchState.ShortcutFeedback? = if delta.key.boolean {
                if delta.points == 0 { live == 1 ? .unconfirmed : .disabled }
                else { live == 1 ? .enabled : .deferred }
            } else {
                live == delta.points ? nil : .deferred
            }
            return reply(observation, shortcutFeedback: feedback)
        }

        switch command {
        case .status:
            return reply(try session.status())
        case .diagnostics:
            return diagnose()
        case .launch:
            try target.launch()
            return reply((.unknown, nil, .observation))
        case .connect:
            let deadline = request.replyDeadline(timeout: command.timeout)
            let obs = try session.connect(until: deadline)
            return reply(try session.applyPendingSettings(after: obs, requestID: request.id, until: deadline))
        case .prepare, .restore:
            try target.prepare(restore: command == .restore)
            session.close()
            return reply((target.independentStatus(), nil, .observation), shortcutFeedback: .completed)
        case .disconnect, .quit:
            let scope = try session.disconnect(requestID: request.id,
                until: request.replyDeadline(timeout: command.timeout), resetDesired: command == .quit)
            return reply((target.independentStatus(), nil, scope))
        case .localDisconnect, .localDisableAll, .localQuit:
            return reply(session.localCleanup(resetDesired: command != .localDisconnect),
                         shortcutFeedback: command == .localDisableAll ? .unconfirmed : nil)
        case .restoreSettings:
            return reply(try session.restoreSettings(request.params))
        case .disableAll:
            let obs = try session.disableAll(requestID: request.id, until: request.replyDeadline(timeout: command.timeout))
            let fb: WorkbenchState.ShortcutFeedback = obs.1?.runtimeReady == true
                ? (session.desiredSettings.isSatisfied(status: obs.1!) ? .disabled : .unconfirmed) : .deferred
            return reply(obs, shortcutFeedback: fb)
        default:
            let edit = try VampireSurvivorsRequest(command, params: request.params, catalog: catalog)
            return reply(try session.mutate(edit, requestID: request.id,
                                            until: request.replyDeadline(timeout: command.timeout)), shortcutFeedback: .completed)
        }
    }

    private func handleProfile(_ command: SelectedWorkerCommand, request: WorkerInvocation) throws -> any WorkerResponse {
        let action: ProfileCommandAction
        switch command {
        case .listProfiles: action = .list
        case .saveProfile: action = .save
        case .loadProfile: action = .load
        case .deleteProfile: action = .delete
        case .manageNewerProfile: action = .manageNewer
        default: throw WorkerFailure.invalid("Invalid profile command")
        }
        let (result, loaded) = try profiles.run(action, params: request.moduleParameters(),
                                                current: session.desiredSettings)
        guard action == .load, let loaded else {
            return WorkerReply(result).wireResponse
        }
        let deadline = request.replyDeadline(timeout: command.timeout)
        let obs = try session.loadPreferences(loaded, requestID: request.id, until: deadline)
        let profilesVal = try result["profiles"].map(BackendValue.init)
        let shortcutsVal = try result["shortcuts"].map(BackendValue.init)
        return reply(obs, profilesPayload: profilesVal, shortcutsPayload: shortcutsVal)
    }

    private func diagnose() -> any WorkerResponse {
        let (state, native, scope) = session.passiveObservation()
        let connected = native?.runtimeReady == true
        var checks: [[String: Any]] = [[
            "id": "game", "name": "vampireSurvivors.diagnostics.game",
            "ok": connected || state == .verified || state == .absent,
            "detail": "vampireSurvivors.status." + (connected ? "connected" : state.rawValue),
        ]]
        for (name, count) in [("profiles", try? profiles.count()), ("saves", try? saves.service.resolve().count)] {
            let key = "vampireSurvivors.diagnostics." + name
            checks.append(["id": name, "name": key, "ok": count != nil,
                           "detail": count == nil ? "vampireSurvivors.diagnostics.unreadable" : key + ".count",
                           "detailArguments": count.map { [String($0)] } ?? []])
        }
        return WorkerReply(["diagnostics": diagnostics.make(checks: checks, state: [
            "runtime": connected ? "connected" : state.rawValue,
            "connected": connected,
            "preparation": target.preparationState(),
            "settings": session.desiredSettings.fields.mapValues(\.foundation),
        ])], scope: scope).wireResponse
    }
}
