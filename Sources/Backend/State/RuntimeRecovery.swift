import Foundation

/// The persisted identity is the Python worker's UTC ps token, not a wall-clock
/// string in the machine's current locale. Old zone-less dates are incomparable.
struct ProcessLifetime: Equatable {
    let pid: Int32
    let identity: String?

    static let prefix = "ps-utc-v1:"

    private var start: String? {
        guard let value = identity?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty, value.unicodeScalars.allSatisfy({ $0 == " " || !$0.properties.isWhitespace &&
                  ![.control, .format, .privateUse, .unassigned].contains($0.properties.generalCategory)
              }) else { return nil }
        if value.hasPrefix(Self.prefix) {
            let date = value.dropFirst(Self.prefix.count).split(separator: " ").joined(separator: " ")
            return date.isEmpty ? nil : Self.prefix + date
        }
        return value.contains(" ") ? nil : value
    }

    var nativeReceiptStartToken: String? {
        guard pid > 0, let start, (1...512).contains(start.utf8.count) else { return nil }
        return start
    }

    func same(_ previous: Self) -> Bool {
        guard let start else { return false }
        return pid == previous.pid && start == previous.start
    }

    func replaces(_ previous: Self) -> Bool {
        guard pid > 0, previous.pid > 0, let start else { return false }
        return pid != previous.pid || previous.start.map { start != $0 } == true
    }
}

enum RecoveryFailure: Error, Equatable {
    case lifetime, unknown, confirmed
}

enum RecoveryOutcome: String {
    case unknown, confirmed
}

/// The native owner binds an exact request byte sequence to a sequence in
/// one lease generation. A visually equal Unicode string is not evidence.
struct OwnedMailboxReceiptKey: Equatable {
    let generationHigh: UInt64
    let generationLow: UInt64
    let sequence: UInt64
    let requestID: String

    init?(generationHigh: UInt64, generationLow: UInt64, sequence: UInt64, requestID: String) {
        guard generationHigh != 0 || generationLow != 0, sequence != 0,
              (1...512).contains(requestID.utf8.count) else { return nil }
        self.generationHigh = generationHigh
        self.generationLow = generationLow
        self.sequence = sequence
        self.requestID = requestID
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.generationHigh == rhs.generationHigh && lhs.generationLow == rhs.generationLow &&
            lhs.sequence == rhs.sequence && lhs.requestID.utf8.elementsEqual(rhs.requestID.utf8)
    }

    var storedGeneration: [String: String] {
        ["generationHigh": String(generationHigh), "generationLow": String(generationLow), "sequence": String(sequence)]
    }

    init?(storedGeneration: Any, requestID: String?) {
        guard let values = storedGeneration as? [String: String],
              Set(values.keys) == ["generationHigh", "generationLow", "sequence"],
              let high = Self.storedUInt64(values["generationHigh"]),
              let low = Self.storedUInt64(values["generationLow"]),
              let sequence = Self.storedUInt64(values["sequence"]), let requestID else { return nil }
        self.init(generationHigh: high, generationLow: low, sequence: sequence, requestID: requestID)
    }

    private static func storedUInt64(_ string: String?) -> UInt64? {
        guard let string, let number = UInt64(string), String(number) == string else { return nil }
        return number
    }
}

/// Names a retired lease's receipt: that lease's generation and the sequence
/// of its command. A worker journals it before it submits the command.
struct MailboxRetainedKey: Equatable {
    let generationHigh: UInt64
    let generationLow: UInt64
    let sequence: UInt64
}

/// The game's copy of a receipt whose producer was lost before acknowledging it.
struct MailboxRetainedReceipt: Equatable {
    let key: MailboxRetainedKey
    let outcome: UInt32
    let status: Int32
    let bytes: Data
}

/// The lease through which a restarted worker reads and resolves the receipt a
/// lost worker left in the game.
protocol RetainedReceiptLease: AnyObject {
    var receiptPending: Bool { get }
    func readRetained(_ key: MailboxRetainedKey) throws -> MailboxRetainedReceipt
    func resolveRetained(_ key: MailboxRetainedKey, accept: Bool) throws
    func close() throws
}

