import Foundation

/// The persisted identity is a tagged UTC process-start token, not a wall-clock
/// string in the machine's current locale. Zone-less dates are incomparable.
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
    /// unknown: the dispatch has not been retired; unconfirmed: a verified
    /// terminal result with an unresolved business effect, not an in-flight write.
    case unknown, confirmed, unconfirmed
    /// Bounded historical evidence after exact ACK/known no-start. Neither
    /// owns the live route: only an exact lost Host request may consult it.
    case settled, settledRefusal

    var historical: Bool { self == .settled || self == .settledRefusal }
}

/// The native owner binds an exact request byte sequence to a sequence in
/// one lease generation. A visually equal Unicode string is not evidence.
struct OwnedMailboxReceiptKey: Equatable {
    let generationHigh: UInt64
    let generationLow: UInt64
    let sequence: UInt64
    let requestID: String
    /// The operation's expected readback, when a receipt alone cannot prove it. Never a replay payload.
    let proofContext: Data?

    init?(generationHigh: UInt64, generationLow: UInt64, sequence: UInt64, requestID: String, proofContext: Data? = nil) {
        guard generationHigh != 0 || generationLow != 0, sequence != 0,
              (1...512).contains(requestID.utf8.count), proofContext?.isEmpty != true else { return nil }
        self.generationHigh = generationHigh
        self.generationLow = generationLow
        self.sequence = sequence
        self.requestID = requestID
        self.proofContext = proofContext
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.generationHigh == rhs.generationHigh && lhs.generationLow == rhs.generationLow &&
            lhs.sequence == rhs.sequence && lhs.requestID.utf8.elementsEqual(rhs.requestID.utf8) &&
            lhs.proofContext == rhs.proofContext
    }

    var storedGeneration: [String: String] {
        var fields = ["generationHigh": String(generationHigh), "generationLow": String(generationLow), "sequence": String(sequence)]
        fields["proofContext"] = proofContext?.base64EncodedString()
        return fields
    }

    init?(storedGeneration: Any, requestID: String?, allowsProofContext: Bool = false) {
        let fields: Set<String> = ["generationHigh", "generationLow", "sequence"]
        guard let values = storedGeneration as? [String: String],
              Set(values.keys) == fields || (allowsProofContext && Set(values.keys) == fields.union(["proofContext"])),
              let high = Self.storedUInt64(values["generationHigh"]),
              let low = Self.storedUInt64(values["generationLow"]),
              let sequence = Self.storedUInt64(values["sequence"]), let requestID else { return nil }
        var context: Data?
        if let stored = values["proofContext"] {
            guard let decoded = Data(base64Encoded: stored), decoded.base64EncodedString() == stored, !decoded.isEmpty else { return nil }
            context = decoded
        }
        self.init(generationHigh: high, generationLow: low, sequence: sequence, requestID: requestID, proofContext: context)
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
    /// Key a request only if a single submitted command and its receipt
    /// determine the entire outcome without the lost Worker's memory. A
    /// setting derived entirely from a verified reply may be committed by the
    /// same idempotent operation before both live and recovered confirmation.
    /// Commands that still need another effect after confirmation stay unkeyed.
    init?(_ next: MailboxRetainedKey?, requestID: String?, lifetime: ProcessLifetime, proofContext: Data? = nil) {
        guard let next, let requestID, lifetime.nativeReceiptStartToken != nil else { return nil }
        self.init(generationHigh: next.generationHigh, generationLow: next.generationLow,
                  sequence: next.sequence, requestID: requestID, proofContext: proofContext)
    }

    var retained: MailboxRetainedKey {
        MailboxRetainedKey(generationHigh: generationHigh, generationLow: generationLow, sequence: sequence)
    }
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
    fileprivate let entry: RecoveryDocument.Entry
    var identifier: String { entry.id }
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
    var retainsAcknowledgedReceipts: Bool { get }
    func decode(_ document: [String: Any]) throws -> RecoveryDocument
    func encode(_ document: RecoveryDocument) throws -> [String: Any]
}

extension RecoveryCodec {
    var supportsOwnedMailbox: Bool { false }
    var retainsAcknowledgedReceipts: Bool { false }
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
        if !allowConfirmed && (document.requests.isEmpty || document.requests.contains(where: { $0.outcome == .confirmed })) {
            throw RecoveryFailure.confirmed
        }
        // A record of a retired, unconfirmed effect is evidence, not a reservation.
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
            guard requestID?.utf8.elementsEqual(receiptKey.requestID.utf8) != false else { throw RecoveryFailure.lifetime }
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

