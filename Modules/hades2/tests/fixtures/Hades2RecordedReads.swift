import Darwin
import Foundation

/// The selected diagnostic uses the same manifest, Host, adapter and wire as the regular build.
/// Only this fixture can turn a synthetic transcript into resident reads.
private final class RecordedReads: Hades2ResidentSource {
    private struct Transcript: Decodable {
        let pid: Int
        let resultLimit: Int
        let seconds: Int
        let frames: [[String]]
    }

    private let transcript: Transcript
    private var cursor = 0
    var tainted = false
    var pid: Int { transcript.pid }
    var resultLimit: Int { transcript.resultLimit }
    var pageTimeout: Duration { .seconds(transcript.seconds) }

    init(_ file: URL) throws {
        transcript = try JSONDecoder().decode(Transcript.self, from: Data(contentsOf: file))
    }

    private func read(_ command: String) -> Data {
        let frame = transcript.frames[cursor]
        precondition(frame[0] == command, "Expected \(frame[0]); received \(command)")
        cursor += 1
        return Data(frame[1].utf8)
    }

    func status(acknowledgedRevision: Int?) -> Data { read("status:\(acknowledgedRevision ?? 0)") }
    func catalog(generation: String) -> Data { read("catalog:" + generation) }
    func page(offset: Int, catalogGeneration: String?) -> Data { read("page:\(catalogGeneration ?? ""):\(offset)") }
    func setResource(_ change: Hades2ResourceChange, acknowledgedRevision: Int) throws -> Data {
        throw WorkerFailure("operation_failed", "host.backend.error.operationFailed")
    }
    func acknowledge(_ receipt: [String: Any]?) throws {
        let detail = read("ack")
        if !detail.isEmpty { throw Hades2ResidentObservation.Failure(String(decoding: detail, as: UTF8.self)) }
    }
}

extension Hades2Worker {
    convenience init(dataDirectory: URL) throws {
        let root = WorkerConfiguration.manifestURL.deletingLastPathComponent()
        let source: any Hades2ResidentSource
        if FileManager.default.fileExists(atPath: root.appendingPathComponent("child").path) {
            source = try Self.ownedMailbox(root)
        } else if FileManager.default.fileExists(atPath: root.appendingPathComponent("transcript.json").path) {
            source = try RecordedReads(root.appendingPathComponent("transcript.json"))
        } else {
            let manifest = try BackendFiles.json(Data(contentsOf: WorkerConfiguration.manifestURL))
            self.init(reader: nil, profiles: try Hades2Profiles(directory: dataDirectory, manifest: manifest))
            return
        }
        let text = Hades2InstalledText(game: root.appendingPathComponent("Fixture.app"))
        self.init(reader: Hades2SnapshotReader(source: source, text: text))
    }

    private static func ownedMailbox(_ root: URL) throws -> Hades2Mailbox {
        let info = try String(contentsOf: root.appendingPathComponent("child"), encoding: .utf8).split(separator: " ")
        let pid = pid_t(info[0])!
        let lifetime = ProcessLifetime.identify(pid)!
        let target = BackendTarget(lifetime: lifetime,
                                   executable: TrainerTargetExecutable(TrainerTargetExecutable.path(for: pid)!))
        let journal = RuntimeRecoveryJournal(path: root.appendingPathComponent("recovery-\(info[1]).json"),
                                             codec: JournalFormat.receipts(version: 1))
        let session = RuntimeTargetSession<Void, String>(journal: journal, desired: ())
        let binding = try session.bind(target)
        let endpoint = try MailboxEndpoint(
            tag: "ownedh2", pid: pid, game: UUID(uuidString: "01020304-0506-0708-090a-0b0c0d0e0f10")!,
            helperFile: root.appendingPathComponent("owned.dylib"), cpu: CPU_TYPE_ARM64,
            isCurrent: {
                session.binding == binding && ProcessLifetime.identify(pid)?.same(lifetime) == true
            })
        let mailbox = try Hades2Mailbox(endpoint: endpoint, lifetime: lifetime, journal: journal,
                                       timeout: ["stopped", "expired"].contains(String(info[1])) ? 0.1 : 2)
        if info[1] == "rebound" { _ = try session.bind(target) }
        return mailbox
    }
}
