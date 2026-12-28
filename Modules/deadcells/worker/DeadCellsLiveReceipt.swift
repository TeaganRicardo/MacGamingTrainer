import Foundation

/// The Direct consumer's request packets (tools/overlay_fields.py
/// REQUEST_HEADER: sequence, operation, value, issued run, target).
enum DeadCellsLivePacket {
    static let status: Int32 = 0

    /// The packet for one mailbox command. Its sequence must be the mailbox's own.
    /// Payload bytes follow the 20-byte REQUEST_HEADER unchanged.
    static func encode(sequence: UInt64, operation: Int32, value: Int32 = 0, run: Int32 = 0,
                       target: Int32 = 0, payload: Data = Data()) -> Data? {
        guard let number = Int32(exactly: sequence), number > 0 else { return nil }
        var packet = Data()
        for word in [number, operation, value, run, target] {
            var little = word.littleEndian
            withUnsafeBytes(of: &little) { packet.append(contentsOf: $0) }
        }
        packet.append(payload)
        return packet
    }
}

/// One value a receipt reports, typed as its overlay_fields.py FIELDS kind.
enum DeadCellsLiveValue: Codable, Equatable {
    case integer(Int32)
    case number(Double)
    case boolean(Bool)

    enum Kind { case integer, number, boolean }

    /// The token as this kind, or nil. A number is finite and plainly written.
    init?(_ token: String, as kind: Kind) {
        switch kind {
        case .integer:
            guard let value = Int32(token) else { return nil }
            self = .integer(value)
        case .number:
            guard !token.isEmpty, token.utf8.allSatisfy({ "0123456789.-+e".utf8.contains($0) }),
                  let value = Double(token), value.isFinite else { return nil }
            self = .number(value)
        case .boolean:
            guard token == "true" || token == "false" else { return nil }
            self = .boolean(token == "true")
        }
    }

    /// The scalar command and retained proof use the same wire precision.
    func matches(_ expected: Self, decimal: Bool) -> Bool {
        if decimal, case .number(let left) = self, case .number(let right) = expected {
            let scale = DeadCellsLiveWrite.decimalScale
            return (left * scale).rounded(.toNearestOrEven) == (right * scale).rounded(.toNearestOrEven)
        }
        return self == expected
    }

    var json: Any {
        switch self {
        case .integer(let value): return Int(value)
        case .number(let value): return value
        case .boolean(let value): return value
        }
    }
}

/// A plain field the Direct consumer writes in the observed run and reads
/// back in the same receipt: overlay_fields.py's live_set operation and argument.
/// Only these factories make one, so every write is in range.
struct DeadCellsLiveWrite: Equatable {
    /// overlay_fields.py EDITABLE operations for live_set writes supported by the
    /// Direct live codec (value fields plus reversible R-class toggles).
    static let operations: [String: Int32] = [
        "money": 1, "gameTimeS": 12, "stopGameTime": 13,
        "invincible": 125, "infiniteGold": 136,
    ]
    static let editableRowFields: Set<String> = ["money", "gameTimeS", "stopGameTime"]
    static let moneyRange: ClosedRange<Int> = 0...99_999_999
    static let gameTimeRange: ClosedRange<Double> = 0...604_800
    /// overlay_fields.py DECIMAL_SCALE: game time travels in hundredths.
    static let decimalScale = 100.0

    let field: String
    let operation: Int32
    let argument: Int32
    /// The receipt value that confirms the write.
    let expected: DeadCellsLiveValue

    private init(_ field: String, argument: Int32, expected: DeadCellsLiveValue) {
        self.field = field
        operation = Self.operations[field]!
        self.argument = argument
        self.expected = expected
    }

    static func money(_ value: Int) -> DeadCellsLiveWrite? {
        guard moneyRange.contains(value), let gold = Int32(exactly: value) else { return nil }
        return DeadCellsLiveWrite("money", argument: gold, expected: .integer(gold))
    }