    fileprivate func begin(
        _ lifetime: ProcessLifetime, method: String, requestID: String?, allowConfirmed: Bool,
        ownedMailbox: OwnedMailboxReceiptKey?, continuing handoff: RecoveryRequest? = nil
    ) throws -> RecoveryRequest {
        try locked {
            let previous = codec.exclusive ? nil : try read()
            try check(previous, lifetime, allowConfirmed)
            if let handoff {
                // Only the still-running caller that ACKed this exact
                // intermediate refusal can continue the same Host request.
                guard let previous, let requestID,
                      let index = Self.ownedMailboxRow(in: previous, lifetime, requestID: requestID),
                      previous.requests[index].outcome == .settledRefusal,
                      previous.requests[index].id == handoff.identifier,
                      previous.requests[index].ownedMailbox == handoff.entry.ownedMailbox,
                      previous.requests[index].method.utf8.elementsEqual(method.utf8)
                else { throw RecoveryFailure.unknown }
            } else if let requestID, previous?.requests.contains(where: {
                $0.requestID?.utf8.elementsEqual(requestID.utf8) == true
            }) == true { throw RecoveryFailure.unknown }
            var document = previous ?? RecoveryDocument(lifetime: lifetime, requests: [])
            // A distinct recoverable Host operation may retire old history.
            // Internal bootstrap/read reservations can precede recovery in
            // a replacement Worker; never discard the proof for those.
            if ownedMailbox != nil { document.requests.removeAll { $0.outcome.historical } }
            let id = codec.exclusive ? method : UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
            let entry = RecoveryDocument.Entry(id: id, method: method, requestID: requestID,
                                               outcome: .unknown, ownedMailbox: ownedMailbox)
            document.requests.append(entry)
            let request = RecoveryRequest(lifetime: document.lifetime, entry: entry)
            try write(document, owner: request.dispatchID, exclusive: codec.exclusive)
            return request
        }
    }

    /// The one keyed row bound before dispatch to these exact request ID
    /// bytes on this lifetime. Another unresolved dispatch takes precedence.
    func ownedMailboxRow(_ lifetime: ProcessLifetime, requestID: String) throws -> RecoveryDocument.Entry? {
        guard codec.supportsOwnedMailbox, let document = try read() else { return nil }
        return Self.ownedMailboxRow(in: document, lifetime, requestID: requestID).map { document.requests[$0] }
    }

    private static func ownedMailboxRow(in document: RecoveryDocument, _ lifetime: ProcessLifetime,
                                        requestID: String) -> Int? {
        guard lifetime.same(document.lifetime) else { return nil }
        let unknown = document.requests.indices.filter { document.requests[$0].outcome == .unknown }
        guard unknown.count <= 1 else { return nil }
        let matching = document.requests.indices.filter {
            let row = document.requests[$0]
            return row.requestID?.utf8.elementsEqual(requestID.utf8) == true
        }
        guard matching.count == 1, let index = matching.first,
              unknown.isEmpty || unknown.first == index else { return nil }
        let row = document.requests[index]
        guard row.outcome != .unknown || row.receipt == nil,
              (row.outcome != .confirmed && row.outcome != .settled) || row.receipt?.isEmpty == false,
              row.outcome != .settledRefusal || row.receipt == nil,
              let key = row.ownedMailbox,
              row.requestID?.utf8.elementsEqual(requestID.utf8) == true,
              key.requestID.utf8.elementsEqual(requestID.utf8) else { return nil }
        return index
    }

