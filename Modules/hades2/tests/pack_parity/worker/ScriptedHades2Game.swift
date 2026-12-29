import Foundation
import MGTMailboxClient

/// The game's side of the mounted page test. It replaces only the Worker's production entry, so the
/// page, Core's queue and the Worker's admission, projection and receipts are the real ones. The scene
/// is a file that the test changes too. Nothing here looks for, starts or attaches to a game.
private final class ScriptedScene {
    let directory: URL
    private var revision = 0

    init(_ directory: URL) { self.directory = directory }

    var bundle: URL { directory.appendingPathComponent("Library/Application Support/Steam/steamapps/common/Hades II/Hades II.app") }

    private func read() -> [String: Any] {
        try! JSONSerialization.jsonObject(with: Data(contentsOf: directory.appendingPathComponent("game.json"))) as! [String: Any]
    }

    var lifetime: ProcessLifetime? {
        (read()["pid"] as? Int).map { ProcessLifetime(pid: Int32($0), identity: "scripted-\($0)") }
    }
    var generation: String { read()["generation"] as! String }

    func catalog() throws -> Data {
        var row = read()["catalog"] as! [String: Any]
        row["catalogGeneration"] = generation
        return try JSONSerialization.data(withJSONObject: row)
    }

    func observe(_ receipt: [String: Any] = [:]) throws -> Data {
        revision += 1
        var state = read()["state"] as! [String: Any]
        state["__trainerObservation"] = ["generation": generation, "revision": revision, "retained": [String]()] as [String: Any]
        return try JSONSerialization.data(withJSONObject: state.merging(receipt) { _, new in new })
    }

    /// Every native request that reached the game, and its effect on the scene.
    func run(_ command: String, _ params: [String: Any], generation expected: String, requestID: String?) throws -> Data {
        var game = read(), state = game["state"] as! [String: Any]
        let current = game["generation"] as! String == expected
        let line = try JSONSerialization.data(withJSONObject: ["command": command, "params": params, "ran": current], options: .sortedKeys)
        let log = directory.appendingPathComponent("requests.jsonl")
        try (((try? Data(contentsOf: log)) ?? Data()) + line + Data("\n".utf8)).write(to: log)
        guard current else { throw WorkerFailure("resident_generation_missing", "hades2.error.notConnected") }
        func change(_ list: [[String: Any]], where key: String, _ body: (inout [String: Any]) -> Void) -> [[String: Any]] {
            list.map { row in
                guard let id = params[key] as? String, row[key] as? String == id else { return row }
                var row = row
                body(&row)
                return row
            }
        }
        var world = state["worldActions"] as! [String: Any], exits = world["exits"] as! [[String: Any]]
        var traits = state["currentRunTraits"] as! [[String: Any]]
        switch command {
        case "apply_world_exit":
            exits = change(exits, where: "doorToken") {
                var lease: [String: Any] = ["room": params["room"]!, "leaseToken": "lease-\(revision)"]
                lease["reward"] = params["reward"]
                $0["activeLease"] = lease
            }
        case "cancel_world_exit":
            exits = exits.map { row in
                guard (row["activeLease"] as? [String: Any])?["leaseToken"] as? String == params["leaseToken"] as? String else { return row }
                return row.filter { $0.key != "activeLease" }
            }
        case "set_trait_level": traits = change(traits, where: "instanceId") { $0["level"] = params["targetLevel"] }
        default: break
        }
        world["exits"] = exits
        state["worldActions"] = world
        state["currentRunTraits"] = traits
        game["state"] = state
        try JSONSerialization.data(withJSONObject: game).write(to: directory.appendingPathComponent("game.json"), options: .atomic)
        guard let requestID else { return try observe() }
        return try observe(["requestId": requestID, "actionOutcome": "completed", "applied": true,
                            "lastAction": ["command": command, "requestId": requestID, "outcome": "completed"]])
    }
}

private final class ScriptedSource: Hades2ConnectingSource {
    let scene: ScriptedScene
    let lifetime: ProcessLifetime
    var tainted = false
    let resultLimit = 1 << 24
    let pageTimeout = Duration.seconds(5)

    init(_ scene: ScriptedScene, _ lifetime: ProcessLifetime) { (self.scene, self.lifetime) = (scene, lifetime) }

