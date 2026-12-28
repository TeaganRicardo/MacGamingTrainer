import Foundation

final class ValuePeer: WorkerAdapter {
    typealias Row = [String: Any]
    let owner = ProcessLifetime(pid: 42, identity: "value-fixture")
    let journal: RuntimeRecoveryJournal
    let settings: VersionedDocumentStore
    let connection: HadesColdConnect
    var step = Row()
    var trace = [Row]()
    var acknowledgements = 0

    init(dataDirectory: URL) throws {
        settings = VersionedDocumentStore(path: dataDirectory.appendingPathComponent("preferences.json"),
                                          versions: HadesPreferences.versions)
        journal = RuntimeRecoveryJournal(path: dataDirectory.appendingPathComponent("journal"),
                                         codec: HadesRecoveryJournal.format)
        connection = HadesColdConnect(journal: journal)
    }

    func stateForError() -> WorkerErrorObservation? { connection.observed?.sceneReply().errorObservation }
    func close() { connection.detach() }

    func response(_ request: WorkerInvocation) throws -> any WorkerResponse {
        try dispatch(request.command, params: request.moduleParameters(), requestID: request.id).wireResponse
    }

    func dispatch(_ command: String, params: Row, requestID: String) throws -> WorkerReply {
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        var selected = owner
        var rows = step["rows"] as? [Row] ?? []
        func receipt(_ id: String, _ method: String, _ args: Row) throws -> HadesColdConnect.Receipt {
            let pending = try journal.read()!.requests[0]
            precondition(!connection.ready && pending.outcome == .unknown && pending.method == method)
            trace.append(["method": method, "params": args])
            let fault = step["fault"] as? String
            if fault == "lost" || (fault == "rollbackLost" && method == "configure_locks") {
                throw POSIXError(.ETIMEDOUT)
            }
            if fault == "replacement" { selected = ProcessLifetime(pid: owner.pid, identity: "replacement") }
            if fault == "rollbackStaleSave" && method == "configure_locks" {
                throw HadesColdConnect.Refusal(id: id, reason: .staleTarget)
            }
            if fault == "unloaded" { throw HadesColdConnect.Refusal(id: id, reason: .resourcesNotReady) }
            if fault == "refused" { throw HadesColdConnect.Refusal(id: id, reason: .invalidValue) }
            var raw = rows.removeFirst()
            var meta = raw["__mgtReceipt"] as! [String: String]
            meta["id"] = fault == "oldReceipt" ? "old" : id
            raw["__mgtReceipt"] = meta
            return .init(bytes: try JSONSerialization.data(withJSONObject: raw), sequence: UInt64(trace.count)) { [self] in
                acknowledgements += 1
                let marker = try journal.read()!.requests[0]
                precondition((marker.outcome == .confirmed || marker.outcome == .unconfirmed) && marker.receipt?["ackId"] as? String == id)
                if method == command && command != "connect" && command != "status" {
                    precondition(id != requestID && marker.receipt?["requestId"] as? String == requestID)
                }
                if ["set_value", "set_resource", "lock_resource"].contains(method) && (fault == "storage" || fault == "rollbackLost" || fault == "rollbackStaleSave") {
                    try Data(#"{"schemaVersion":99}"#.utf8).write(to: settings.path)
                }
                if fault == "ack" { throw POSIXError(.ETIMEDOUT) }
            }
        }
        if command == "connect" {
            let target = BackendTarget(lifetime: owner, executable: TrainerTargetExecutable("/fixture"))
            try connection.connect(target, socketPath: "/fixture", deadline: deadline, current: { owner },
                bootstrap: { request in
                    ["id": request.id, "result": true, "state": ["pid": NSNull(), "pendingResumePid": NSNull(),
                        "cleanupPending": false, "tainted": false] as Row]
                }, verifiedPing: { _, _ in true }, configure: { try receipt($0, "connect", [:]) })
            let desired = try HadesPreferences.load(from: settings)
            return try connection.restoreLocks(desired, deadline: deadline, current: { owner }) {
                try receipt($0, "configure_locks", $1)
            }.sceneReply()
        }
        if command == "status" {
            try connection.status(deadline: deadline, current: { selected }, read: { try receipt($0, command, [:]) })
            return connection.observed!.sceneReply()
        }
        if command == "lock_resource" {
            var failureCode: String?
            defer {
                let expected = step["fault"] as? String == "storage" ? "preferences_unsupported_schema" : nil
                precondition(failureCode == expected)
            }
            return try connection.changePermanentLock(resource: params["resource"] as! String, locked: params["locked"] as! Bool,
                expectedOwner: params["expectedResourceOwner"] as? String, requestID: requestID, preferences: settings, deadline: deadline, current: { selected },
                onPersistenceFailure: { failure in
                    failureCode = failure.code
                    let recovery = HadesLockRecovery()
                    let replacement = ProcessLifetime(pid: owner.pid, identity: "replacement")
                    recovery.record(failure, for: owner)
                    precondition(recovery.failure(for: replacement) == nil)
                    recovery.reconcile(replacement)
                    precondition(recovery.failure(for: owner)?.code == failure.code)
                    recovery.reconcile(owner)
                    precondition(recovery.failure(for: owner) == nil)
                }, dispatch: receipt).sceneReply()
        }
        if command == "set_resource" {
            return try connection.editPermanentResource(params: params, requestID: requestID, preferences: settings,
                deadline: deadline, current: { selected }, dispatch: receipt).sceneReply()
        }
        return try connection.heroValueAction(SelectedWorkerCommand(rawValue: command)!, params: params,
            requestID: requestID, preferences: settings, deadline: deadline, current: { owner }, dispatch: receipt).sceneReply()
    }
}

enum HeroValues {
    static func main() throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1])
        let cases = try BackendFiles.json(Data(contentsOf: root.appendingPathComponent("cases.json")))
        for (name, value) in cases {
            let data = value as! ValuePeer.Row
            let directory = root.appendingPathComponent(name)
            let source = try ValuePeer(dataDirectory: directory)
            try HadesPreferences.save(data["desired"] as! ValuePeer.Row, to: source.settings)
            let router = try WorkerRouter(adapter: source)
            for step in data["steps"] as! [ValuePeer.Row] {
                source.step = step
                if let pending = step["pendingProfile"] as? ValuePeer.Row {
                    try HadesPreferences.save(pending, to: source.settings)
                }
                let request = step["request"] as! ValuePeer.Row
                let start = source.trace.count
                let before = source.acknowledgements
                let bytes = try fixtureRoute(router, request)
                let count = source.trace.count
                let duplicate = try fixtureRoute(router, request)
                let reply = try BackendFiles.json(bytes)
                if bytes != duplicate {
                    // Conflicts are freshly encoded, not inserted into the replay window.
                    let other = try BackendFiles.json(duplicate)
                    for row in [reply, other] {
                        precondition((row["error"] as? ValuePeer.Row)?["code"] as? String == "duplicate_conflict")
                    }
                }
                precondition(source.trace.count == count)
                let stored = try BackendFiles.json(Data(contentsOf: source.settings.path))
                let emitted: ValuePeer.Row = ["case": name, "reply": reply,
                    "trace": Array(source.trace.dropFirst(start)), "stored": stored,
                    "acks": source.acknowledgements - before, "ready": source.connection.ready,
                    "recovery": try source.journal.describe() as Any]
                print(String(decoding: try JSONSerialization.data(withJSONObject: emitted), as: UTF8.self))
            }
            source.close()
            if let outstanding = try BackendFiles.read(source.journal.path) {
                let replacement = try ValuePeer(dataDirectory: directory)
                let outcome = try replacement.journal.read()!.requests[0].outcome
                if outcome == .unconfirmed {
                    try replacement.journal.requireClear(replacement.owner)
                    let next = try replacement.journal.begin(replacement.owner, method: "status")
                    let removed = try replacement.journal.finish(next)
                    precondition(removed)
                } else {
                    let bytes = try fixtureRoute(WorkerRouter(adapter: replacement), ["id": "fresh", "command": "connect"])
                    let error = try BackendFiles.json(bytes)["error"] as! ValuePeer.Row
                    let unknown = outcome == .unknown
                    precondition(error["code"] as? String == (unknown ? "outcome_unknown" : "restart_required"))
                    precondition(error["earlierAction"] as? Bool ?? false == unknown)
                }
                let after = try Data(contentsOf: source.journal.path)
                precondition(replacement.trace.isEmpty && after == outstanding)
            }
        }
    }
}


private func fixtureRoute(_ router: WorkerRouter, _ fields: [String: Any]) throws -> Data {
    try router.route(BackendInboundRequest(fields: fields.mapValues(BackendValue.init)))
}