    /// The native key alone cannot distinguish a replacement dispatch. Under
    /// the journal lock, compare the exact entry seen before acquiring a lease
    /// while allowing unrelated retained rows to change.
    private static func ownedMailboxRow(in document: RecoveryDocument, _ lifetime: ProcessLifetime,
                                        matching expected: RecoveryDocument.Entry) throws -> Int? {
        guard let key = expected.ownedMailbox,
              expected.requestID?.utf8.elementsEqual(key.requestID.utf8) == true,
              let index = ownedMailboxRow(in: document, lifetime, requestID: key.requestID) else { return nil }
        let current = document.requests[index]
        guard current.id.utf8.elementsEqual(expected.id.utf8),
              current.method.utf8.elementsEqual(expected.method.utf8),
              current.ownedMailbox == key, current.outcome == expected.outcome,
              try receiptProof(current.receipt) == receiptProof(expected.receipt) else { return nil }
        return index
    }

    /// Settle the row `ownedMailboxRow` returned, as an acknowledged success
    /// settles: record the proven receipt, let `release` unblock the game, then
    /// retire the row. Returns false, having changed nothing, when the journal
    /// no longer holds exactly that row. If `release` fails, the row stays
    /// confirmed: its outcome is known even though the game still holds it.
    /// Commit only reply-derived local state here, never another game command.
    /// This runs under the journal lock and must tolerate a crash before write.
    func settleOwnedMailbox(_ lifetime: ProcessLifetime, expected: RecoveryDocument.Entry,
                            receipt: [String: Any], beforeConfirmation: () throws -> Void = {},
                            release: () throws -> Void) throws -> Bool {
        let request: RecoveryRequest? = try locked {
            guard codec.supportsOwnedMailbox, var document = try read(),
                  let index = try Self.ownedMailboxRow(in: document, lifetime, matching: expected),
                  !document.requests[index].outcome.historical else { return nil }
            let recorded = document.requests[index]
            guard !receipt.isEmpty else { return nil }
            if recorded.outcome == .unknown {
                try beforeConfirmation()
            } else {
                guard recorded.outcome == .confirmed,
                      try Self.receiptProof(recorded.receipt) == Self.receiptProof(receipt) else { return nil }
            }
            document.requests[index].outcome = .confirmed
            document.requests[index].receipt = receipt
            let request = RecoveryRequest(lifetime: document.lifetime, entry: document.requests[index])
            try write(document, owner: request.dispatchID)
            return request
        }
        guard let request else { return false }
        try release()
        guard try retireAcknowledged(request, expecting: .confirmed, expectedReceipt: Self.receiptProof(receipt)) else {
            throw RecoveryFailure.lifetime
        }
        return true
    }

    /// Release an authenticated terminal mailbox result whose business
    /// outcome is not proven. Persist the original unresolved record before
    /// permitting the native slot to run another command.
    func releaseUnconfirmedOwnedMailbox(_ lifetime: ProcessLifetime, expected: RecoveryDocument.Entry,
                                         release: () throws -> Void) throws -> Bool {
        let preserved: Bool = try locked {
            guard codec.supportsOwnedMailbox, !codec.exclusive, var document = try read(),
                  let index = try Self.ownedMailboxRow(in: document, lifetime, matching: expected),
                  document.requests[index].outcome != .confirmed,
                  !document.requests[index].outcome.historical else { return false }
            document.requests[index].outcome = .unconfirmed
            try write(document)
            return true
        }
        guard preserved else { return false }
        try release()
        return true
    }

    private func ownedRow(_ request: RecoveryRequest, expecting outcome: RecoveryOutcome? = nil,
                          receiptProof: Data? = nil) throws -> (RecoveryDocument, Int)? {
        guard let data = try BackendFiles.read(path) else { return nil }
        if codec.exclusive {
            var pinned = stat(), current = stat()
            guard let owner = exclusiveOwner, owner.id == request.dispatchID, owner.bytes == data,
                  fstat(owner.file.fileDescriptor, &pinned) == 0, lstat(path.path, &current) == 0,
                  pinned.st_dev == current.st_dev, pinned.st_ino == current.st_ino else { return nil }
        }
        let document = try codec.decode(BackendFiles.json(data))
        guard document.lifetime == request.lifetime,
              let index = document.requests.firstIndex(where: { $0.id == request.identifier }),
              !document.requests[index].outcome.historical else { return nil }
        if let outcome {
            let row = document.requests[index], original = request.entry
            guard row.outcome == outcome else { return nil }
            // Exclusive legacy codecs already pin the inode and the complete
            // encoded bytes. Current multi-row codecs pin just this dispatch;
            // unrelated retained terminal records can change independently.
            if !codec.exclusive {
                guard row.id.utf8.elementsEqual(original.id.utf8),
                      row.method.utf8.elementsEqual(original.method.utf8),
                      row.requestID.map({ Data($0.utf8) }) == original.requestID.map({ Data($0.utf8) }),
                      row.ownedMailbox == original.ownedMailbox,
                      document.lifetime.identity.map({ Data($0.utf8) }) == request.lifetime.identity.map({ Data($0.utf8) }),
                      try Self.receiptProof(row.receipt) == receiptProof else { return nil }
            }
        }
        return (document, index)
    }

