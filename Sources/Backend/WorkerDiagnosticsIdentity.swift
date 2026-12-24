/// Diagnostics reports are self-identifying even after the RPC envelope has
/// been discarded by the Host exporter. Use the same generated identity and
/// product version as the Worker hello response; keep the module's report
/// structure and observation fields unchanged.
struct WorkerDiagnosticsIdentity {
    let gameID: String
    let protocolVersion: Int
    let moduleProtocolVersion: Int
    let backendVersion: String

    init(_ identity: BackendProtocolExpectation = WorkerConfiguration.identity) {
        gameID = identity.gameID
        protocolVersion = identity.hostProtocolVersion
        moduleProtocolVersion = identity.moduleProtocolVersion
        backendVersion = WorkerConfiguration.backendVersion
    }

    func add(to report: inout [String: Any]) {
        report["gameID"] = gameID
        report["protocolVersion"] = protocolVersion
        report["moduleProtocolVersion"] = moduleProtocolVersion
        report["backendVersion"] = backendVersion
    }
}

/// A typed, nested report keeps existing checks/state intact and adds the same
/// metadata fields as the legacy mixed diagnostics path.
struct IdentifiedWorkerDiagnosticReport<State: Codable>: Codable {
    let checks: [BackendDiagnosticCheck]
    let state: State
    let gameID: String
    let protocolVersion: Int
    let moduleProtocolVersion: Int
    let backendVersion: String

    init(checks: [BackendDiagnosticCheck], state: State, identity: BackendProtocolExpectation) {
        self.checks = checks
        self.state = state
        let metadata = WorkerDiagnosticsIdentity(identity)
        gameID = metadata.gameID
        protocolVersion = metadata.protocolVersion
        moduleProtocolVersion = metadata.moduleProtocolVersion
        backendVersion = metadata.backendVersion
    }
}
