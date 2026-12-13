import Foundation

/// observe_status reads only the current process identity and the recovery file.
/// It cannot bind a runtime, perform a resident read or acknowledge a receipt.
struct Hades2Presence {
    struct Snapshot {
        let owner: ProcessLifetime
        let state: [String: Any]
    }

    private let probe: BackendTargetProbe
    private let journal: RuntimeRecoveryJournal
    private let refusedImage: ProcessLifetime?

    init(directory: URL, probe: BackendTargetProbe, refusedImage: ProcessLifetime? = nil) {
        self.probe = probe
        self.refusedImage = refusedImage
        journal = RuntimeRecoveryJournal(path: directory.appendingPathComponent("runtime-recovery.json"),
                                         codec: JournalFormat.receipts(version: 1))
    }

    func recovery(observing owner: ProcessLifetime? = nil) -> [String: Any]? {
        do { return try journal.describe(observing: owner) }
        catch { return ["outcome": "unavailable", "presentation": "hades2.error.recoveryFailed"] }
    }

    private func observedLifetime() throws -> ProcessLifetime? {
        let name = WorkerConfiguration.displayName
        do { return try probe.observedLifetime() }
        catch BackendTargetError.ambiguous {
            throw WorkerFailure("invalid_request", "hades2.error.multipleProcesses",
                                diagnostic: "检测到多个 \(name) 进程，请保留一个。", arguments: [name])
        } catch {
            let cause = error as NSError
            let code = cause.domain == NSPOSIXErrorDomain ? String(cause.code) : "error"
            throw WorkerFailure("invalid_request", "hades2.error.processQueryFailed",
                                diagnostic: "查询 \(name) 进程失败（\(code)）：\(cause.localizedDescription)",
                                arguments: [name, code, cause.localizedDescription])
        }
    }

    func observe(_ latest: Snapshot?) throws -> WorkerReply {
        let owner = try observedLifetime()
        let pid = owner?.pid
        var state: [String: Any]
        if let latest, owner?.same(latest.owner) == true {
            state = latest.state
            for field in Hades2Worker.actionFields { state[field] = nil }
            state["lastAction"] = nil
        } else {
            state = [
                "pid": pid as Any, "connected": false, "scene": "unknown",
                "status": pid == nil ? "not_running" : "disconnected",
                "capabilities": Hades2Preferences.disconnectedCapabilities, "hasCurrentRuntimeObservations": false,
            ]
        }
        if var pending = recovery(observing: owner), pending["pid"] == nil || pending["pid"] as? Int32 == pid {
            pending.removeValue(forKey: "receipt")
            state["recovery"] = pending
            state["status"] = "restart_required"
        } else {
            state["recovery"] = NSNull()
        }
        if let refusedImage, let owner {
            state["runtimeImageRequired"] = owner.pid == refusedImage.pid && !owner.replaces(refusedImage)
        } else { state["runtimeImageRequired"] = false }
        let target: [String: Any] = pid.map { ["kind": "process", "pid": $0] } ?? ["kind": "observation"]
        return WorkerReply(state, target: target)
    }
}
