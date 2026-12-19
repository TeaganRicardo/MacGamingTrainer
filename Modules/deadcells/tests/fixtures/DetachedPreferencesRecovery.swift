import Foundation

@MainActor
func checkDetachedPreferencesRecovery(executable: URL, script: URL, home: URL) {
    let log = home.appendingPathComponent("host.log")
    func wait(_ description: String, until ready: () -> Bool) {
        let deadline = Date().addingTimeInterval(8)
        while !ready() && Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
        precondition(ready(), "\(description)\n\((try? String(contentsOf: log, encoding: .utf8)) ?? "")")
    }

    let target = TrainerTargetProcessMonitor(snapshot: {
        TrainerTargetObservation(isRunning: false, launchGeneration: 0)
    })
    let process = BackendProcess(executableURL: executable, argumentsPrefix: ["-I", "-S", "-u"])
    let session = TrainerBackendSession(client: BackendClient(process: process))
    let context = TrainerGameContext<DeadCellsGameModule>(
        session: session, backendScriptURL: script,
        logSink: TrainerLogSink(url: log),
        targetMonitor: target,
        makeModel: { DeadCellsModel(services: $0, defaults: InMemoryDefaults()) }
    )
    defer { session.stop() }
    let model = context.model

    func check(_ health: Bool, _ movement: Double) {
        precondition(!model.connected && model.live == nil
                     && model.settings.infiniteHealth == health
                     && model.localMultiplier(.movementSpeed) == movement
                     && model.gameSpeed == 1
                     && !model.featurePresentation(DeadCellsCheats.infiniteHealth).active,
                     "the detached worker lost or activated an acknowledged setting")
    }

    wait("initial peer available") { model.hostActionsEnabled && !model.busy }
    check(false, 1)
    model.setInfiniteHealth(true)
    model.setLocalMultiplier(.movementSpeed, 1.75)
    wait("acknowledged desired settings") {
        !model.busy && model.settings.infiniteHealth && model.localMultiplier(.movementSpeed) == 1.75
    }
    var saved = false
    model.saveProfile("Recovery") { saved = $0 }
    wait("saved acknowledged settings as a profile") { saved && !model.busy }

    let original = session.lifecycleID
    precondition(model.setGameSpeed(2.75))
    wait("automatic peer replacement after the edit lost its reply") {
        session.lifecycleID != original && model.hostActionsEnabled && !model.busy
    }
    model.refreshFromHost()
    wait("status after automatic replacement") { !model.busy }
    check(true, 1.75)

    func restartAndRead() {
        let old = session.lifecycleID
        precondition(context.backendRestartAllowed)
        context.restartBackend()
        wait("manual peer replacement") { session.lifecycleID != old && model.hostActionsEnabled && !model.busy }
        model.refreshFromHost()
        wait("status after manual replacement") { !model.busy }
    }

    model.disableAll()
    wait("the acknowledged reset supersedes the earlier snapshot") { !model.busy && !model.settings.infiniteHealth }
    restartAndRead()
    check(false, 1)

    model.loadProfile("Recovery")
    wait("the loaded profile supersedes the acknowledged reset") { !model.busy && model.settings.infiniteHealth }
    restartAndRead()
    check(true, 1.75)
    print("Dead Cells detached preferences: lost edit not replayed; reset and saved profile survive restart")
}
