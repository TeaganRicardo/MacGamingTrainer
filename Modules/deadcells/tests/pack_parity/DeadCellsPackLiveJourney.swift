import Foundation
import TrainerCore

/// Keep the actual Core ownership/queue/session boundary in the game-free
/// mount. The fixture's process monitor is explicit; all game observations
/// and native actions run through the actual Dead Cells Swift controller.
@MainActor
enum DeadCellsPackLiveJourney {
    static func run(home: URL, signed: TrainerGameContext<TrainerPackGame>) throws {
        let fixture = home.appendingPathComponent("DeadCellsPackFixtures/live-peer", isDirectory: true)
        let config = try JSONSerialization.jsonObject(with: Data(contentsOf: fixture.appendingPathComponent("config.json"))) as! [String: Any]
        let target = fixture.appendingPathComponent("target.json")
        func install(_ fields: [String: Any]) throws {
            try JSONSerialization.data(withJSONObject: fields).write(to: target, options: .atomic)
        }
        try install(["running": false])
        let monitor = TrainerTargetProcessMonitor(snapshot: {
            let raw = try! JSONSerialization.jsonObject(with: Data(contentsOf: target)) as! [String: Any]
            let running = raw["running"] as! Bool
            return .init(isRunning: running, launchGeneration: 0, processIdentifier: running ? 1234 : nil)
        })
        let process = BackendProcess(executableURL: URL(fileURLWithPath: config["python"] as! String),
                                     argumentsPrefix: ["-I", "-S", "-u"])
        let session = TrainerBackendSession(client: BackendClient(process: process))
        defer { session.stop(suppressTerminationError: true) }
        let context = TrainerGameContext<TrainerPackGame>(
            identity: signed.identity, session: session,
            backendScriptURL: URL(fileURLWithPath: config["script"] as! String),
            logSink: TrainerLogSink(url: fixture.appendingPathComponent("host.log")),
            targetMonitor: monitor,
            makeModel: { TrainerPackModel(workbench: signed.model.workbench, commands: signed.model.commands,
                                          services: $0, defaults: InMemoryDefaults()) }
        )
        let model = context.model
        func wait(_ message: String, _ ready: () -> Bool) {
            let end = Date().addingTimeInterval(12)
            repeat {
                if ready() { return }
                RunLoop.current.run(until: Date().addingTimeInterval(0.01))
            } while Date() < end
            preconditionFailure("Dead Cells actual mounted live boundary: " + message)
        }
        func ledger() -> [[String: Any]] {
            ((try? String(contentsOf: fixture.appendingPathComponent("requests.jsonl"), encoding: .utf8)) ?? "")
                .split(separator: "\n").map {
                    try! JSONSerialization.jsonObject(with: Data($0.utf8)) as! [String: Any]
                }
        }
        func commands(_ command: String) -> [[String: Any]] { ledger().filter { $0["command"] as? String == command } }
        func operations(_ operation: Int) -> Int {
            ledger().flatMap { $0["calls"] as! [[String: Any]] }.filter { $0["operation"] as? Int == operation }.count
        }
        func number(_ id: String) -> Double? { model.state?.controls[id]?.value?.number }
        func owner(_ id: String) -> Double? { model.state?.controls[id]?.binding?["runId"]?.number }
        let health = model.workbench.toggles.first { $0.id == "infiniteHealth" }!
        let gold = model.workbench.sections.flatMap(\.groups).flatMap { group -> [GamePackWorkbench.Metric] in
            if case let .metrics(metrics, _, _) = group { return metrics }; return []
        }.first { $0.id == "gold" }!

        wait("actual offline report") { model.state != nil && !session.currentStatus.busy }
        precondition(!model.connected && number("gold") == nil)
        let desiredBefore = commands("pack_set_desired").count
        model.toggle(health, generation: model.controlGeneration(health.id))
        wait("durable preference is acknowledged without native mutation") {
            !session.currentStatus.busy && model.state?.settings?["infiniteHealth"] == .bool(true)
                && commands("pack_set_desired").count == desiredBefore + 1
        }
        precondition(operations(142) == 0)

        try install(["running": true, "waiting": true, "run": 12])
        monitor.refresh()
        wait("new target observation settled") { !session.currentStatus.busy }
        model.connectFromHost(reason: .manual)
        wait("actual title/profile wait receipt") {
            !session.currentStatus.busy && model.state?.waiting == true && !model.connected
        }
        precondition(operations(142) == 0 && number("gold") == nil)
        try install(["running": true, "run": 12, "refusePreferences": true])
        model.connectFromHost(reason: .manual)
        wait("definite preference refusal still installs the confirmed owned run") {
            !session.currentStatus.busy && model.connected && model.state?.waiting == true
                && number("gold") == 606 && owner("gold") == 12 && operations(142) == 1
        }
        precondition(model.state?.controls["infiniteHealth"]?.active == false
                     && model.state?.settings?["infiniteHealth"] == .bool(true))
        let reads = commands("pack_status").count
        model.refreshFromHost()
        wait("read-only refresh reaches the actual Direct observation") {
            !session.currentStatus.busy && commands("pack_status").count > reads
        }
        precondition(operations(142) == 1)
        let calls = commands("pack_status").last!["calls"] as! [[String: Any]]
        precondition(calls.map { $0["call"] as! String } == ["observe"])
        model.set(gold, to: 607, generation: model.controlGeneration(gold.id))
        wait("current owned edit still works while preferences await explicit retry") {
            !session.currentStatus.busy && number("gold") == 607 && model.state?.waiting == true && operations(1) == 1
        }

        // Hold a real old-run receipt after the Swift controller has consumed
        // native bytes. A queued edit still carries the earlier owner's
        // generation; it must never mutate the replacement run.
        let old = model.controlGeneration(gold.id)
        try Data().write(to: fixture.appendingPathComponent("hold-read"))
        model.refreshFromHost()
        wait("actual old-run Worker read held") {
            FileManager.default.fileExists(atPath: fixture.appendingPathComponent("held-read").path)
                && session.currentStatus.busy
        }
        model.set(gold, to: 608, generation: old)
        try install(["running": true, "run": 13, "refusePreferences": true])
        try Data().write(to: fixture.appendingPathComponent("release-read"))
        wait("replacement run rejects stale native ownership") {
            !session.currentStatus.busy && number("gold") == 607 && owner("gold") == 13
                && model.controlGeneration(gold.id) != old
        }
        guard commands("pack_action").allSatisfy({ row in
            (row["money"] as? Int) != 608
        }) else { preconditionFailure("A stale edit altered the replacement run") }
        let beforeStaleCallback = commands("pack_action").count
        model.set(gold, to: 610, generation: old)
        precondition(commands("pack_action").count == beforeStaleCallback && !session.currentStatus.busy)
        model.set(gold, to: 609, generation: model.controlGeneration(gold.id))
        wait("the replacement owns its own exact edit") {
            !session.currentStatus.busy && number("gold") == 609 && owner("gold") == 13
        }

        try install(["running": true, "run": 13])
        model.connectFromHost(reason: .manual)
        wait("explicit retry applies preferences exactly once to the actual current run") {
            !session.currentStatus.busy && model.connected && model.state?.waiting != true
                && model.state?.controls["infiniteHealth"]?.active == true && operations(142) == 2
        }
        model.disconnectFromHost()
        wait("actual native disable and detached receipt preserve acknowledged durable intent") {
            !session.currentStatus.busy && !model.connected && number("gold") == nil
                && model.state?.settings?["infiniteHealth"] == .bool(true)
        }
        let reconnects = commands("pack_connect").count
        monitor.refresh()
        RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        precondition(commands("pack_connect").count == reconnects && !model.connected)
        print("deadcells_pack_native_live_owner_receipts_ok")
    }
}