extension OwnedMailboxReceiptKey {
    /// The key a restarted worker can settle `requestID` with, from the lease's
    /// next receipt key. Nil when no receipt could prove the request later.
    ///
    /// Key a request only if its one submission is its whole durable effect and
    /// its receipt, without the lost worker's memory, shows how it ended. A
    /// command that saves a setting after its receipt, polls, or sends more than
    /// once stays unkeyed: a proven receipt would hide its missing part.
    init?(_ next: MailboxRetainedKey?, requestID: String?, lifetime: ProcessLifetime) {
        guard let next, let requestID, lifetime.nativeReceiptStartToken != nil else { return nil }
        self.init(generationHigh: next.generationHigh, generationLow: next.generationLow,
                  sequence: next.sequence, requestID: requestID)
    }

    var retained: MailboxRetainedKey {
        MailboxRetainedKey(generationHigh: generationHigh, generationLow: generationLow, sequence: sequence)
    }
}

enum OwnedMailboxReceipt: Equatable {
    case completedOK(Data)
    case completedError(status: Int32, detail: Data)
    case notClaimedProven
    case inFlightOrUnknown
}

/// Session progress and recovery evidence answer different questions. A
/// detached observation can describe a prior record without claiming a live fence.
struct RuntimeLifecycle: Equatable {
    enum Phase { case detached, waitingForObservation, inFlight, blocked, ready }

    enum ObservedTarget {
        case notObserved, verifiedSame, unverified, verifiedReplacement

        init(_ observing: ProcessLifetime?, relativeTo recorded: ProcessLifetime) {
            guard let observing else { self = .notObserved; return }
            if observing.same(recorded) { self = .verifiedSame }
            else if observing.replaces(recorded) { self = .verifiedReplacement }
            else { self = .unverified }
        }
    }

    enum Recovery: Equatable {
        case none, journalWithoutReceipt, superseded
        case receipt(RecoveryOutcome, ObservedTarget)
    }

    let phase: Phase
    let recovery: Recovery

    static func project(bound: Bool, verifiedReady: Bool, busy: Bool, recovery: Recovery = .none) -> Self {
        let phase: Phase
        switch (bound, busy, recovery) {
        case (false, _, _): phase = .detached
        case (_, _, .receipt(.unknown, _)): phase = .blocked
        case (_, true, _): phase = .inFlight
        case (_, _, .receipt(.confirmed, _)), (_, _, .journalWithoutReceipt): phase = .blocked
        default: phase = verifiedReady ? .ready : .waitingForObservation
        }
        return .init(phase: phase, recovery: recovery)
    }
}

struct RecoveryRequest {
    let dispatchID = UUID()
    let lifetime: ProcessLifetime
    let identifier: String
}

struct RecoveryDocument {
    struct Entry {
        let id: String
        let method: String
        let requestID: String?
        var outcome: RecoveryOutcome
        var receipt: [String: Any]?
        var ownedMailbox: OwnedMailboxReceiptKey?

        var payload: [String: Any] {
            ["method": method, "requestId": requestID as Any, "outcome": outcome.rawValue, "receipt": receipt as Any]
        }
    }
    let lifetime: ProcessLifetime
    var requests: [Entry]
}

protocol RecoveryCodec {
    var exclusive: Bool { get }
    var supportsOwnedMailbox: Bool { get }
    func decode(_ document: [String: Any]) throws -> RecoveryDocument
    func encode(_ document: RecoveryDocument) -> [String: Any]
}

extension RecoveryCodec {
    var supportsOwnedMailbox: Bool { false }
}

/// A durable receipt is never a replay queue. A request is unknown before
/// dispatch; losing the worker or its reply cannot implicitly clear that fact.
final class RuntimeRecoveryJournal {
    let path: URL
    let codec: any RecoveryCodec
    // The legacy marker has no dispatch ID. Pin the published file so a
    // byte-identical replacement cannot reuse its inode, and keep the bytes
    // to detect an in-place edit. Only one reservation can be live.
    private var exclusiveOwner: (id: UUID, file: FileHandle, bytes: Data)?

