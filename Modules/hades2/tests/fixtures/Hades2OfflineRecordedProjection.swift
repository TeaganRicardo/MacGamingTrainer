import Foundation

/// Supplies authored text bytes, not a real installation, to the production text index.
final class Hades2InstalledText {
    var records: [String: String]
    init(_ records: [String: String]) { self.records = records }

    func index(language: String) -> Hades2TextIndex {
        let path = "HelpText.\(language).sjson"
        return Hades2TextIndex(language: language, sources: [(path, Data(records[language]!.utf8))],
                               approved: [path])
    }
}

enum WorkerConfiguration {
    static let identity = BackendProtocolExpectation(gameID: "hades2", hostProtocolVersion: 6, moduleProtocolVersion: 25)
    static let backendVersion = "offline-recorded-projection"
    static let gameJSON = #"{"id":"hades2"}"#
}

/// Inert reply source for the shared router. There is no process or transport adapter.
private final class OfflineRecordedProjection: WorkerAdapter {
    typealias Row = [String: Any]
    private let text: Hades2InstalledText
    private let localization: Hades2CatalogLocalization
    private var observation = Hades2ResidentObservation()
    private var frames: [Row]
    let requests: [Row]
    private(set) var dispatched = [String]()
    private(set) var replays = 0
    private(set) var revalidations = 0

    init(dataDirectory: URL) throws {
        let fixture = try JSONSerialization.jsonObject(with: Data(contentsOf: dataDirectory)) as! Row
        text = Hades2InstalledText(fixture["text"] as! [String: String])
        localization = Hades2CatalogLocalization(text: text,
            terminology: URL(fileURLWithPath: fixture["terminology"] as! String), displayName: "Hades II")
        frames = fixture["frames"] as! [Row]
        requests = fixture["requests"] as! [Row]
    }

    func dispatch(_ command: String, params: Row, requestID: String) throws -> WorkerReply {
        let frame = frames.removeFirst()
        precondition(frame["command"] as? String == command)
        dispatched.append(requestID)
        if let records = frame["text"] as? [String: String] { text.records = records }
        let payload = frame["payload"] as! Row
        let result: Row
        switch command {
        case "status":
            result = try observation.consume(payload, revalidateText: { self.revalidations += 1 },
                                             localize: localization.localize).payload
        case "catalog":
            precondition(observation.acceptsCatalog(payload, requested: params["generation"] as! String))
            result = try localization.localize(payload)
        default:
            preconditionFailure("Unexpected offline fixture command")
        }
        return WorkerReply(result, target: ["kind": "process", "pid": 4242])
    }

    func replyReplayed() { replays += 1 }
    func close() { precondition(frames.isEmpty) }
}

func verifyOfflineRecordedProjection(_ url: URL) throws {
    let adapter = try OfflineRecordedProjection(dataDirectory: url)
    let router = try WorkerRouter(adapter: adapter)
    let encoded = try adapter.requests.map { try router.route($0) }
    adapter.close()
    let replies = try encoded.map { try JSONSerialization.jsonObject(with: $0) }
    let receipt: [String: Any] = [
        "replies": replies,
        "replayedBytes": encoded[2] == encoded[3],
        "dispatched": adapter.dispatched,
        "replays": adapter.replays,
        "revalidations": adapter.revalidations,
    ]
    FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: receipt))
}
