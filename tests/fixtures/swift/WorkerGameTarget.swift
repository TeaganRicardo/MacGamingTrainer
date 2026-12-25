import Foundation

enum WorkerConfiguration {
    static let identity = BackendProtocolExpectation(gameID: "sample", hostProtocolVersion: 1, moduleProtocolVersion: 1)
    static let backendVersion = "fixture"
    static let gameJSON = "{}"
    static let displayName = "Sample Game"
}

/// The processes and the opener are the fixture's. Nothing here starts a game.
private final class SampleWorker: WorkerAdapter {
    static let program = "/Games/Sample Game/sample"
    var processes: [pid_t] = []
    var identified = true
    var opened: [String] = []
    var probe: BackendTargetProbe!

    init(dataDirectory: URL) throws {
        probe = try BackendTargetProbe(
            targetApplication: ["processName": "sample", "executablePathSuffix": "Sample Game/sample"],
            candidates: { [unowned self] in self.processes.map { .init(pid: $0, command: "sample") } },
            path: { _ in Self.program },
            identify: { [unowned self] in ProcessLifetime(pid: $0, identity: self.identified ? "started" : nil) })
    }

    func response(_ request: WorkerInvocation) throws -> any WorkerResponse {
        switch request.command {
        case "launch", "launch_without_app":
            let manifest = request.command == "launch" ? ["steamAppId": "42"] : [:]
            try WorkerSteamLaunch(manifest: manifest, probe: probe) { self.opened.append($0.absoluteString) }.open()
        case "locate":
            let found = try probe.locate { _ in if !self.identified { throw BackendTargetError.identityUnavailable } }
            return WorkerReply(["pid": Int(found?.lifetime.pid ?? 0)]).wireResponse
        default: fatalError(request.command)
        }
        return WorkerReply(["opened": opened]).wireResponse
    }

    func close() {}
}

private func check(_ condition: Bool, _ detail: @autoclosure () -> String, line: Int = #line) {
    guard condition else { fatalError("line \(line): \(detail())") }
}

private func checkLaunchAndTarget() throws {
    let worker = try SampleWorker(dataDirectory: URL(fileURLWithPath: "/"))
    let router = try WorkerRouter(adapter: worker)
    var id = 0
    func reply(_ command: String) throws -> [String: Any] {
        id += 1
        let data = try router.route(BackendInboundRequest(fields: ["id": .string(String(id)), "command": .string(command)]))
        return try JSONSerialization.jsonObject(with: data) as! [String: Any]
    }
    func refuses(_ command: String, _ code: String, _ presentation: String, line: Int = #line) throws {
        let answer = try reply(command)
        let error = answer["error"] as? [String: Any]
        check(error?["code"] as? String == code && error?["presentation"] as? String == "host.backend.error." + presentation,
              "\(answer)", line: line)
        if presentation != "operationFailed" {
            check(error?["arguments"] as? [String] == ["Sample Game"], "\(answer)", line: line)
        }
    }

    let opened = try reply("launch")
    check((opened["result"] as? [String: Any])?["opened"] as? [String] == ["steam://run/42"], "\(opened)")
    try refuses("launch_without_app", "operation_failed", "operationFailed")
    worker.processes = [7]
    try refuses("launch", "game_running", "gameRunning")
    let one = try reply("locate")
    check((one["result"] as? [String: Any])?["pid"] as? Int == 7, "\(one)")
    worker.processes = [7, 8]
    try refuses("launch", "game_running", "gameRunning")
    try refuses("locate", "ambiguous_target", "multipleGameProcesses")
    worker.processes = [7]
    worker.identified = false
    try refuses("locate", "target_unidentified", "gameProcessUnidentified")
    check(worker.opened == ["steam://run/42"], "a refused launch opened Steam: \(worker.opened)")
}

/// A game folder without an application bundle, in any Steam library.
private func checkInstalledFile(_ home: URL) throws {
    let files = FileManager.default
    let steam = home.appendingPathComponent("Library/Application Support/Steam")
    let other = home.appendingPathComponent("External")
    func find() -> String { SteamBundleInstall.file("data.pak", home: home, appID: "42", directory: "Sample Game").path }
    func write(_ text: String, _ url: URL) throws -> String {
        try files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        return url.path
    }
    let usual = steam.appendingPathComponent("steamapps/common/Sample Game/data.pak")
    check(find() == usual.path, "without Steam's files, use the default library: \(find())")
    _ = try write("\"libraryfolders\" { \"0\" { \"path\" \"\(steam.path)\" } "
                  + "\"1\" { \"path\" \"\(other.path)\" \"apps\" { \"42\" \"1\" } } }",
                  steam.appendingPathComponent("steamapps/libraryfolders.vdf"))
    check(find() == usual.path, "nothing is installed yet: \(find())")
    let moved = try write("moved", other.appendingPathComponent("steamapps/common/Sample Game/data.pak"))
    check(find() == moved, "missed the second library: \(find())")
    _ = try write("\"AppState\" { \"installdir\" \"Renamed\" }", other.appendingPathComponent("steamapps/appmanifest_42.acf"))
    let renamed = try write("renamed", other.appendingPathComponent("steamapps/common/Renamed/data.pak"))
    check(find() == renamed, "ignored the folder Steam declares: \(find())")
}

@main
enum WorkerGameTargetTest {
    static func main() throws {
        try checkLaunchAndTarget()
        try checkInstalledFile(URL(fileURLWithPath: CommandLine.arguments[1]).resolvingSymlinksInPath())
        print("worker_game_target_ok")
    }
}