    init(path: URL, codec: any RecoveryCodec) {
        self.path = path
        self.codec = codec
    }

    func read() throws -> RecoveryDocument? {
        guard let data = try BackendFiles.read(path) else { return nil }
        return try codec.decode(BackendFiles.json(data))
    }

    private func locked<T>(_ body: () throws -> T) throws -> T {
        try BackendFiles.withLock(at: path.appendingPathExtension("lock"), body)
    }

    private func write(_ document: RecoveryDocument, owner: UUID? = nil, exclusive: Bool = false) throws {
        if document.requests.isEmpty {
            try FileManager.default.removeItem(at: path)
            BackendFiles.syncDirectory(path.deletingLastPathComponent())
            exclusiveOwner = nil
            return
        }
        let data = try JSONSerialization.data(withJSONObject: codec.encode(document), options: [.sortedKeys])
        do { try BackendFiles.write(data, to: path, exclusive: exclusive) }
        catch let error as NSError where exclusive && error.domain == NSPOSIXErrorDomain && error.code == EEXIST {
            throw RecoveryFailure.unknown
        }
        if codec.exclusive, let owner {
            exclusiveOwner = (owner, try FileHandle(forReadingFrom: path), data)
        }
    }

    private func check(_ document: RecoveryDocument?, _ lifetime: ProcessLifetime, _ allowConfirmed: Bool) throws {
        guard let document else { return }
        guard lifetime.same(document.lifetime) else { throw RecoveryFailure.lifetime }
        if document.requests.contains(where: { $0.outcome == .unknown }) { throw RecoveryFailure.unknown }
        guard allowConfirmed else { throw RecoveryFailure.confirmed }
    }

    /// Only fresh identification, never a detach or a successful status read,
    /// can retire the unknown journal of a previous process lifetime.
    func prepare(_ lifetime: ProcessLifetime, allowConfirmed: Bool = false) throws {
        try locked {
            guard var document = try read() else { return }
            if lifetime.replaces(document.lifetime) {
                document.requests.removeAll()
                try write(document)
            } else {
                try check(document, lifetime, allowConfirmed)
            }
        }
    }

    /// A `receiptKey` lets a later worker settle this request from the game's
    /// retained receipt. A format that cannot store it leaves the row unprovable.
    func begin(
        _ lifetime: ProcessLifetime, method: String, requestID: String? = nil,
        receiptKey: OwnedMailboxReceiptKey? = nil, allowConfirmed: Bool = false
    ) throws -> RecoveryRequest {
        if let receiptKey, codec.supportsOwnedMailbox {
            return try beginOwnedMailbox(lifetime, method: method, key: receiptKey)
        }
        return try begin(lifetime, method: method, requestID: requestID, allowConfirmed: allowConfirmed,
                         ownedMailbox: nil)
    }

    /// Persist the binding before the application-owned native peer admits
    /// the request. Legacy and bootstrap reservations never have this key.
    func beginOwnedMailbox(
        _ lifetime: ProcessLifetime, method: String, key: OwnedMailboxReceiptKey
    ) throws -> RecoveryRequest {
        guard codec.supportsOwnedMailbox, lifetime.nativeReceiptStartToken != nil,
              !method.isEmpty else {
            throw RecoveryFailure.unknown
        }
        return try begin(lifetime, method: method, requestID: key.requestID, allowConfirmed: false, ownedMailbox: key)
    }

    private func begin(
        _ lifetime: ProcessLifetime, method: String, requestID: String?, allowConfirmed: Bool,
        ownedMailbox: OwnedMailboxReceiptKey?
    ) throws -> RecoveryRequest {
        try locked {
            let previous = codec.exclusive ? nil : try read()
            try check(previous, lifetime, allowConfirmed)
            var document = previous ?? RecoveryDocument(lifetime: lifetime, requests: [])
            let id = codec.exclusive ? method : UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
            document.requests.append(.init(id: id, method: method, requestID: requestID,
                                           outcome: .unknown, ownedMailbox: ownedMailbox))
            let request = RecoveryRequest(lifetime: document.lifetime, identifier: id)
            try write(document, owner: request.dispatchID, exclusive: codec.exclusive)
            return request
        }
    }

