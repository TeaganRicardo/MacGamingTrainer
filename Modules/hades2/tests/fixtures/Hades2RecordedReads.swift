import Foundation

/// The selected diagnostic uses the same manifest, Host, adapter and wire as the regular build.
/// Only this fixture can turn a synthetic transcript into resident reads.
private final class RecordedReads: Hades2ResidentReads {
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
    func acknowledge() throws {
        let detail = read("ack")
        if !detail.isEmpty { throw Hades2ResidentObservation.Failure(String(decoding: detail, as: UTF8.self)) }
    }
}

extension Hades2Worker {
    convenience init(dataDirectory: URL) throws {
        let root = WorkerConfiguration.manifestURL.deletingLastPathComponent()
        let source = try RecordedReads(root.appendingPathComponent("transcript.json"))
        let text = Hades2InstalledText(game: root.appendingPathComponent("Fixture.app"))
        self.init(reader: Hades2SnapshotReader(source: source, text: text))
    }
}
