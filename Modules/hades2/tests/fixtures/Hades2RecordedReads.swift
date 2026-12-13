import Darwin
import Foundation

/// The selected diagnostic uses the same manifest, Host, adapter and wire as the regular build.
/// Only this fixture can turn a synthetic transcript into resident reads.
private final class RecordedReads: Hades2ResidentSource {
    private struct Transcript: Decodable {
        let pid: Int32
        let identity: String?
        let refused: Bool?
        let resultLimit: Int
        let seconds: Int
        let frames: [[String]]
    }

    private let transcript: Transcript
    private let closeLog: URL
    private var closeCount = 0
    private var cursor = 0
    var tainted = false
    var lifetime: ProcessLifetime { ProcessLifetime(pid: transcript.pid, identity: transcript.identity) }
    var refused: ProcessLifetime? { transcript.refused == true ? lifetime : nil }

    func targets() throws -> [String: String?] {
        let data = read("observe")
        guard let rows = try JSONDecoder().decode([String: String?]?.self, from: data) else {
            throw NSError(domain: NSPOSIXErrorDomain, code: 5,
                          userInfo: [NSLocalizedDescriptionKey: "[Errno 5] fixture"])
        }
        return rows
    }

    var resultLimit: Int { transcript.resultLimit }
    var pageTimeout: Duration { .seconds(transcript.seconds) }

    init(_ file: URL) throws {
        closeLog = file.appendingPathExtension("closed")
        transcript = try JSONDecoder().decode(Transcript.self, from: Data(contentsOf: file))
    }

    func close(allowSpeedReset: Bool) throws {
        closeCount += 1
        let record: [String: Any] = ["calls": closeCount, "frames": cursor, "allowSpeedReset": allowSpeedReset]
        try JSONSerialization.data(withJSONObject: record).write(to: closeLog)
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
        let manifest = try BackendFiles.json(Data(contentsOf: WorkerConfiguration.manifestURL))
        let scans = root.appendingPathComponent("scans.json")
        if FileManager.default.fileExists(atPath: scans.path) {
            var frames = try JSONDecoder().decode([[String: String]?].self, from: Data(contentsOf: scans)).makeIterator()
            var selected = [String: String]()
            let probe = try BackendTargetProbe(targetApplication: manifest["targetApplication"] as! Object,
                candidates: {
                    guard let rows = frames.next()! else {
                        throw NSError(domain: NSPOSIXErrorDomain, code: 5,
                                      userInfo: [NSLocalizedDescriptionKey: "[Errno 5] fixture"])
                    }
                    selected = rows
                    return rows.keys.map { .init(pid: Int32($0)!, command: "Hades II") }
                }, path: { selected[String($0)]! + "/Contents/MacOS/Hades II" }, identify: { _ in nil })
            let presence = Hades2Presence(directory: dataDirectory, probe: probe)
            let pinned = root.appendingPathComponent("Selected.app").resolvingSymlinksInPath()
            let startup: Hades2Installation = FileManager.default.fileExists(atPath: pinned.path)
                ? .selected(bundle: pinned, text: Hades2InstalledText(game: pinned)) : .missing
            let codec = Hades2SaveCodec(installation: startup, manifest: manifest)
            let saves = try WorkerSave(dataDirectory: dataDirectory, codec: codec, running: { false })
            self.init(reader: nil, presence: presence, saves: (saves, codec),
                      profiles: try Hades2Profiles(directory: dataDirectory, home: root, manifest: manifest, recovery: presence.recovery()))
            return
        }
        let transcript = root.appendingPathComponent("transcript.json")
        let owned = FileManager.default.fileExists(atPath: root.appendingPathComponent("child").path)
        let recorded = !owned && FileManager.default.fileExists(atPath: transcript.path) ? try RecordedReads(transcript) : nil
        var candidates: [String: String?] = [:]
        let probe = try BackendTargetProbe(targetApplication: ["executablePathSuffix": "Fixture.app/Contents/MacOS/Sample"],
            candidates: {
                candidates = try recorded?.targets() ?? [:]
                return candidates.keys.map { .init(pid: Int32($0)!, command: "Sample") }
            }, path: { _ in root.appendingPathComponent("Fixture.app/Contents/MacOS/Sample").path },
            identify: { pid in
                guard let token = candidates[String(pid)] ?? nil else { return nil }
                return ProcessLifetime(pid: pid, identity: token)
            })
        let presence = Hades2Presence(directory: dataDirectory, probe: probe, refusedImage: recorded?.refused)
        let source: any Hades2ResidentSource
        if owned {
            source = try Self.ownedMailbox(root)
        } else if let recorded {
            source = recorded
        } else {
            self.init(reader: nil, presence: presence,
                      profiles: try Hades2Profiles(directory: dataDirectory, home: root, manifest: manifest, recovery: presence.recovery()))
            return
        }
        let text = Hades2InstalledText(game: root.appendingPathComponent("Fixture.app"))
        self.init(reader: Hades2SnapshotReader(source: source, text: text), presence: presence)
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