    /// Observe only a matching pending row, without settling it or lifting the
    /// fence. A successful probe of an old/replaced reservation is not usable.
    /// Both snapshots use the journal’s atomic publication, and need no write
    /// or lock-file creation. The native query may be called after reconnect.
    func queryOwnedMailbox(
        _ lifetime: ProcessLifetime, requestID: String,
        query: (OwnedMailboxReceiptKey, ProcessLifetime) throws -> OwnedMailboxReceipt
    ) throws -> OwnedMailboxReceipt {
        guard codec.supportsOwnedMailbox, let observedToken = lifetime.nativeReceiptStartToken else {
            return .inFlightOrUnknown
        }

        func pending() throws -> RecoveryDocument.Entry? {
            guard let document = try read(), document.lifetime.pid == lifetime.pid,
                  let storedToken = document.lifetime.nativeReceiptStartToken,
                  storedToken.utf8.elementsEqual(observedToken.utf8) else { return nil }
            let matches = document.requests.filter { $0.requestID?.utf8.elementsEqual(requestID.utf8) == true }
            guard matches.count == 1, let entry = matches.first, entry.outcome == .unknown,
                  entry.receipt == nil, entry.ownedMailbox != nil else { return nil }
            return entry
        }

        guard let before = try pending(), let key = before.ownedMailbox else { return .inFlightOrUnknown }
        let observed = try query(key, lifetime)
        guard observed != .inFlightOrUnknown,
              let after = try pending(), after.id == before.id, after.ownedMailbox == key else {
            return .inFlightOrUnknown
        }
        return observed
    }

    /// The only row a lost worker's retained receipt can settle: this lifetime's
    /// one unknown row, keyed before its submission, without a recorded receipt,
    /// whose request ID has exactly these bytes. Anything else proves nothing.
    func ownedMailboxRow(_ lifetime: ProcessLifetime, requestID: String) throws -> RecoveryDocument.Entry? {
        guard codec.supportsOwnedMailbox, let document = try read() else { return nil }
        return Self.ownedMailboxRow(in: document, lifetime, requestID: requestID).map { document.requests[$0] }
    }

    private static func ownedMailboxRow(in document: RecoveryDocument, _ lifetime: ProcessLifetime,
                                        requestID: String) -> Int? {
        guard lifetime.same(document.lifetime) else { return nil }
        let unknown = document.requests.indices.filter { document.requests[$0].outcome == .unknown }
        guard unknown.count == 1, let index = unknown.first else { return nil }
        let row = document.requests[index]
        guard row.receipt == nil, let key = row.ownedMailbox,
              row.requestID?.utf8.elementsEqual(requestID.utf8) == true,
              key.requestID.utf8.elementsEqual(requestID.utf8) else { return nil }
        return index
    }

    /// Settle the row `ownedMailboxRow` returned, as an acknowledged success
    /// settles: record the proven receipt, let `release` unblock the game, then
    /// retire the row. Returns false, having changed nothing, when the journal
    /// no longer holds exactly that row. If `release` fails, the row stays
    /// confirmed: its outcome is known even though the game still holds it.
    func settleOwnedMailbox(_ lifetime: ProcessLifetime, key: OwnedMailboxReceiptKey, receipt: [String: Any],
                            release: () throws -> Void) throws -> Bool {
        let request: RecoveryRequest? = try locked {
            guard codec.supportsOwnedMailbox, var document = try read(),
                  let index = Self.ownedMailboxRow(in: document, lifetime, requestID: key.requestID),
                  document.requests[index].ownedMailbox == key else { return nil }
            document.requests[index].outcome = .confirmed
            document.requests[index].receipt = receipt
            let request = RecoveryRequest(lifetime: document.lifetime, identifier: document.requests[index].id)
            try write(document, owner: request.dispatchID)
            return request
        }
        guard let request else { return false }
        try release()
        guard try finish(request) else { throw RecoveryFailure.lifetime }
        return true
    }

