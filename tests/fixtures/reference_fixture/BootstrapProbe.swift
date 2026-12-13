// Appended only to the restart test's disposable Reference module.
extension ReplayAdapter {
    private func probeChild(_ mode: String, owner: Session.Binding) throws -> WorkerReply {
        // A simulated target replacement must survive an actual backend restart.
        try BackendFiles.write(JSONEncoder().encode(target), to: file)
        let home = URL(fileURLWithPath: ProcessInfo.processInfo.environment["HOME"]!)
        let budget: Duration = ["late", "held-output", "stalled-exit"].contains(mode) ? .milliseconds(600) : .seconds(4)
        let start = ContinuousClock.now
        var current = owner.lifetime
        func terminationMask() -> Int32 {
            var mask = sigset_t()
            precondition(pthread_sigmask(SIG_BLOCK, nil, &mask) == 0)
            return sigismember(&mask, SIGTERM)
        }
        let mask = terminationMask()
        var id = ""
        let outcome: String
        do {
            let result = try session.bootstrapMailbox(owner, method: "bootstrap", socketPath: "/unused",
                deadline: start.advanced(by: budget), definiteRefusals: ["unsupported"],
                current: { current }) { request in
                precondition(id.isEmpty)
                id = request.id
                var frame = try JSONSerialization.data(withJSONObject: ["id": id, "mode": mode])
                frame.append(10)
                let reply = try child.exchange(request, frame: frame) { task in
                    let name = mode == "missing" ? "absent" : "OwnedBootstrap"
                    task.executableURL = home.deletingLastPathComponent().appendingPathComponent(name)
                    task.currentDirectoryURL = home
                    task.environment = [:]
                    try task.run()
                } stillCurrent: {
                    mode != "cancel" && self.session.binding == owner
                }
                if mode == "replaced" {
                    current = ProcessLifetime(pid: current.pid, identity: "other-lifetime")
                }
                return reply
            }
            switch result {
            case .notSent: outcome = "notSent"
            case .refused("unsupported"): outcome = "refused"
            case .refused: fatalError("unexpected refusal")
            case .released: outcome = "released"
            case .unknown: outcome = "unknown"
            }
        } catch RecoveryFailure.unknown {
            precondition(id.isEmpty)
            outcome = "blocked"
        }
        precondition(terminationMask() == mask)
        precondition(start.duration(to: .now) < budget + .seconds(1))
        // Independent test watchdog: the owner must retire even a stalled child.
        let end = ContinuousClock.now.advanced(by: .seconds(2))
        while child.running && ContinuousClock.now < end { Thread.sleep(forTimeInterval: 0.005) }
        precondition(!child.running)
        return WorkerReply(["bootstrap": outcome, "id": id, "ready": session.ready,
                            "recovery": try journal.describe() as Any])
    }
}
