import Foundation

/// Test link only. The coordinator owns the Intel child, supplies its fixed
/// start signal and releases the existing one-shot fixture when it is ready.
enum HadesWorkerRuntime {
    static func direct(_ target: BackendTarget, game: UUID) throws -> any HadesDirectMailbox {
        let module = WorkerConfiguration.manifestURL.deletingLastPathComponent()
        return try HadesResidentMailbox(target, game: game, module: module) { request in
            let home = URL(fileURLWithPath: ProcessInfo.processInfo.environment["HOME"]!)
            var frame = try JSONSerialization.data(withJSONObject: ["id": request.id, "mode": "held"])
            frame.append(10)
            return try MailboxBootstrapChild().exchange(request, frame: frame) { child in
                child.executableURL = home.appendingPathComponent("Child")
                child.currentDirectoryURL = home
                try child.run()
            } stillCurrent: {
                ProcessLifetime.identify(target.lifetime.pid)?.same(target.lifetime) == true
            }
        }
    }

    static func launch(_ url: URL) throws { preconditionFailure("The owned peer is already running") }
}