    private func ownedRow(_ request: RecoveryRequest) throws -> (RecoveryDocument, Int)? {
        guard let data = try BackendFiles.read(path) else { return nil }
        if codec.exclusive {
            var pinned = stat(), current = stat()
            guard let owner = exclusiveOwner, owner.id == request.dispatchID, owner.bytes == data,
                  fstat(owner.file.fileDescriptor, &pinned) == 0, lstat(path.path, &current) == 0,
                  pinned.st_dev == current.st_dev, pinned.st_ino == current.st_ino else { return nil }
        }
        let document = try codec.decode(BackendFiles.json(data))
        guard document.lifetime == request.lifetime,
              let index = document.requests.firstIndex(where: { $0.id == request.identifier }) else { return nil }
        return (document, index)
    }

    func current(_ request: RecoveryRequest, lifetime: ProcessLifetime) throws -> Bool {
        try locked {
            guard lifetime.same(request.lifetime) else { return false }
            return try ownedRow(request) != nil
        }
    }

    @discardableResult
    func finish(
        _ request: RecoveryRequest, outcome: RecoveryOutcome? = nil, receipt: [String: Any]? = nil
    ) throws -> Bool {
        try locked {
            guard let (original, index) = try ownedRow(request) else { return false }
            var document = original
            if let outcome {
                document.requests[index].outcome = outcome
                document.requests[index].receipt = receipt
            } else {
                document.requests.remove(at: index)
            }
            try write(document, owner: request.dispatchID)
            return true
        }
    }

    func requireClear(_ lifetime: ProcessLifetime) throws {
        try check(read(), lifetime, false)
    }

    func retireConfirmed(_ lifetime: ProcessLifetime) throws {
        try locked {
            guard var document = try read() else { return }
            try check(document, lifetime, true)
            document.requests.removeAll()
            try write(document)
        }
    }

    /// An active reservation is also encoded as unknown. Exclude only the
    /// row owned by this dispatch, never another marker with the same method.
    private func evidence(observing: ProcessLifetime?, excluding request: RecoveryRequest? = nil) throws
        -> (lifetime: ProcessLifetime, target: RuntimeLifecycle.ObservedTarget,
            row: RecoveryDocument.Entry?, emptyDocument: Bool)? {
        let document: RecoveryDocument
        let active: Int?
        if let request, let owned = try ownedRow(request) {
            (document, active) = owned
        } else {
            guard let stored = try read() else { return nil }
            (document, active) = (stored, nil)
        }
        let target = RuntimeLifecycle.ObservedTarget(observing, relativeTo: document.lifetime)
        let rows = document.requests
        if target == .verifiedReplacement { return (document.lifetime, target, nil, rows.isEmpty) }
        let unknown = rows.indices.first { $0 != active && rows[$0].outcome == .unknown }
        let index = unknown ?? rows.indices.last(where: { $0 != active })
        return (document.lifetime, target, index.map { rows[$0] }, rows.isEmpty)
    }

    func lifecycle(bound: ProcessLifetime?, verifiedReady: Bool, inFlight: RecoveryRequest?,
                   observing: ProcessLifetime? = nil) throws -> RuntimeLifecycle {
        // Only a detached observer may report a replacement. A bound session
        // must still match the journal, exactly as for requireClear.
        let active = inFlight.flatMap { bound?.same($0.lifetime) == true ? $0 : nil }
        let record = try evidence(observing: bound ?? observing, excluding: active)
        if bound != nil, let record, record.target != .verifiedSame { throw RecoveryFailure.lifetime }
        let recovery: RuntimeLifecycle.Recovery
        if let record, record.target == .verifiedReplacement { recovery = .superseded }
        else if let record, let row = record.row { recovery = .receipt(row.outcome, record.target) }
        else if record?.emptyDocument == true { recovery = .journalWithoutReceipt }
        else { recovery = .none }
        return .project(bound: bound != nil, verifiedReady: verifiedReady, busy: inFlight != nil,
                        recovery: recovery)
    }

    func describe(observing: ProcessLifetime? = nil) throws -> [String: Any]? {
        guard let record = try evidence(observing: observing), let row = record.row else { return nil }
        var result = row.payload
        result["pid"] = record.lifetime.pid
        return result
    }
}
