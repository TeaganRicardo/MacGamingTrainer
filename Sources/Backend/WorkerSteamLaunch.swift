import Foundation

/// The one way a Worker starts its game. Steam runs whichever build is
/// installed. Compatibility is checked when something attaches, not here.
struct WorkerSteamLaunch {
    private let url: URL?
    private let running: () throws -> Bool
    private let openURL: (URL) throws -> Void

    init(manifest: [String: Any], probe: BackendTargetProbe, openURL: @escaping (URL) throws -> Void = WorkerSteamLaunch.run) {
        let appID = manifest["steamAppId"] as? String ?? ""
        let digits = !appID.isEmpty && appID.utf8.allSatisfy { (48...57).contains($0) }
        url = digits ? URL(string: "steam://run/" + appID) : nil
        running = probe.isRunning
        self.openURL = openURL
    }

    func open() throws {
        guard let url else {
            throw WorkerFailure("operation_failed", "host.backend.error.operationFailed",
                                diagnostic: "module.json has no valid steamAppId.")
        }
        guard try !running() else {
            throw WorkerFailure("game_running", "host.backend.error.gameRunning",
                                arguments: [WorkerConfiguration.displayName])
        }
        try openURL(url)
    }

    private static func run(_ url: URL) throws {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        task.arguments = [url.absoluteString]
        task.standardInput = FileHandle.nullDevice
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        let exited = DispatchSemaphore(value: 0)
        task.terminationHandler = { _ in exited.signal() }
        try task.run()
        guard exited.wait(timeout: .now() + 10) == .success else {
            if task.isRunning { task.terminate() }
            throw WorkerFailure(
                "outcome_unknown",
                "host.backend.error.outcomeUnknown",
                diagnostic: "Steam launch was not confirmed before the deadline."
            )
        }
        guard task.terminationReason == .exit, task.terminationStatus == 0 else {
            throw WorkerFailure(
                "operation_failed",
                "host.backend.error.operationFailed",
                diagnostic: "Steam launch failed (open: \(task.terminationStatus))."
            )
        }
    }
}
