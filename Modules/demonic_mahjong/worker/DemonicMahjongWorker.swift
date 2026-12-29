import Foundation

typealias SelectedWorkerAdapter = DemonicMahjongWorker

final class DemonicMahjongWorker: WorkerAdapter {
    private let page: WorkbenchState
    private let target: DemonicMahjongTarget
    private let session: DemonicMahjongSession
    private let saves: WorkerSave<DemonicMahjongSaveCodec>

    init(dataDirectory: URL) throws {
        let manifestURL = WorkerConfiguration.manifestURL
        target = try DemonicMahjongTarget(manifestURL: manifestURL, dataDirectory: dataDirectory)
        session = DemonicMahjongSession(target: target, dataDirectory: dataDirectory)
        saves = try WorkerSave(dataDirectory: dataDirectory, codec: DemonicMahjongSaveCodec(), provider: DemonicMahjongSaveProvider())
        let resource = manifestURL.deletingLastPathComponent()
            .appendingPathComponent("planned-state.json")
        page = try JSONDecoder().decode(WorkbenchState.self, from: Data(contentsOf: resource))
    }

    static func helper(_ mode: String) -> Int32 {
        mode == MahjongDirectBootstrap.mode ? MahjongDirectBootstrap.serve() : 64
    }

    func close() { session.close(); saves.editor.close() }

    private func reply(_ observation: DemonicMahjongSession.Observation) -> TypedWorkerReply<WorkbenchReport> {
        let (state, native, scope) = observation
        var observed = page
        observed.connected = native?.runtimeReady == true
        observed.status = .init("demonicMahjong.status." + (observed.connected ? "connected" : state.rawValue))
        observed.gameVersion = state == .verified ? target.version : nil
        observed.connectionMode = .attachable
        var issues: [String: WorkbenchState.Text] = [:]
        if state != .verified {
            issues["connect"] = .init("demonicMahjong.status." + state.rawValue)
        }
        if state == .absent && !target.launchAvailable() {
            issues["launch"] = .init("demonicMahjong.status.notInstalled")
        }
        observed.sessionIssues = issues.isEmpty ? nil : issues
        let availability = state == .absent ? target.maintenanceAvailability() : (prepare: false, restore: false)
        for (id, enabled) in [("prepare", availability.prepare), ("restore", availability.restore)] {
            observed.controls[id] = .init(issue: enabled ? nil : .init("demonicMahjong.status.maintenanceUnavailable"))
        }
        return TypedWorkerReply(body: WorkbenchReport(workbench: observed), target: scope)
    }

    func response(_ request: WorkerInvocation) throws -> any WorkerResponse {
        if request.command.hasPrefix("core.save.") {
            return try saves.service.managementReply(request.command, fields: request.params)
        }
        if request.command.hasPrefix("save_editor_"), SelectedWorkerCommand(rawValue: request.command) != nil {
            return WorkerReply(try saves.dispatch(request.command, params: request.moduleParameters())).wireResponse
        }
        guard request.params.isEmpty || request.command == SelectedWorkerCommand.planned.rawValue else {
            throw WorkerFailure.invalid("Unsupported command parameters")
        }
        switch SelectedWorkerCommand(rawValue: request.command) {
        case .status: return reply(try session.status())
        case .launch:
            try target.launch()
            return reply((.unknown, nil, .observation))
        case .connect:
            return reply(try session.connect(until: request.replyDeadline(timeout: SelectedWorkerCommand.connect.timeout)))
        case .prepare, .restore:
            try target.prepare(restore: request.command == SelectedWorkerCommand.restore.rawValue)
            session.close()
            return reply((target.discover().0, nil, .observation))
        case .disconnect:
            try session.disconnect()
            return reply((target.discover().0, nil, .observation))
        case .localDisconnect:
            session.close()
            return reply((.unknown, nil, .independent))
        case .planned: throw WorkerFailure("not_implemented", "demonicMahjong.issue.planned")
        default: throw WorkerFailure.invalid("Unknown command")
        }
    }
}