    /// Seconds, rounded to hundredths with ties to even. The
    /// consumer stores the hundredths over 100, as the overlay does, so the
    /// receipt carries exactly that binary64.
    static func gameTime(_ seconds: Double) -> DeadCellsLiveWrite? {
        guard seconds.isFinite, gameTimeRange.contains(seconds),
              let hundredths = Int32(exactly: (seconds * decimalScale).rounded(.toNearestOrEven)) else { return nil }
        return DeadCellsLiveWrite("gameTimeS", argument: hundredths,
                                  expected: .number(Double(hundredths) / decimalScale))
    }

    static func stopGameTime(_ stopped: Bool) -> DeadCellsLiveWrite {
        DeadCellsLiveWrite("stopGameTime", argument: stopped ? 1 : 0, expected: .boolean(stopped))
    }

    static func toggle(_ field: String, enabled: Bool) -> DeadCellsLiveWrite? {
        guard field == "invincible" || field == "infiniteGold" else { return nil }
        return DeadCellsLiveWrite(field, argument: enabled ? 1 : 0, expected: .boolean(enabled))
    }

    func confirmed(by receipt: DeadCellsLiveReceipt) -> Bool {
        if let value = receipt.values[field] { return value == expected }
        guard case .boolean(let flag) = expected,
              let token = receipt.fieldToken(field) else { return false }
        return token == (flag ? "true" : "false")
    }
}

/// The statuses the native library sends for a request that changed nothing
/// (`mgtMailboxStatusProvesUnevaluated`). Any other status, such as -1105 for
/// an aborted command, is an unknown outcome and never a refusal.
enum DeadCellsLiveRefusal: Int32 {
    case notInRun = -1100, malformed = -1102, layoutMismatch = -1104
    /// The game was drawing frames but not running its update, as while it loads.
    case notStarted = -1106
    // A terminal bridge response without readable effect evidence; never a definite refusal.
    static let completedUnreadableStatus: Int32 = -1107

    var failure: WorkerFailure {
        switch self {
        case .notInRun, .notStarted: return WorkerFailure("runtime_not_ready", "deadcells.live.waitingForRun")
        case .malformed: return WorkerFailure("operation_failed", "deadcells.live.actionUnavailable")
        case .layoutMismatch: return WorkerFailure("incompatible", "deadcells.live.unsupportedBuild")
        }
    }
}

/// One Direct receipt: the overlay's observation line produced by
/// Boot.update (or a stand-in fixture). Strictly validates sequence, run ID,
/// token count, and typed core fields while preserving the full wire record.
struct DeadCellsLiveReceipt: Equatable {
    /// Sequence and run, the FIELDS values, then the trailing tokens.
    static let fieldCount = 60
    static let trailingCount = 20
    static let tokenCount = 2 + fieldCount + trailingCount
    /// FIELDS positions and kinds of the core observed values, in FIELDS order.
    /// Game time is "-" when the game holds no finite value.
    static let observedFields: [(name: String, index: Int, kind: DeadCellsLiveValue.Kind)] = [
        ("money", 0, .integer), ("cells", 1, .integer), ("debt", 2, .integer), ("life", 3, .integer),
        ("maxLife", 4, .integer), ("curseCounter", 9, .integer), ("gameTimeS", 11, .number),
        ("stopGameTime", 12, .boolean),
    ]
    static let toggleFieldIndices: [String: Int] = ["invincible": 17, "infiniteGold": 24]
    static let profileGenerationField = 33
    /// Trailing positions: the action outcome token, level ID, scene
    /// and whether the map is revealed.
    static let outcomeToken = 2, levelToken = 4, sceneToken = 5, mapRevealedToken = 8

    let sequence: UInt64
    let runID: Int32
    let values: [String: DeadCellsLiveValue]
    let profileGeneration: Int32
    let metricOwner: Int32?
    let outcome: String
    let levelID: String?
    let sceneID: Int32
    let mapRevealed: Bool
    let rawTokens: [String]

    var money: Int32 {
        guard case let .integer(value)? = values["money"] else {
            preconditionFailure("DeadCellsLiveReceipt always carries money.")
        }
        return value
    }