    fileprivate static func receiptProof(_ receipt: [String: Any]?) throws -> Data? {
        try receipt.map { try JSONSerialization.data(withJSONObject: $0, options: [.sortedKeys]) }
    }

    func current(_ request: RecoveryRequest, lifetime: ProcessLifetime) throws -> Bool {
        try locked {
            guard lifetime.same(request.lifetime) else { return false }
            return try ownedRow(request) != nil
        }
    }

    @discardableResult
    func finish(
        _ request: RecoveryRequest, outcome: RecoveryOutcome? = nil, receipt: [String: Any]? = nil,
        expectedOutcome: RecoveryOutcome? = nil, expectedReceipt: Data? = nil,
        beforeConfirmation: () throws -> Void = {}
    ) throws -> Bool {
        // Historical proof is produced only by the owned ACK/no-start
        // retirement transition, never by an arbitrary journal update.
        guard outcome?.historical != true else { throw RecoveryFailure.lifetime }
        return try locked {
            guard let (original, index) = try ownedRow(request, expecting: expectedOutcome, receiptProof: expectedReceipt) else { return false }
            var document = original
            if let outcome {
                if expectedOutcome == .unknown && outcome == .confirmed { try beforeConfirmation() }
                document.requests[index].outcome = outcome
                document.requests[index].receipt = receipt
            } else {
                document.requests.remove(at: index)
            }
            try write(document, owner: request.dispatchID)
            return true
        }
    }

    /// Do not lose an exact known result in the last window between native
    /// ACK and delivery to the Host. This is an opt-in journal version and
    /// only keyed, fully settled single submissions become historical rows.
    fileprivate func retireAcknowledged(_ request: RecoveryRequest, expecting expected: RecoveryOutcome,
                                         expectedReceipt: Data?) throws -> Bool {
        guard expected == .confirmed || expected == .unknown else { return false }
        guard codec.retainsAcknowledgedReceipts, request.entry.ownedMailbox != nil else {
            return try finish(request, expectedOutcome: expected, expectedReceipt: expectedReceipt)
        }
        return try locked {
            guard let (original, index) = try ownedRow(request, expecting: expected, receiptProof: expectedReceipt),
                  (expected == .confirmed ? original.requests[index].receipt?.isEmpty == false :
                      original.requests[index].receipt == nil) else { return false }
            var document = original
            document.requests[index].outcome = expected == .confirmed ? .settled : .settledRefusal
            let id = document.requests[index].id
            document.requests.removeAll { $0.id != id && $0.outcome.historical }
            try write(document, owner: request.dispatchID)
            return true
        }
    }

    /// A replacement can spend time acquiring the same-lifetime lease. A
    /// concurrent change to the original dispatch invalidates its snapshot,
    /// even if a later dispatch happens to use the same method and key.
    func matchesTerminal(_ lifetime: ProcessLifetime, expected: RecoveryDocument.Entry) throws -> Bool {
        guard codec.supportsOwnedMailbox,
              expected.outcome == .unconfirmed || (codec.retainsAcknowledgedReceipts && expected.outcome.historical)
        else { return false }
        return try locked {
            guard let document = try read() else { return false }
            return try Self.ownedMailboxRow(in: document, lifetime, matching: expected) != nil
        }
    }

    func requireClear(_ lifetime: ProcessLifetime) throws {
        try check(read(), lifetime, false)
    }

