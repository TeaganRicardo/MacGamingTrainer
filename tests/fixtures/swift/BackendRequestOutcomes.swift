
let args = CommandLine.arguments
if args.count == 4 && args[2] == "--game" {
    let location = try GamePackLocation.loadStandalonePack(at: URL(fileURLWithPath: args[1]).deletingLastPathComponent())
    let module = try location.makeDescriptor()
    precondition(gameIDs.contains(module.id) && args[3] == module.id)
    let identity = BackendProtocolExpectation(gameID: module.id,
        hostProtocolVersion: module.expectedHostProtocolVersion,
        moduleProtocolVersion: module.expectedModuleProtocolVersion)
    // This synthetic peer deliberately mutates otherwise valid receipts.
    // Keep its raw test envelope local rather than exposing it in transport.
    func fixtureEnvelope(_ id: String, ok: Bool) -> [String: Any] {
        ["id": id, "type": "result", "ok": ok, "gameID": identity.gameID,
         "protocolVersion": identity.hostProtocolVersion,
         "moduleProtocolVersion": identity.moduleProtocolVersion]
    }
    func emit(_ message: [String: Any]) throws {
        FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: message) + Data([10]))
    }
    var refusedID: String?
    while let line = readLine() {
        let request = try JSONSerialization.jsonObject(with: Data(line.utf8)) as! [String: Any]
        let id = request["id"] as! String
        let command = request["command"] as! String
        if command == "hello" {
            var reply = fixtureEnvelope(id, ok: true)
            reply["result"] = ["backendVersion": "fixture", "hostProtocolVersion": identity.hostProtocolVersion,
                               "game": ["id": identity.gameID]]
            try emit(reply)
            continue
        }
        if command == "missing" { continue }
        if command == "mismatch" {
            var wrong = fixtureEnvelope("PRIVATE-request-id", ok: true)
            wrong["result"] = [:] as [String: Any]
            try emit(wrong)
            wrong["id"] = id
            if module.id == gameIDs[0] {
                wrong["gameID"] = "PRIVATE-game-id"
            } else {
                wrong["moduleProtocolVersion"] = identity.moduleProtocolVersion + 1
            }
            try emit(wrong)
            continue
        }
        if let previous = refusedID {
            // Contradict a settled refusal while another request is in flight.
            var late = fixtureEnvelope(previous, ok: true)
            late["result"] = ["value": "PRIVATE-late"]
            try emit(late)
            refusedID = nil
        }
        if command == "refuse" || command == "uncertain" {
            var reply = fixtureEnvelope(id, ok: false)
            // A refusal's identifier code is recorded. A code that is not an
            // identifier is replaced, even when it starts like one.
            let code = command == "refuse" ? "fixture_refused" : "fixture_code\nPRIVATE-code"
            reply["error"] = ["code": code, "presentation": "PRIVATE-label",
                "diagnostic": "PRIVATE-detail", "arguments": ["PRIVATE-argument"],
                "recoveryPath": "/PRIVATE-save", "outcomeUnknown": command == "uncertain"]
            reply["state"] = ["value": "PRIVATE-state"]
            try emit(reply)
            if command == "refuse" { refusedID = id }
        } else {
            var reply = fixtureEnvelope(id, ok: true)
            reply["result"] = ["value": "PRIVATE-result"]
            try emit(reply)
        }
    }
    return
}

let requestedLocale = args[args.firstIndex(of: "-AppleLocale")! + 1]
precondition(Locale.current.region?.identifier == String(requestedLocale.suffix(2)))
precondition(Locale.preferredLanguages.first?.hasPrefix(String(requestedLocale.prefix(2))) == true)

let root = URL(fileURLWithPath: args[1])
let packs = root.appendingPathComponent("packs")
try FileManager.default.createDirectory(at: packs, withIntermediateDirectories: true)
let buildTool = URL(fileURLWithPath: args[3])
let sources = URL(fileURLWithPath: args[4])
func wait(_ condition: () -> Bool) {
    let deadline = Date().addingTimeInterval(6)
    while !condition() && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
    precondition(condition(), "request or shutdown did not settle")
}
for (index, game) in gameIDs.enumerated() {
    let pack = packs.appendingPathComponent(game, isDirectory: true)
    let worker = "worker/\(game)-worker"
    let helper = pack.appendingPathComponent(worker)
    try FileManager.default.createDirectory(at: helper.deletingLastPathComponent(), withIntermediateDirectories: true)
    // Copy the watchdog-owned synthetic peer, then seal those exact bytes.
    // The source fixture does not substitute for signed production Pack tests.
    try FileManager.default.copyItem(at: URL(fileURLWithPath: args[2]), to: helper)
    let emit = Process()
    emit.executableURL = buildTool
    emit.arguments = ["emit-pack-manifest", "--manifest", sources.appendingPathComponent(game + "/module.json").path,
                      "--pack-dir", pack.path, "--worker", worker]
    try emit.run()
    emit.waitUntilExit()
    precondition(emit.terminationStatus == 0, "Synthetic outcome pack could not be sealed")
    let location = try GamePackLocation.loadStandalonePack(at: pack)
    let descriptor = try location.makeDescriptor()
    let sink = TrainerLogSink(gameID: descriptor.id, homeDirectory: root)
    sink.targetLifetimeChanged(running: true, identity: .init(
        processName: "Fixture", bundleIdentifier: "test.fixture", processIdentifier: 42))
    func run(_ commands: [String]) throws {
        let session = try TrainerBackendSession(packLocation: location)
        precondition(session.hasTargetOwnership)
        try session.start(descriptor: descriptor, applyPayload: { _ in }, resetGameState: {},
            log: { sink.append($0) }, backendLog: { sink.append($0, source: "BACKEND") },
            unscopedBackendLog: { sink.appendUnscopedBackend($0) })
        for command in commands {
            var done: Bool?
            session.send(command, params: ["value": "PRIVATE-param"], operation: "PRIVATE-operation",
                operationArguments: ["PRIVATE-title"], announceSuccess: false,
                // Both timeout and trust come from the sealed Pack's command contract.
                requiresTrustedTarget: false,
                started: { if command == "retired" { session.invalidateTargetObservation() } },
                completion: { done = $0 })
            if command == "missing" {
                // The timeout also cancels this queued request. It was never dispatched.
                session.send("unsent", operation: "ignored", started: { preconditionFailure("unexpected dispatch") })
            }
            wait { done != nil }
            if command == "initial" {
                let log = sink.exportSnapshot().logs["backend.log"]!
                precondition(log.contains(" BACKEND RequestOutcome "), "missing outcome before shutdown")
            }
            precondition(done == ["initial", "status", "retired"].contains(command))
        }
        session.stop()
        wait { !session.isStarted }
        session.flushDiagnostics()
    }
    // This real first business request runs only after the private hello.
    // The first identity rejects a wrong game ID; the second rejects a
    // wrong module protocol. Both open two sessions. The queue, late reply,
    // and timeout state machine is shared.
    try run(index == 0 ? ["initial", "refuse", "status", "uncertain", "retired", "missing"] : ["initial", "retired"])
    try run(["mismatch"])
    let exported = sink.exportSnapshot().logs
    for name in ["host.log", "backend.log"] {
        let file = sink.currentSessionURL()!.appendingPathComponent(name)
        let persisted = try String(contentsOf: file, encoding: .utf8)
        precondition(exported[name] == persisted)
    }
}