    func fieldToken(_ name: String) -> String? {
        guard let index = Self.toggleFieldIndices[name], rawTokens.count > 2 + index else { return nil }
        return rawTokens[2 + index]
    }

    /// ASCII Unit Separator used between receipt tokens so dynamic tokens may
    /// contain spaces or non-ASCII text without ambiguity.
    static let separator: Character = "\u{1f}"

    static func validToken(_ token: String) -> Bool {
        !token.isEmpty && token.unicodeScalars.allSatisfy { $0.value >= 0x20 && $0.value != 0x7f }
    }

    /// Nil for anything but a valid receipt for this command sequence.
    init?(_ text: String, sequence: UInt64) {
        let tokens = text.split(separator: Self.separator, omittingEmptySubsequences: false).map(String.init)
        guard (Self.tokenCount...Self.tokenCount + 2).contains(tokens.count),
              tokens[0] == String(sequence), let run = Int32(tokens[1]) else { return nil }
        if tokens.count > Self.tokenCount {
            guard DeadCellsMetricLocks.decode(tokens[Self.tokenCount]) != nil else { return nil }
        }
        if tokens.count == Self.tokenCount + 2 {
            guard let owner = DeadCellsLiveFields.metricOwner(tokens[Self.tokenCount + 1]) else { return nil }
            metricOwner = owner
        } else { metricOwner = nil }
        guard tokens.allSatisfy(Self.validToken) else { return nil }
        let fields = Array(tokens[2..<(2 + Self.fieldCount)])
        let trailing = Array(tokens[(2 + Self.fieldCount)...])
        var values = [String: DeadCellsLiveValue]()
        for field in Self.observedFields {
            let token = fields[field.index]
            if field.kind == .number && token == "-" { continue }
            guard let value = DeadCellsLiveValue(token, as: field.kind) else { return nil }
            values[field.name] = value
        }
        guard let generation = Int32(fields[Self.profileGenerationField]),
              let scene = Int32(trailing[Self.sceneToken]),
              case .boolean(let revealed)? = DeadCellsLiveValue(trailing[Self.mapRevealedToken], as: .boolean) else {
            return nil
        }
        let level = trailing[Self.levelToken]
        self.sequence = sequence
        runID = run
        self.values = values
        profileGeneration = generation
        outcome = trailing[Self.outcomeToken]
        levelID = level == "-" ? nil : level
        sceneID = scene
        mapRevealed = revealed
        rawTokens = tokens
    }

    /// The worker's live-state shape.
    func live(pid: Int32) -> [String: Any] {
        let rows: [[String: Any]] = Self.observedFields.compactMap { field -> [String: Any]? in
            guard let value = values[field.name] else { return nil }
            return ["id": field.name, "value": value.json,
                    "editable": DeadCellsLiveWrite.editableRowFields.contains(field.name)]
        }
        var encounter: [String: Any] = ["sceneId": Int(sceneID), "mapRevealed": mapRevealed]
        if let levelID { encounter["levelId"] = levelID }
        return ["phase": "ready", "pid": Int(pid), "runId": Int(runID), "rows": rows, "encounter": encounter]
    }
}

/// What one Direct read showed: no connected game, a game outside a run, or a run.
enum DeadCellsLiveRead {
    case stopped
    case waiting(pid: Int32, verifiedNoRun: Bool = false)
    case ready(pid: Int32, receipt: DeadCellsLiveReceipt)
}

/// A write issued for a run that has since ended. The consumer read the new
/// run instead of writing, so nothing changed.
struct DeadCellsLiveStale: Error {
    let pid: Int32
    let receipt: DeadCellsLiveReceipt
}

/// One request for the Direct live route: overlay_fields.py REQUEST_HEADER fields
/// (operation, value, issued run, target) plus the operation payload bytes.
struct DeadCellsLiveRequest {
    let method: String
    let operation: Int32
    let value: Int32
    let run: Int32
    let target: Int32
    let payload: Data
    /// The Host's ID, when a later worker can settle this command from its receipt.
    let recoverableID: String?
    /// Every submitted mutation has an identity; only selected requests have
    /// enough evidence to recover an interrupted receipt.
    let requestID: String?
    let recoveryContext: Data?
    let affectsPreferences: Bool

