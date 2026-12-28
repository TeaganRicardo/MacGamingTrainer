import Foundation

/// observe_status reads only the current process identity and the recovery file.
/// It cannot bind a runtime, perform a resident read or acknowledge a receipt.
final class Hades2Presence {
    static func waiting(_ owner: ProcessLifetime) -> [String: Any] {
        [
            "pid": owner.pid, "connected": true, "status": "waiting", "scene": "loading",
            "hasCurrentRuntimeObservations": false, "catalogGeneration": NSNull(),
            "activeFeatures": Hades2Preferences.inactiveFeatures,
            "capabilities": Hades2Preferences.disconnectedCapabilities,
        ]
    }

    struct Snapshot {
        let owner: ProcessLifetime
        let state: [String: Any]?
        let connectionLost: Bool
        let tainted: Bool

        // A failed ACK retires the connection, not the decoded counters. An
        // unknown action alone requires restart without asserting a disconnect.
        func projected(disconnected: Bool = false) -> [String: Any]? {
            guard var state else { return nil }
            for field in Hades2Worker.actionFields { state[field] = nil }
            state["lastAction"] = nil
            if disconnected || connectionLost || tainted {
                state["connected"] = false
                state["hasCurrentRuntimeObservations"] = false
                state["scene"] = "unknown"
                state["capabilities"] = Hades2Preferences.disconnectedCapabilities
                state["activeFeatures"] = Hades2Preferences.inactiveFeatures
                for key in ["catalogGeneration", "gardenScopeToken", "facilityReason"] { state[key] = NSNull() }
                for key in ["gatheringTargets", "dormantFeatures", "featureErrors", "featureErrorPresentations"] {
                    state[key] = [String: Any]()
                }
                var support = state["featureSupport"] as? [String: Any] ?? [:]
                support["gameSpeed"] = true
                state["featureSupport"] = support
                if var diagnostics = state["runtimeDiagnostics"] as? [String: Any] {
                    diagnostics["gameSpeedMethod"] = "processTimeWarp"
                    diagnostics["gameSpeedAppliedValue"] = NSNull()
                    state["runtimeDiagnostics"] = diagnostics
                }
            }
            return state
        }
    }

    private let probe: BackendTargetProbe
    let journal: RuntimeRecoveryJournal
    private var refusedImage: ProcessLifetime?
    // Retain only the existing process observation, not an additional scan.
    // A failed probe is not positive absence or evidence of the prior target.
    private(set) var hasApplicationObservation = false
    private(set) var lastApplication: (lifetime: ProcessLifetime, bundle: URL?)?

    init(directory: URL, probe: BackendTargetProbe, refusedImage: ProcessLifetime? = nil) {
        self.probe = probe
        self.refusedImage = refusedImage
        journal = RuntimeRecoveryJournal(path: directory.appendingPathComponent("runtime-recovery.json"),
                                         codec: Hades2RecoveryJournal.format)
    }

    func recordRefusedImage(_ owner: ProcessLifetime) {
        refusedImage = owner
    }

    func clearRefusedImage(ifReplacedBy owner: ProcessLifetime?) {
        guard let refusedImage else { return }
        if let owner {
            if owner.pid != refusedImage.pid || owner.replaces(refusedImage) {
                self.refusedImage = nil
            }
        }
    }

    func recovery(observing owner: ProcessLifetime? = nil) -> [String: Any]? {
        do { return try journal.describe(observing: owner) }
        catch { return ["outcome": "unavailable", "presentation": "hades2.error.recoveryFailed"] }
    }

    func observedApplication() throws -> (lifetime: ProcessLifetime, bundle: URL?)? {
        let name = WorkerConfiguration.displayName
        hasApplicationObservation = false
        lastApplication = nil
        do {
            let observed = try probe.observedApplication()
            lastApplication = observed
            hasApplicationObservation = true
            return observed
        }
        catch let error as BackendTargetError { throw error.workerFailure }
        catch {
            let cause = error as NSError
            let code = cause.domain == NSPOSIXErrorDomain ? String(cause.code) : "error"
            throw WorkerFailure("invalid_request", "hades2.error.processQueryFailed",
                                diagnostic: "Could not query \(name): \(BackendDiagnostic.detail(for: cause))",
                                arguments: [name, code, cause.localizedDescription])
        }
    }

    func requiresImage(_ owner: ProcessLifetime?) -> Bool {
        guard let refusedImage, let owner else { return false }
        return owner.pid == refusedImage.pid && !owner.replaces(refusedImage)
    }

    func observe(_ latest: Snapshot?) throws -> WorkerReply {
        try observeSnapshot(latest).reply
    }

    func observeSnapshot(_ latest: Snapshot?) throws -> (reply: WorkerReply, matched: Bool) {
        let owner = try observedApplication()?.lifetime
        let pid = owner?.pid
        let current = latest.flatMap { owner?.same($0.owner) == true ? $0 : nil }
        var state: [String: Any] = current?.projected() ?? [
            "pid": pid as Any, "connected": false, "scene": "unknown",
            "status": pid == nil ? "not_running" : "disconnected",
            "capabilities": Hades2Preferences.disconnectedCapabilities, "hasCurrentRuntimeObservations": false,
        ]
        if let current, current.connectionLost || current.tainted { state["status"] = "restart_required" }
        if var pending = recovery(observing: owner), pending["pid"] == nil || pending["pid"] as? Int32 == pid {
            pending.removeValue(forKey: "receipt")
            state["recovery"] = pending
            if pending["outcome"] as? String != "unconfirmed" { state["status"] = "restart_required" }
        } else {
            state["recovery"] = NSNull()
        }
        state["runtimeImageRequired"] = requiresImage(owner)
        let target: [String: Any] = pid.map { ["kind": "process", "pid": $0] } ?? ["kind": "observation"]
        return (WorkerReply(state, target: target), current != nil)
    }
}
