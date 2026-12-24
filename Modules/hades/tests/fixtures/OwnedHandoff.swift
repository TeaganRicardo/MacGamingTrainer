import Foundation

@main
enum OwnedHandoff {
    static func main() throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1])
        // A surviving lifetime never gets another attempt after an unknown.
        // Only a fresh owned peer can replace it, with the same journal path.
        try run(root, ["cold", "reconnect", "wrongOwner", "missing", "cancel", "stale"])
        for loss in ["replaced", "early", "held-output"] { try run(root, [loss]) }
        try run(root, ["newOwner"])
    }

    static func run(_ root: URL, _ modes: [String]) throws {
        let peer = Process(), input = Pipe(), output = Pipe()
        peer.executableURL = root.appendingPathComponent("Peer")
        peer.standardInput = input
        peer.standardOutput = output
        try peer.run()
        defer { if peer.isRunning { peer.terminate() } }

        // Only the fixed test peer speaks this private line protocol. The test
        // watchdog bounds the journey; the child uses the real handoff deadline.
        func ask(_ line: String) throws -> [String: Any] {
            try input.fileHandleForWriting.write(contentsOf: Data((line + "\n").utf8))
            var data = Data()
            while let byte = try output.fileHandleForReading.read(upToCount: 1)?.first {
                if byte == 10 { return try BackendFiles.json(data) }
                data.append(byte)
                precondition(data.count < 4096)
            }
            fatalError("peer exited")
        }
        let first = try ask("ping")
        let lifetime = ProcessLifetime(pid: peer.processIdentifier, identity: first["owner"] as? String)
        let target = BackendTarget(lifetime: lifetime, executable: TrainerTargetExecutable(peer.executableURL!.path))
        let changed = ProcessLifetime(pid: lifetime.pid, identity: "new-owner")
        let child = MailboxBootstrapChild()
        var handoffs = Set<String>()
        let marker = root.appendingPathComponent("journal")
        let journal = RuntimeRecoveryJournal(path: marker, codec: JournalFormat.singleRequest(version: 2))
        if modes.first == "newOwner" {
            let previous = try journal.read()!
            precondition(previous.requests.count == 1 && previous.requests[0].outcome == .unknown)
            precondition(lifetime.replaces(previous.lifetime))
            precondition(first["received"] as? Int == 0 && first["acknowledged"] as? Int == 0)
        }
        var confirmed = 0
        for mode in modes {
            let directory = root.appendingPathComponent(mode)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
            let received = directory.appendingPathComponent("received")
            var current = mode == "wrongOwner" ? changed : lifetime
            var trace = [String]()
            var handoffID: String?
            let count = confirmed + 1
            let start = ContinuousClock.now
            let budget: Duration = mode == "held-output" ? .seconds(1) : .seconds(5)

            func connect(_ connection: HadesColdConnect) throws {
                try connection.connect(target, socketPath: "owned", deadline: .now.advanced(by: budget),
                    current: { current }, bootstrap: { request in
                        trace.append("bootstrap")
                        handoffID = request.id
                        precondition(handoffs.insert(request.id).inserted && request.lifetime == lifetime)
                        var frame = try JSONSerialization.data(withJSONObject: ["id": request.id, "mode": mode])
                        frame.append(10)
                        let reply = try child.exchange(request, frame: frame) { task in
                            task.executableURL = root.appendingPathComponent(mode == "missing" ? "absent" : "Child")
                            task.currentDirectoryURL = directory
                            try task.run()
                        } stillCurrent: { mode != "cancel" && current == request.lifetime }
                        if mode == "replaced" { current = changed }
                        return reply
                    }, verifiedPing: { _, owner in
                        trace.append("ping")
                        precondition(!connection.ready && connection.observed == nil && !child.running)
                        let pong = try ask("ping")
                        return pong["pid"] as? Int32 == owner.pid && pong["owner"] as? String == owner.identity
                    }, configure: { id in
                        trace.append("configure")
                        precondition(!connection.ready && connection.observed == nil)
                        let reply = try ask((mode == "stale" ? "stale " : "configure ") + id)
                        return .init(bytes: try JSONSerialization.data(withJSONObject: reply), sequence: UInt64(count)) {
                            trace.append("ack")
                            precondition(!connection.ready && connection.observed == nil)
                            let ack = try ask("ack " + id)
                            precondition(ack["acknowledged"] as? Int == count)
                        }
                    })
            }
            func adapter() -> HadesColdConnect {
                HadesColdConnect(journal: RuntimeRecoveryJournal(path: marker, codec: JournalFormat.singleRequest(version: 2)))
            }
            let connection = adapter()
            var code: String?
            do { try connect(connection) } catch let failure as WorkerFailure { code = failure.code }
            let elapsed = start.duration(to: .now)
            // The child holds stdout for 15 s. Returning only after natural
            // exit would still fit under the whole-journey watchdog.
            if mode == "held-output" { precondition(elapsed < budget + .seconds(2)) }
            let end = ContinuousClock.now.advanced(by: .seconds(2))
            while child.running && ContinuousClock.now < end { Thread.sleep(forTimeInterval: 0.005) }
            precondition(!child.running)
            let sent = !["wrongOwner", "missing", "cancel"].contains(mode)
            if sent {
                let id = try String(contentsOf: received, encoding: .utf8)
                precondition(handoffID == id)
            } else {
                precondition(!FileManager.default.fileExists(atPath: received.path))
            }
            if code == nil {
                confirmed = count
                precondition(trace == ["bootstrap", "ping", "configure", "ack"])
                precondition(connection.observed?.heroID == "hero-\(count)")
                precondition(connection.observed?.scene == (count == 1 ? "house" : "courtyard"))
            } else {
                precondition(connection.observed == nil)
                let expected = mode == "stale" ? ["bootstrap", "ping", "configure"] :
                    (mode == "wrongOwner" ? [] : ["bootstrap"])
                precondition(trace == expected)
            }
            if code == "outcome_unknown" {
                let record = try journal.read()
                precondition(record?.lifetime == lifetime && record?.requests.first?.outcome == .unknown)
                let before = try Data(contentsOf: marker)
                let calls = trace
                current = lifetime
                do { try connect(adapter()); fatalError("replayed") }
                catch let failure as WorkerFailure { precondition(failure.outcomeUnknown && failure.earlierAction) }
                let after = try Data(contentsOf: marker)
                precondition(before == after && calls == trace)
            } else {
                precondition(!FileManager.default.fileExists(atPath: marker.path))
            }
            let pong = try ask("ping")
            precondition(pong["owner"] as? String == lifetime.identity && pong["pid"] as? Int32 == lifetime.pid)
            precondition(pong["received"] as? Int == (mode == "stale" ? count : confirmed))
            precondition(pong["acknowledged"] as? Int == confirmed)
            let row: [String: Any] = ["mode": mode, "ready": connection.ready, "error": code as Any,
                                      "translated": pong["translated"]!, "clientElapsed": "\(elapsed)", "events": trace]
            print(String(decoding: try JSONSerialization.data(withJSONObject: row), as: UTF8.self))
            connection.detach()
            precondition(!connection.ready && connection.observed == nil)
        }
        try input.fileHandleForWriting.close()
        peer.waitUntilExit()
        precondition(peer.terminationStatus == 0)
    }
}