    func requireUsable() throws {
        guard scene.lifetime?.same(lifetime) == true else { throw WorkerFailure("disconnected", "hades2.error.notConnected") }
    }
    func didConnect() {}
    func status(acknowledgedRevision: Int?) throws -> Data { try requireUsable(); return try scene.observe() }
    func catalog(generation: String) throws -> Data { try scene.catalog() }
    func page(offset: Int, catalogGeneration: String?) throws -> Data { preconditionFailure("the scripted scene fits one page") }
    func setResource(_ change: Hades2ResourceChange, acknowledgedRevision: Int) throws -> Data {
        preconditionFailure("the scripted scene has no resources")
    }
    func mutate(command: String, params: [String: Any], generation: String, requestID: String?,
                acknowledgedRevision: Int?, timeout: TimeInterval?) throws -> Data {
        try scene.run(command, params, generation: generation, requestID: requestID)
    }
    func reconcile(calls: [(command: String, params: [String: Any])], generation: String,
                   acknowledgedRevision: Int?, timeout: TimeInterval?) throws -> Data { try scene.observe() }
    func acknowledgePage() throws { preconditionFailure("the scripted scene fits one page") }
    func acknowledge(_ receipt: [String: Any]?) throws {}
    func close(allowSpeedReset: Bool) throws {}
}

private final class ScriptedPeer: Hades2PreparedPeer {
    let target: BackendTarget
    let socketPath = "/fixture/scripted"
    private let scene: ScriptedScene

    init(_ scene: ScriptedScene, _ target: BackendTarget) { (self.scene, self.target) = (scene, target) }

    func current() -> ProcessLifetime? { scene.lifetime }
    private var healthy: MailboxReply {
        MailboxReply(status: 0, value: UInt32(target.lifetime.pid), number: 0, ready: true, tainted: false, diagnostic: "")
    }
    func warmPing(until deadline: ContinuousClock.Instant) throws -> MailboxReply? { healthy }
    func bootstrap(_ request: MailboxBootstrapRequest) throws -> [String: Any] { preconditionFailure("a healthy mailbox was started again") }
    func ping(until deadline: ContinuousClock.Instant) throws -> MailboxReply? { healthy }
    func acquire(until deadline: ContinuousClock.Instant, isCurrent: @escaping () -> Bool) throws -> any Hades2ConnectingSource {
        guard isCurrent() else { throw MailboxFailure.notSent(0) }
        return ScriptedSource(scene, target.lifetime)
    }
}

private final class ScriptedProvider: Hades2SessionProviding {
    private let scene: ScriptedScene
    private let text: Hades2InstalledText

    init(_ scene: ScriptedScene) {
        self.scene = scene
        text = Hades2InstalledText(game: scene.bundle)
    }

    func prepare(presence: Hades2Presence, profiles: Hades2Profiles) throws -> (connection: Hades2Connection, target: BackendTarget) {
        guard let lifetime = scene.lifetime else { throw WorkerFailure("disconnected", "hades2.error.notAttached") }
        let target = BackendTarget(lifetime: lifetime, executable: TrainerTargetExecutable("/fixture/Hades II"))
        return (.init(peer: ScriptedPeer(scene, target), journal: presence.journal, text: text, now: { .now }), target)
    }
}

extension Hades2Worker {
    /// The mounted page's own Worker already uses the given directory.
    convenience init(dataDirectory _: URL) throws {
        let home = URL(fileURLWithPath: ProcessInfo.processInfo.environment["HOME"]!, isDirectory: true)
        let fixture = home.appendingPathComponent("Hades2PackFixtures/live", isDirectory: true)
        let data = fixture.appendingPathComponent("data", isDirectory: true)
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        let manifest = try BackendFiles.moduleManifest(at: WorkerConfiguration.manifestURL)
        let scene = ScriptedScene(fixture)
        let probe = try BackendTargetProbe(
            targetApplication: ["executablePathSuffix": "Hades II.app/Contents/MacOS/Hades II"],
            candidates: { scene.lifetime.map { [.init(pid: $0.pid, command: "Hades II")] } ?? [] },
            path: { _ in scene.bundle.appendingPathComponent("Contents/MacOS/Hades II").path },
            identify: { pid in scene.lifetime.flatMap { $0.pid == pid ? $0 : nil } })
        let presence = Hades2Presence(directory: data, probe: probe)
        let codec = Hades2SaveCodec(installation: .missing, manifest: manifest)
        let saves = try WorkerSave(dataDirectory: data, codec: codec, running: { scene.lifetime != nil })
        let profiles = try Hades2Profiles(directory: data, home: fixture, manifest: manifest, recovery: presence.recovery())
        self.init(reader: nil, presence: presence, saves: (saves, codec), profiles: profiles, provider: ScriptedProvider(scene),
                  declaredWorkbench: Hades2PackWorkbench.declared(in: manifest))
    }
}