    init(method: String, operation: Int32, value: Int32 = 0, run: Int32, target: Int32 = 0,
         payload: Data = Data(), recoverableID: String? = nil, requestID: String? = nil,
         recoveryContext: Data? = nil, affectsPreferences: Bool = false) {
        self.method = method
        self.operation = operation
        self.value = value
        self.run = run
        self.target = target
        self.payload = payload
        self.recoverableID = recoverableID
        self.requestID = requestID ?? recoverableID
        self.recoveryContext = recoveryContext
        self.affectsPreferences = affectsPreferences
    }
}

/// How the session classifies a decoded receipt for one command.
enum DeadCellsLiveVerdict {
    /// The receipt confirms the command and its readback.
    case accepted
    /// The issued run ended; the receipt is a fresh read of the new run.
    case stale
    /// A confirmed outcome that refused the change and leaves the target
    /// stale; its fresh state belongs in the error reply.
    case targetChanged(WorkerFailure)
    /// A readback mismatch on a game method; its fresh state belongs in the
    /// error reply.
    case mismatch(WorkerFailure)
    /// A confirmed refusal whose fresh state does not enter the error reply.
    case refused(WorkerFailure)
    /// The receipt contradicts the request or is unrecognized: unknown outcome.
    case contradicted
}

/// A confirmed receipt whose action outcome refused the command or contradicted
/// its readback. The fresh receipt state is already recorded.
struct DeadCellsLiveMismatch: Error {
    let pid: Int32
    let receipt: DeadCellsLiveReceipt
    let failure: WorkerFailure
    let stateful: Bool
}

/// Unresolved effect evidence belongs to the Worker, not its transient view.
struct DeadCellsUnresolvedEffect {
    let method: String
    let requestID: String?
    let affectsPreferences: Bool
}

enum DeadCellsMetricOpportunity {
    case stopped, waiting, ready(Int32), unavailable
}

/// A live run reached over the Direct route (#1724).
protocol DeadCellsLiveRoute: AnyObject {
    /// Launch Dead Cells via Steam when no instance is running. Never connects.
    func launch() throws
    /// Read the connected game. Without a connection, `attaching` first connects
    /// to the running game; otherwise the read is `.stopped`.
    func observe(attaching: Bool) throws -> DeadCellsLiveRead
    /// Whether this process is still the running game. Nothing reaches the game.
    func runs(_ pid: Int32) -> Bool
    /// Write one plain field in the observed run and confirm it by readback.
    func set(_ write: DeadCellsLiveWrite) throws -> DeadCellsLiveRead
    /// Send one live command packet in the observed run and classify its receipt.
    func perform(_ request: DeadCellsLiveRequest,
                 verdict: @escaping (DeadCellsLiveReceipt) -> DeadCellsLiveVerdict) throws -> DeadCellsLiveRead
    /// Settle a lost worker's command from the receipt the game kept.
    func recoverOutcome(requestID: String) throws -> Bool
    func unresolvedEffects() throws -> [DeadCellsUnresolvedEffect]
    /// Observe lifecycle hints scoped to this route's installed game lease.
    func makeLifecycleObserver(emit: @escaping (UUID, UInt64, BackendLifecycleSignal) -> Void) -> (any WorkerLifecycleObserver)?
    func metricPreEntry(_ opportunity: DeadCellsMetricOpportunity) -> MetricPreEntry?
    func close()
}

extension DeadCellsLiveRoute {
    func launch() throws {
        throw WorkerFailure("unsupported_platform", "deadcells.live.unsupportedPlatform")
    }
    func metricPreEntry(_ opportunity: DeadCellsMetricOpportunity) -> MetricPreEntry? { nil }
    func recoverOutcome(requestID: String) throws -> Bool { false }
    func unresolvedEffects() throws -> [DeadCellsUnresolvedEffect] { [] }
    func makeLifecycleObserver(emit: @escaping (UUID, UInt64, BackendLifecycleSignal) -> Void) -> (any WorkerLifecycleObserver)? { nil }
}