    func retireConfirmed(_ lifetime: ProcessLifetime) throws {
        try locked {
            guard var document = try read() else { return }
            try check(document, lifetime, true)
            guard document.requests.contains(where: { $0.outcome == .confirmed }) else { return }
            document.requests.removeAll { $0.outcome == .confirmed }
            try write(document)
        }
    }

    /// A native asynchronous action may publish a terminal uncertainty after
    /// the initiating receipt. Only the module that can name its original
    /// request and verified current lifetime may record that evidence.
    func recordUnconfirmed(_ lifetime: ProcessLifetime, method: String, requestID: String,
                           receipt: [String: Any]? = nil) throws {
        try locked {
            var document = try read() ?? RecoveryDocument(lifetime: lifetime, requests: [])
            guard !codec.exclusive, lifetime.same(document.lifetime),
                  !method.isEmpty, !requestID.isEmpty else { throw RecoveryFailure.lifetime }
            if let index = document.requests.firstIndex(where: {
                $0.requestID?.utf8.elementsEqual(requestID.utf8) == true
            }) {
                let prior = document.requests[index]
                guard prior.method.utf8.elementsEqual(method.utf8) else { throw RecoveryFailure.unknown }
                if prior.outcome == .unconfirmed { return }
                // A game may accept an asynchronous request, ACK its ticket,
                // and only later identify an uncertain effect. Retire the
                // historical proof without assigning it another live ticket.
                guard prior.outcome == .settled else { throw RecoveryFailure.unknown }
                document.requests[index].outcome = .unconfirmed
                document.requests[index].ownedMailbox = nil
                document.requests[index].receipt = receipt
                try write(document)
                return
            }
            document.requests.append(.init(id: UUID().uuidString, method: method, requestID: requestID,
                                           outcome: .unconfirmed, receipt: receipt))
            try write(document)
        }
    }

    /// Terminal unconfirmed rows remain available to the module's owner/effect
    /// checks. A fresh observation is necessary before admitting overlapping work.
    func unconfirmed(in lifetime: ProcessLifetime) throws -> [RecoveryDocument.Entry] {
        guard let document = try read(), lifetime.same(document.lifetime) else { return [] }
        return document.requests.filter { $0.outcome == .unconfirmed }
    }

    /// A repeated original action is refused without inventing a new native
    /// fence. Match request IDs by bytes, just as the retained transport does.
    func earlierUnconfirmedRequestID(_ requestID: String?, for lifetime: ProcessLifetime) throws -> String? {
        let earlier = try earlierMailboxEvidence(for: lifetime, requestID: requestID)
        return earlier?.completedUnconfirmed == true ? earlier?.requestID : nil
    }

    /// The reservation's identity, never that of a subsequent rejected request.
    func unresolvedRequestID(for lifetime: ProcessLifetime) throws -> String? {
        try earlierMailboxEvidence(for: lifetime, requestID: nil)?.requestID
    }

