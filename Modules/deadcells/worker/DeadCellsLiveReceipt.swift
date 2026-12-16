import Foundation

/// The Direct consumer's request packets (backend/runtime/fields.py
/// REQUEST_HEADER: sequence, operation, value, issued run, target).
enum DeadCellsLivePacket {
    static let status: Int32 = 0
    static let money: Int32 = 1
    static let moneyRange: ClosedRange<Int> = 0...99_999_999

    /// The packet for one mailbox command. Its sequence must be the mailbox's own.
    static func encode(sequence: UInt64, operation: Int32, value: Int32 = 0, run: Int32 = 0) -> Data? {
        guard let number = Int32(exactly: sequence), number > 0 else { return nil }
        var packet = Data()
        for word in [number, operation, value, run, 0] {
            var little = word.littleEndian
            withUnsafeBytes(of: &little) { packet.append(contentsOf: $0) }
        }
        return packet
    }
}

/// Native refusals that prove a request changed nothing. A readback that
/// differs from a write (-1105) is an unknown outcome, never a refusal.
enum DeadCellsLiveRefusal: Int32 {
    case notInRun = -1100, unsupported = -1101, malformed = -1102, invalidValue = -1103, layoutMismatch = -1104

    var failure: WorkerFailure {
        switch self {
        case .notInRun: return WorkerFailure("runtime_not_ready", "deadcells.live.waitingForRun")
        case .unsupported, .malformed: return WorkerFailure("operation_failed", "deadcells.live.actionUnavailable")
        case .invalidValue: return WorkerFailure("invalid_value", "deadcells.error.invalidValue")
        case .layoutMismatch: return WorkerFailure("incompatible", "deadcells.live.unsupportedBuild")
        }
    }
}

/// One Direct receipt: the overlay's 82-token observation line, in which the
/// native consumer fills only what it reads and writes "-" for the rest.
/// Only the observed values reach the live state.
struct DeadCellsLiveReceipt: Equatable {
    /// Sequence and run, the FIELDS values, then the trailing tokens.
    static let fieldCount = 60
    static let trailingCount = 20
    static let tokenCount = 2 + fieldCount + trailingCount
    /// FIELDS positions of the values the consumer reads.
    static let observedFields = [("money", 0), ("cells", 1), ("life", 3), ("maxLife", 4)]
    static let profileGenerationField = 33
    /// Trailing positions: the action outcome placeholder, level ID and scene.
    static let outcomeToken = 2, levelToken = 4, sceneToken = 5

    let sequence: UInt64
    let runID: Int32
    let values: [String: Int32]
    let profileGeneration: Int32
    let levelID: String?
    let sceneID: Int32

    var money: Int32 { values["money"]! }

    /// Nil for anything but this layout from this command. A token the
    /// consumer does not observe must be "-", so nothing unread is shown.
    init?(_ text: String, sequence: UInt64) {
        let tokens = text.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
        guard tokens.count == Self.tokenCount, tokens[0] == String(sequence), let run = Int32(tokens[1]) else {
            return nil
        }
        let fields = tokens[2..<(2 + Self.fieldCount)].map { $0 }
        let trailing = tokens[(2 + Self.fieldCount)...].map { $0 }
        var values = [String: Int32]()
        for (name, index) in Self.observedFields {
            guard let value = Int32(fields[index]) else { return nil }
            values[name] = value
        }
        guard let generation = Int32(fields[Self.profileGenerationField]) else { return nil }
        let read = Set(Self.observedFields.map { $0.1 } + [Self.profileGenerationField])
        let kept: Set<Int> = [Self.outcomeToken, Self.levelToken, Self.sceneToken]
        guard fields.indices.allSatisfy({ read.contains($0) || fields[$0] == "-" }),
              trailing[Self.outcomeToken] == "blocked", let scene = Int32(trailing[Self.sceneToken]),
              trailing.indices.allSatisfy({ kept.contains($0) || trailing[$0] == "-" }) else { return nil }
        let level = trailing[Self.levelToken]
        guard !level.isEmpty, level.utf8.allSatisfy({ (0x21...0x7e).contains($0) }) else { return nil }
        self.sequence = sequence
        runID = run
        self.values = values
        profileGeneration = generation
        levelID = level == "-" ? nil : level
        sceneID = scene
    }

    /// The worker's live-state shape. Gold is the only value this route writes.
    func live(pid: Int32) -> [String: Any] {
        let rows: [[String: Any]] = Self.observedFields.map { field in
            ["id": field.0, "value": Int(values[field.0]!), "editable": field.0 == "money"]
        }
        var encounter: [String: Any] = ["sceneId": Int(sceneID)]
        if let levelID { encounter["levelId"] = levelID }
        return ["phase": "ready", "pid": Int(pid), "runId": Int(runID), "rows": rows, "encounter": encounter]
    }
}

/// What one Direct read showed: no game, a game outside a run, or a run.
enum DeadCellsLiveRead {
    case stopped
    case waiting(pid: Int32)
    case ready(pid: Int32, receipt: DeadCellsLiveReceipt)
}

/// A gold request issued for a run that has since ended. The consumer read
/// the new run instead of writing, so nothing changed.
struct DeadCellsLiveStale: Error {
    let pid: Int32
    let receipt: DeadCellsLiveReceipt
}

/// A live run reached without the launch-time overlay (#1359). Only a build
/// that supplies one routes live commands to it; the product does not yet.
protocol DeadCellsLiveRoute: AnyObject {
    /// Connect to the running game on first use, then read it.
    func observe() throws -> DeadCellsLiveRead
    /// Set gold in the observed run and confirm it by readback.
    func setGold(_ value: Int) throws -> DeadCellsLiveRead
    func close()
}
