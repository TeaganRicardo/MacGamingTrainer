import Foundation

enum WorkerConfiguration {
    static let identity = BackendProtocolExpectation(gameID: "hades", hostProtocolVersion: Int(CommandLine.arguments[6])!,
                                                     moduleProtocolVersion: Int(CommandLine.arguments[5])!)
    static let backendVersion = "fixture"
    static let gameJSON = "{}"
    static let displayName = "Hades"
}

final class ClockFixture: WorkerAdapter {
    let clock: HadesMailboxClock
    let target: [String: Any]

    init(dataDirectory: URL) throws {
        let pid = Int32(CommandLine.arguments[2])!
        let observed = ProcessLifetime.identify(pid)!
        let identity = CommandLine.arguments[4] == "stale" ? "previous-owner" : observed.identity
        let executable = TrainerTargetExecutable(TrainerTargetExecutable.path(for: pid)!)
        let owner = BackendTarget(lifetime: ProcessLifetime(pid: pid, identity: identity), executable: executable)
        let recovery = RuntimeRecoveryJournal(path: dataDirectory.appendingPathComponent("runtime-request.json"),
                                              codec: JournalFormat.singleRequest(version: 2))
        target = ["kind": "process", "pid": pid]
        clock = try HadesMailboxClock(target: owner, game: UUID(uuidString: CommandLine.arguments[3])!,
                                    helper: dataDirectory.appendingPathComponent("stub.dylib"), journal: recovery)
    }

    func response(_ request: WorkerInvocation) throws -> any WorkerResponse {
        try dispatch(request.command, params: request.moduleParameters(), requestID: request.id).wireResponse
    }

    func dispatch(_ command: String, params: [String: Any], requestID: String) throws -> WorkerReply {
        let value: Double?
        switch command {
        case "read": value = try clock.currentSpeed()
        case "set": value = try clock.setSpeed(params["value"] as! Double)
        case "disconnect": value = try clock.disconnect()
        default: fatalError(command)
        }
        return WorkerReply(["gameSpeed": value as Any], target: target)
    }

    func close() { try! clock.close() }
}

@main
enum ClockTest {
    static func main() throws {
        let directory = URL(fileURLWithPath: CommandLine.arguments[1])
        let input = try Data(contentsOf: directory.appendingPathComponent("requests.json"))
        let requests = try JSONSerialization.jsonObject(with: input) as! [[String: Any]]
        do {
            let adapter = try ClockFixture(dataDirectory: directory)
            defer { adapter.close() }
            let router = try WorkerRouter(adapter: adapter)
            for request in requests {
                let data = try fixtureRoute(router, request)
                print(String(decoding: data, as: UTF8.self))
            }
        } catch let failure as WorkerFailure {
            print(String(decoding: try JSONSerialization.data(withJSONObject: ["error": failure.fields]), as: UTF8.self))
        }
    }
}


private func fixtureRoute(_ router: WorkerRouter, _ fields: [String: Any]) throws -> Data {
    try router.route(BackendInboundRequest(fields: fields.mapValues(BackendValue.init)))
}