    /// Call only when the native peer actually reports a retained receipt.
    /// The last completed unconfirmed action may have been persisted just
    /// before a worker died without acknowledging it.
    func recoveryRequestID(for lifetime: ProcessLifetime) throws -> String? {
        guard let document = try read(), lifetime.same(document.lifetime) else { return nil }
        let pending = document.requests.filter { $0.outcome == .unknown }
        if !pending.isEmpty { return pending.count == 1 ? pending[0].requestID : nil }
        // A newer unkeyed completion cannot use an older record's key.
        guard let latest = document.requests.last, !latest.outcome.historical, latest.ownedMailbox != nil else { return nil }
        return latest.requestID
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
        let confirmed = rows.indices.last(where: { $0 != active && rows[$0].outcome == .confirmed })
        let index = unknown ?? confirmed ?? rows.indices.last(where: { $0 != active && !rows[$0].outcome.historical })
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


/// An online mailbox exchange has exactly one durable reservation. Its
/// caller supplies the operation-specific native proof, owner checks and
/// physical ACK of the exact transport ticket. This object sends nothing:
/// losing it cannot withdraw a reservation or retry a mutation.
final class OnlineMailboxTransaction {
    private enum Phase { case reserved, confirmed, unconfirmed, acknowledged, spent }
    private let journal: RuntimeRecoveryJournal
    private let request: RecoveryRequest
    private var receiptProof: Data?
    private var phase = Phase.reserved
    private let permitsTicketlessReply: Bool
    private(set) var recordedUnconfirmed = false

    fileprivate init(journal: RuntimeRecoveryJournal, request: RecoveryRequest, permitsTicketlessReply: Bool) {
        self.permitsTicketlessReply = permitsTicketlessReply
        self.journal = journal
        self.request = request
    }

    var dispatchID: UUID { request.dispatchID }

    /// Only an authenticated pre-execution refusal or cancellation permits
    /// withdrawal. An ambiguous transport error must leave the row unknown.
    func withdrawNotStarted() throws {
        try retire(from: .reserved, expecting: .unknown)
    }

    /// A terminal intermediate packet can explicitly attest that the
    /// requested action has not run yet. Preserve that refusal across
    /// producer loss until this caller actually reserves the next ticket.
    func acknowledgeHandoff(_ acknowledge: () throws -> Void) throws -> Handoff? {
        try release(from: .reserved, to: .acknowledged, expecting: .unknown, acknowledge)
        try retire(from: .acknowledged, expecting: .unknown)
        guard journal.codec.retainsAcknowledgedReceipts, request.entry.ownedMailbox != nil else { return nil }
        return Handoff(journal: journal, request: request)
    }

    /// Never serialized. A replacement Worker can report the refusal but
    /// cannot use it to send another packet on behalf of the lost caller.
    struct Handoff {
        fileprivate let journal: RuntimeRecoveryJournal
        fileprivate let request: RecoveryRequest

        func resume(method: String, requestID: String?, key: OwnedMailboxReceiptKey?) throws -> OnlineMailboxTransaction {
            guard let old = request.entry.ownedMailbox, let key,
                  key.generationHigh == old.generationHigh, key.generationLow == old.generationLow, key.sequence > old.sequence,
                  key.requestID.utf8.elementsEqual(old.requestID.utf8),
                  requestID?.utf8.elementsEqual(key.requestID.utf8) == true,
                  method.utf8.elementsEqual(request.entry.method.utf8) else { throw RecoveryFailure.lifetime }
            let next = try journal.begin(request.lifetime, method: method, requestID: requestID, allowConfirmed: false,
                                         ownedMailbox: key, continuing: request)
            return OnlineMailboxTransaction(journal: journal, request: next, permitsTicketlessReply: false)
        }
    }

    /// Record a proved business receipt before releasing its transport.
    func recordConfirmation(_ receipt: [String: Any], beforeConfirmation: () throws -> Void = {}) throws {
        guard request.entry.ownedMailbox == nil || !receipt.isEmpty else { throw RecoveryFailure.unknown }
        try transition(from: .reserved, to: .confirmed, expecting: .unknown,
                       outcome: .confirmed, receipt: receipt, beforeConfirmation: beforeConfirmation)
    }

    /// Native completion does not prove the requested effect. Persist its
    /// evidence without converting it into a successful business receipt.
    func recordUnconfirmed(_ receipt: [String: Any]?) throws {
        try transition(from: .reserved, to: .unconfirmed, expecting: .unknown,
                       outcome: .unconfirmed, receipt: receipt)
        recordedUnconfirmed = true
    }

    /// An ACK failure leaves the confirmed row intact, including its key and
    /// original receipt. No repeat ACK or retirement is admitted by this object.
    func acknowledgeConfirmed(_ acknowledge: () throws -> Void) throws {
        try release(from: .confirmed, to: .acknowledged, expecting: .confirmed, acknowledge)
    }

    /// Kept separate for callers whose post-ACK owner/readback checks can
    /// still fail. Intermediate transport page releases are not final ACKs.
    func retireConfirmedAfterAck() throws {
        try retire(from: .acknowledged, expecting: .confirmed)
    }

    /// Only an explicitly ticketless-capable control may retire an accepted,
    /// already verified synchronous reply. Never synthesize a transport ACK.
    func retireConfirmedWithoutTicket() throws {
        guard permitsTicketlessReply else { throw RecoveryFailure.lifetime }
        try transition(from: .confirmed, to: .spent, expecting: .confirmed)
    }

    /// Release only a verified terminal ticket. Its unconfirmed business
    /// effect remains in the journal even when the physical ACK succeeds.
    func acknowledgeUnconfirmed(_ acknowledge: () throws -> Void) throws {
        try release(from: .unconfirmed, to: .spent, expecting: .unconfirmed, acknowledge)
    }

    private func retire(from prior: Phase, expecting expected: RecoveryOutcome) throws {
        guard phase == prior else { throw RecoveryFailure.lifetime }
        phase = .spent
        guard try journal.retireAcknowledged(request, expecting: expected, expectedReceipt: receiptProof) else {
            throw RecoveryFailure.lifetime
        }
    }

    private func transition(from prior: Phase, to next: Phase, expecting expected: RecoveryOutcome,
                            outcome: RecoveryOutcome? = nil, receipt: [String: Any]? = nil,
                            beforeConfirmation: () throws -> Void = {}) throws {
        guard phase == prior else { throw RecoveryFailure.lifetime }
        phase = .spent
        let proof = try RuntimeRecoveryJournal.receiptProof(receipt)
        guard try journal.finish(request, outcome: outcome, receipt: receipt, expectedOutcome: expected,
                                 expectedReceipt: receiptProof, beforeConfirmation: beforeConfirmation) else {
            throw RecoveryFailure.lifetime
        }
        receiptProof = proof
        phase = next
    }

    private func release(from prior: Phase, to next: Phase, expecting expected: RecoveryOutcome,
                         _ acknowledge: () throws -> Void) throws {
        guard phase == prior else { throw RecoveryFailure.lifetime }
        phase = .spent
        guard try journal.hasOnlineOutcome(request, expected, receiptProof) else { throw RecoveryFailure.lifetime }
        try acknowledge()
        phase = next
    }
}

/// Distinguish an earlier unresolved dispatch from an authenticated terminal
/// effect whose original request ID has just been submitted again.
struct EarlierMailboxOutcome {
    let requestID: String?
    let completedUnconfirmed: Bool
}

extension RuntimeRecoveryJournal {
    func beginOnline(_ lifetime: ProcessLifetime, method: String, requestID: String? = nil,
                     receiptKey: OwnedMailboxReceiptKey? = nil, allowConfirmed: Bool = false,
                     permitsTicketlessReply: Bool = false) throws -> OnlineMailboxTransaction {
        guard !permitsTicketlessReply || receiptKey == nil else { throw RecoveryFailure.lifetime }
        let request = try begin(lifetime, method: method, requestID: requestID,
                                receiptKey: receiptKey, allowConfirmed: allowConfirmed)
        return OnlineMailboxTransaction(journal: self, request: request, permitsTicketlessReply: permitsTicketlessReply)
    }

    fileprivate func hasOnlineOutcome(_ request: RecoveryRequest, _ outcome: RecoveryOutcome, _ proof: Data?) throws -> Bool {
        try locked { try ownedRow(request, expecting: outcome, receiptProof: proof) != nil }
    }

    /// Consult only actual earlier evidence, never an unrelated terminal row
    /// or the method of a newer request. Modules retain their error presentation.
    func earlierMailboxOutcome(for lifetime: ProcessLifetime, requestID: String? = nil) -> EarlierMailboxOutcome? {
        try? earlierMailboxEvidence(for: lifetime, requestID: requestID)
    }

    private func earlierMailboxEvidence(for lifetime: ProcessLifetime, requestID: String?) throws -> EarlierMailboxOutcome? {
        guard let document = try read(), lifetime.same(document.lifetime) else { return nil }
        // Classify and extract the original ID from the same durable snapshot.
        let pending = document.requests.filter { $0.outcome == .unknown }
        if !pending.isEmpty {
            return .init(requestID: pending.count == 1 ? pending[0].requestID : nil, completedUnconfirmed: false)
        }
        let unsettled = document.requests.filter { !$0.outcome.historical }
        guard let requestID, unsettled.allSatisfy({ $0.outcome == .unconfirmed }),
              let original = unsettled.first(where: { $0.requestID?.utf8.elementsEqual(requestID.utf8) == true })
        else { return nil }
        return .init(requestID: original.requestID, completedUnconfirmed: true)
    }
}
