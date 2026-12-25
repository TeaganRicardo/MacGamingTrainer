import Foundation

/// Diagnostics reports are self-identifying even after the RPC envelope has
/// been discarded by the Host exporter. Use the same generated identity and
/// pack version as the Worker hello response; keep the module's report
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

/// The canonical report is nested in a diagnostics receipt, independently of
/// any module-specific outer observation fields. Never synthesize worker
/// identity or build metadata from the Host.
final class WorkerDiagnosticsReport {
    private let supportedBuild: [String: Any]?
    private(set) var identity: BackendProtocolExpectation

    /// Capture the declaration when the adapter is created, before the
    /// handshake. An on-disk pack replacement must not relabel a live Worker.
    init(
        manifestURL: URL = WorkerConfiguration.manifestURL,
        identity: BackendProtocolExpectation = WorkerConfiguration.identity
    ) {
        let manifest = (try? Data(contentsOf: manifestURL)).flatMap { try? BackendFiles.json($0) }
        supportedBuild = manifest?["supportedBuild"] as? [String: Any]
        self.identity = identity
    }

    func configure(identity: BackendProtocolExpectation) {
        self.identity = identity
    }

    func make(checks: [[String: Any]], state: [String: Any], additional: [String: Any] = [:]) -> [String: Any] {
        var report = additional
        WorkerDiagnosticsIdentity(identity).add(to: &report)
        report["schemaVersion"] = 1
        report["checks"] = checks
        report["state"] = state
        report["passed"] = checks.filter { $0["ok"] as? Bool == true }.count
        report["total"] = checks.count
        report["generatedAt"] = Date().ISO8601Format()
        if let supportedBuild { report["supportedBuild"] = supportedBuild }
        else { report["supportedBuild"] = NSNull() }
        return report
    }

    // Presentation is additive to raw diagnostic evidence: exported original
    // values remain exact and the Host renders these typed arguments itself.
    static func presentation(_ key: String, _ arguments: [[String: Any]]) -> [String: Any] {
        ["key": key, "arguments": arguments]
    }
    static func factor(_ value: Double) -> [String: Any] { ["kind": "factor", "number": value] }
    static func text(_ value: String) -> [String: Any] { ["kind": "text", "text": value] }
    static func localized(_ key: String) -> [String: Any] { ["kind": "localized", "text": key] }
}
