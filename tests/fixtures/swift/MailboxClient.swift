import Darwin
import Foundation
import MGTMailboxClient

private func require(_ condition: @autoclosure () throws -> Bool, line: Int = #line) throws {
    guard try condition() else { throw Failure.check(line) }
}

private enum Failure: Error {
    case check(Int), refused
    case descriptors(line: Int, expected: Int, actual: Int)
}

private func expect(_ expected: MailboxFailure, _ work: () throws -> Void) throws {
    do { try work(); throw Failure.check(#line) }
    catch let error as MailboxFailure { try require(error == expected) }
}

private func execute(_ box: CommandMailbox, _ source: String, timeout: Double = 2) throws -> MailboxCommandReply {
    do {
        return try box.execute(source, timeout: timeout) { status, message in
            if status == -1000 { return .refusal(Failure.refused) }
            return .unknown(message)
        }
    } catch let terminal as MailboxUnconfirmed {
        // In these cases the old fixture deliberately models a domain that
        // cannot certify safe native ownership after the error.
        box.poison()
        throw MailboxFailure.unknown(terminal.detail)
    }
}

/// The game claims at once and finishes 800 ms later. Its classifier, not
/// the transport, still decides what a late error means.
private func slow(_ box: CommandMailbox, _ word: String, claimed: Double) throws -> MailboxCommandReply {
    do {
        return try box.execute("slow:\(word)", timeout: 0.3, claimedTimeout: claimed) { status, message in
            if message.contains("MGT_OUTCOME_UNKNOWN:") { return .unknown(message) }
            if status == -1000 { return .refusal(Failure.refused) }
            return .unknown(message)
        }
    } catch let terminal as MailboxUnconfirmed {
        box.poison()
        throw MailboxFailure.unknown(terminal.detail)
    }
}

private func accepted(_ box: CommandMailbox, _ text: String) throws -> MailboxCommandReply {
    let response = try execute(box, text)
    try require(response.text == "echo:\(text)")
    try box.acknowledge(response.ticket)
    return response
}

private func checkControls(_ box: CommandMailbox, speedHelper: UUID?) throws {
    func payload(_ speed: Double) -> Data {
        if let speedHelper {
            return withUnsafeBytes(of: speed) { Data($0) } + withUnsafeBytes(of: speedHelper.uuid) { Data($0) }
        }
        return speed == 1 ? Data() : withUnsafeBytes(of: Float(speed)) { Data($0) }
    }
    let (_, ticket) = try box.control(.init(2, payload: payload(2)), mutating: true) { reply in
        guard reply.status == 0, reply.number == 2 else { return .failed(.unknown("bad readback")) }
        if speedHelper != nil { return .accepted }
        return .acknowledgeWith(.init(4, payload: withUnsafeBytes(of: reply.value) { Data($0) }))
    }
    try require((ticket != nil) == (speedHelper == nil))
    if let ticket {
        try expect(.unacknowledged) { _ = try execute(box, "blocked") }
        try box.acknowledge(ticket)
    }
    let (reset, _) = try box.control(.init(3, payload: payload(1)), mutating: true) { _ in .accepted }
    try require(reset.status == 0 && reset.number == 1)
}

/// A worker journals the key before it submits, loses the receipt, and a
/// later worker proves or rejects it through the game's retained copy.
private func retained(_ mode: String, peer: MailboxEndpoint, journal: URL) throws {
    func load(_ name: String) throws -> [UInt64] {
        try String(contentsOf: journal.appendingPathExtension(name), encoding: .utf8)
            .split(separator: " ").map { UInt64($0)! }
    }
    func save(_ name: String, _ values: [UInt64]) throws {
        try values.map { String($0) }.joined(separator: " ")
            .write(to: journal.appendingPathExtension(name), atomically: true, encoding: .utf8)
    }
    let box = try CommandMailbox(peer)
    if mode == "retained_loss" {
        try require(!box.receiptPending)
        let key = box.nextReceiptKey
        try save("key", [key.generationHigh, key.generationLow, key.sequence])
        _ = try execute(box, "retain:proof")
        _exit(0)  // Definite receipt in the game: no read, ACK or close.
    }
    let saved = try load("key")
    let key = MailboxRetainedKey(generationHigh: saved[0], generationLow: saved[1], sequence: saved[2])
    let announced = try peer.ping()?.receiptPending
    try require(box.receiptPending && announced == true)
    // Nothing runs, and no control starts, until the receipt is resolved.
    try expect(.restartRequired) { _ = try execute(box, "blocked") }
    try expect(.restartRequired) { _ = try box.control(.init(1), mutating: false) { _ in .accepted } }
    let current = box.nextReceiptKey
    let refused = try peer.control(.init(1), generation: (current.generationHigh, current.generationLow), mutating: false)
    try require(refused.status == MGT_RDV_FAILURE && refused.diagnostic.contains("receipt"))
    for wrong in [
        MailboxRetainedKey(generationHigh: key.generationHigh ^ 1, generationLow: key.generationLow, sequence: key.sequence),
        MailboxRetainedKey(generationHigh: key.generationHigh, generationLow: key.generationLow ^ 1, sequence: key.sequence),
        MailboxRetainedKey(generationHigh: key.generationHigh, generationLow: key.generationLow, sequence: key.sequence + 1),
        MailboxRetainedKey(generationHigh: 0, generationLow: 0, sequence: 0),
    ] {
        try expect(.receiptMismatch) { _ = try box.readRetained(wrong) }
        try expect(.receiptMismatch) { try box.resolveRetained(wrong, accept: true) }
    }
    // The header must name the active lease, not the retired one.
    do {
        _ = try peer.readRetained(key, generation: (key.generationHigh, key.generationLow))
        throw Failure.check(#line)
    } catch MailboxFailure.rejected(let code, _) { try require(code == MGT_RDV_UNAUTHORIZED) }
    let receipt = try box.readRetained(key)
    try require(receipt == MailboxRetainedReceipt(key: key, outcome: MGT_MAILBOX_SUCCESS.rawValue, status: 0,
                                                  bytes: Data("echo:retain:proof".utf8)))
    try require(box.receiptPending)
    switch mode {
    case "retained_hold":
        // Leave it unresolved for the next lease; the record outlives this one.
        try save("lease", [current.generationHigh, current.generationLow])
        try box.close()
    case "retained_accept":
        try box.resolveRetained(key, accept: true)
        let cleared = try peer.ping()?.receiptPending
        try require(!box.receiptPending && !box.tainted && cleared == false)
        _ = try accepted(box, "after")
        try box.close()
    case "retained_reject":
        try box.resolveRetained(key, accept: false)
        let tainted = try peer.ping()?.tainted
        try require(box.tainted && tainted == true)
        try expect(.restartRequired) { _ = try execute(box, "must-not-run") }
        try box.close()
    default: throw Failure.check(#line)
    }
}

/// Native execution ended, but its business result cannot be proved. The
/// replacement Worker archives the exact original instead of poisoning a
/// healthy route or claiming the attempted effect succeeded.
private func recoveredTerminal(_ mode: String, peer: MailboxEndpoint, pid: pid_t, journal path: URL) throws {
    let owner = ProcessLifetime(pid: pid, identity: "birth-A")
    let journal = RuntimeRecoveryJournal(path: path,
        codec: JournalFormat.availableReceipts(version: 2, previous: .ownedMailboxRequest(version: 1)))
    if mode.hasSuffix("_loss") {
        let box = try CommandMailbox(peer)
        let reservation = try journal.begin(owner, method: "terminal-edit",
            receiptKey: OwnedMailboxReceiptKey(box.nextReceiptKey, requestID: "original", lifetime: owner))
        do {
            _ = try box.execute("terminal-effect", timeout: 2) { _, detail in .unknown(detail) }
            throw Failure.check(#line)
        } catch let outcome as MailboxUnconfirmed {
            try require(outcome.detail == "TERMINAL: effect not confirmed" && !box.tainted)
            if mode != "recover_terminal_loss" {
                try require(try journal.finish(reservation, outcome: .unconfirmed,
                                               receipt: ["requestId": "original"]))
                if mode == "recover_terminal_acked_loss" { try box.acknowledge(outcome.ticket) }
            }
            _exit(0) // Lose before persist, before ACK, or after ACK but before JSONL.
        }
    }
    let saved = try journal.ownedMailboxRow(owner, requestID: "original")
    try require(saved?.requestID == "original")
    let mayProveTerminal = saved?.outcome == .unknown
    let acquire: (ContinuousClock.Instant) throws -> (any RetainedReceiptLease)? = { _ in try peer.recoveryLease() }
    let mayRelease: (RecoveryDocument.Entry, MailboxRetainedReceipt) -> Bool = { row, receipt in
        mayProveTerminal && row.method == "terminal-edit" && receipt.outcome == MGT_MAILBOX_ERROR.rawValue && receipt.status == 42
            && receipt.bytes == Data("TERMINAL: effect not confirmed".utf8)
    }
    try require(try !journal.recoverOutcome(owner, requestID: "another", acquire: acquire,
        mayReleaseUnconfirmed: mayRelease) { _, _ in nil })
    do {
        _ = try journal.recoverOutcome(owner, requestID: "original", acquire: acquire,
            mayReleaseUnconfirmed: mayRelease) { _, _ in nil }
        throw Failure.check(#line)
    } catch is RecoveredUnconfirmedOutcome {}
    try require(try journal.unconfirmed(in: owner).map(\.requestID) == ["original"])
    try journal.requireClear(owner)
    let after = try peer.ping()
    try require(after?.receiptPending == false && after?.tainted == false)
    let box = try CommandMailbox(peer)
    let before = try execute(box, "count")
    try require(before.text == "1") // original ran exactly once
    try box.acknowledge(before.ticket)
    let independent = try execute(box, "mutation")
    try require(independent.text == "2") // genuinely new work crosses the same lease
    try box.acknowledge(independent.ticket)
    try box.close()
}

/// The same loss, settled by the shared recovery that every game's worker calls.
private func recovered(_ mode: String, peer: MailboxEndpoint, pid: pid_t, journal path: URL) throws {
    let owner = ProcessLifetime(pid: pid, identity: "birth-A")
    let journal = RuntimeRecoveryJournal(path: path, codec: JournalFormat.ownedMailboxRequest(version: 1))
    if mode == "recover_loss" || mode == "recover_wrong_id_loss" {
        let box = try CommandMailbox(peer)
        _ = try journal.begin(owner, method: "retain",
                              receiptKey: OwnedMailboxReceiptKey(box.nextReceiptKey, requestID: "lost", lifetime: owner))
        let command = mode == "recover_wrong_id_loss" ? "retain:requestId=other-id" : "retain:proof"
        _ = try execute(box, command)
        _exit(0)
    }
    func recover(_ requestID: String, _ record: [String: Any]?) throws -> Bool {
        try journal.recoverOutcome(owner, requestID: requestID, acquire: { _ in try peer.recoveryLease() }) {
            row, receipt in
            let expected = mode == "recover_wrong_id"
                ? Data("echo:retain:requestId=\(requestID)".utf8)
                : Data("echo:retain:proof".utf8)
            return row.method == "retain" && receipt.bytes == expected ? record : nil
        }
    }
    try require(try !recover("another", ["requestId": "another"]))
    do { try journal.requireClear(owner); throw Failure.check(#line) } catch RecoveryFailure.unknown {}
    try require(try peer.ping()?.tainted == false)
    try require(journal.ownedMailboxRow(owner, requestID: "lost") != nil)
    let proven = mode == "recover_settle"
    let acceptedRecord = mode == "recover_unproven" ? nil : ["requestId": "lost"]
    try require(try recover("lost", acceptedRecord) == proven)
    let after = try peer.ping()
    try require(after?.receiptPending == false && after?.tainted == !proven)
    if proven {
        try journal.requireClear(owner)
        let box = try CommandMailbox(peer)
        _ = try accepted(box, "after")
        try box.close()
    } else {
        // The outcome stays unknown, and the game takes no more commands.
        try require(try !recover("lost", ["requestId": "lost"]) && peer.recoveryLease() == nil)
        do { try journal.requireClear(owner); throw Failure.check(#line) } catch RecoveryFailure.unknown {}
    }
}

/// The producer dies only after its ACK and durable retirement, not while
/// the game holds an unresolved native ticket. The replacement must prove
/// the exact historical result without sending another native mutation.
private func recoveredAcknowledged(_ mode: String, peer: MailboxEndpoint, pid: pid_t, journal path: URL) throws {
    let owner = ProcessLifetime(pid: pid, identity: "birth-A")
    let journal = RuntimeRecoveryJournal(path: path, codec: JournalFormat.availableReceipts(version: 2,
        previous: .ownedMailboxReceipts(version: 1), retainAcknowledged: true))
    let refused = mode.contains("refused")
    if mode.hasSuffix("loss") {
        let box = try CommandMailbox(peer)
        let key = OwnedMailboxReceiptKey(box.nextReceiptKey, requestID: "lost", lifetime: owner)!
        let tx = try journal.beginOnline(owner, method: "edit", requestID: key.requestID, receiptKey: key)
        if refused {
            do { _ = try execute(box, "refuse"); throw Failure.check(#line) }
            catch Failure.refused { try tx.withdrawNotStarted() }
        } else {
            let actual = try execute(box, "mutation")
            try require(actual.text == "1")
            try tx.recordConfirmation(["actual": 1])
            try tx.acknowledgeConfirmed { try box.acknowledge(actual.ticket) }
            if mode.contains("before_retire") { _exit(0) }
            try tx.retireConfirmedAfterAck()
        }
        _exit(0) // No JSONL reply has been delivered.
    }
    let original = try journal.ownedMailboxRow(owner, requestID: "lost")
    let expected: RecoveryOutcome = refused ? .settledRefusal : mode.contains("before_retire") ? .confirmed : .settled
    try require(original?.outcome == expected)
    try require(refused ? original?.receipt == nil : original?.receipt?["actual"] as? Int == 1)
    let acquire: (ContinuousClock.Instant) throws -> (any RetainedReceiptLease)? = { _ in try peer.recoveryLease() }
    let wrongBirth = ProcessLifetime(pid: pid, identity: "birth-B")
    try require(try !journal.recoverOutcome(wrongBirth, requestID: "lost", acquire: acquire) { _, _ in nil })
    try require(try !journal.recoverOutcome(owner, requestID: "other", acquire: acquire) { _, _ in nil })
    try require(try peer.ping()?.receiptPending == false && peer.ping()?.tainted == false)
    if refused {
        do { _ = try journal.recoverOutcome(owner, requestID: "lost", acquire: acquire) { _, _ in nil }; throw Failure.check(#line) }
        catch is RecoveredNotStartedOutcome {}
    } else {
        try require(try journal.recoverOutcome(owner, requestID: "lost", acquire: acquire) { _, _ in nil })
    }
    try journal.requireClear(owner)
    let box = try CommandMailbox(peer)
    let before = try execute(box, "count")
    try require(before.text == (refused ? "0" : "1")); try box.acknowledge(before.ticket)
    let after = try execute(box, "mutation")
    try require(after.text == (refused ? "1" : "2")); try box.acknowledge(after.ticket)
    try box.close()
}

/// A lease that answers as scripted: each call throws the next failure, or
/// succeeds when there is none.
private final class ScriptedLease: RetainedReceiptLease {
    var receiptPending = true
    var receipt: MailboxRetainedReceipt
    var reads = [MailboxFailure](), accepts = [MailboxFailure](), rejects = [MailboxFailure]()
    var calls = [String]()

    init(_ receipt: MailboxRetainedReceipt) { self.receipt = receipt }

    func readRetained(_ key: MailboxRetainedKey) throws -> MailboxRetainedReceipt {
        calls.append("read")
        if !reads.isEmpty { throw reads.removeFirst() }
        return receipt
    }

    func resolveRetained(_ key: MailboxRetainedKey, accept: Bool) throws {
        calls.append(accept ? "accept" : "reject")
        if accept, !accepts.isEmpty { throw accepts.removeFirst() }
        if !accept, !rejects.isEmpty { throw rejects.removeFirst() }
    }

    func close() { calls.append("close") }
}

private func checkRecoveryRules(in directory: URL) throws {
    let owner = ProcessLifetime(pid: 42, identity: "birth-A")
    let busy = MailboxFailure.rejected(Int32(MGT_RDV_WAITING), "main thread is busy")
    let key = MailboxRetainedKey(generationHigh: 7, generationLow: 9, sequence: 3)
    func receipt(_ key: MailboxRetainedKey, _ outcome: UInt32 = MGT_MAILBOX_SUCCESS.rawValue,
                 status: Int32 = 0) -> MailboxRetainedReceipt {
        MailboxRetainedReceipt(key: key, outcome: outcome, status: status, bytes: Data("done".utf8))
    }
    enum Answer: Equatable { case settled, unproven, waiting, failed(MailboxFailure) }
    var count = 0
    /// Returns the answer, the lease's calls and the row's outcome afterwards.
    func run(proves: Bool = true, noLease: Bool = false, acquireFails: MailboxFailure? = nil, expired: Bool = false,
             recorded: RecoveryOutcome? = nil, _ script: (ScriptedLease) -> Void = { _ in }) throws -> (Answer, String, RecoveryOutcome?) {
        count += 1
        let journal = RuntimeRecoveryJournal(path: directory.appendingPathComponent("rules-\(count).json"),
                                             codec: JournalFormat.ownedMailboxReceipts(version: 1))
        let reservation = try journal.begin(owner, method: "write",
                              receiptKey: OwnedMailboxReceiptKey(key, requestID: "lost", lifetime: owner))
        if let recorded {
            try require(try journal.finish(reservation, outcome: recorded, receipt: ["requestId": "lost"]))
        }
        let lease = ScriptedLease(receipt(key))
        script(lease)
        // Once recovery has computed its deadline, no further exchange fits before it.
        let start = ContinuousClock.now
        let late = BackendOutcomeRecovery.workerDeadline - MailboxEndpoint.exchangeSeconds
        var asked = 0
        let answer: Answer
        do {
            answer = try journal.recoverOutcome(owner, requestID: "lost", now: {
                asked += 1
                return expired && asked > 1 ? start.advanced(by: .seconds(late)) : start
            }, acquire: { deadline in
                try require(deadline == start.advanced(by: .seconds(BackendOutcomeRecovery.workerDeadline)))
                if let acquireFails { throw acquireFails }
                return noLease ? nil : lease
            }, prove: { row, _ in proves && row.method == "write" ? ["requestId": "lost"] : nil }) ? .settled : .unproven
        } catch let failure as WorkerFailure {
            try require(failure.fields["code"] as? String == "waiting")
            answer = .waiting
        } catch let failure as MailboxFailure { answer = .failed(failure) }
        return (answer, lease.calls.joined(separator: " "), try journal.read()?.requests.first?.outcome)
    }
    let other = MailboxRetainedKey(generationHigh: 7, generationLow: 9, sequence: 4)
    let lost = MailboxFailure.rejected(Int32(MGT_RDV_FAILURE), "gone")
    let cases: [(line: Int, actual: (Answer, String, RecoveryOutcome?), expected: (Answer, String, RecoveryOutcome?))] = [
        (#line, try run(), (.settled, "read accept close", nil)),
        // A retained ERROR contradicts an already-confirmed business record.
        // It cannot be presented as another success merely because the key matches.
        (#line, try run(recorded: .confirmed) { $0.receipt = receipt(key, MGT_MAILBOX_ERROR.rawValue, status: 42) },
            (.unproven, "read reject close", .confirmed)),
        // Nothing is settled while the game is too busy, so the Host may ask again.
        (#line, try run(acquireFails: busy), (.waiting, "", .unknown)),
        (#line, try run { $0.reads = [busy] }, (.waiting, "read close", .unknown)),
        (#line, try run(proves: false) { $0.rejects = [busy] }, (.waiting, "read reject close", .unknown)),
        // Once the row is confirmed, only this call can still release the game.
        (#line, try run { $0.accepts = [busy, busy] }, (.settled, "read accept accept accept close", nil)),
        (#line, try run(expired: true) { $0.accepts = [busy, busy] }, (.failed(busy), "read accept close", .confirmed)),
        (#line, try run { $0.accepts = [lost] }, (.failed(lost), "read accept close", .confirmed)),
        // No receipt, or another key's: there is nothing to prove or to drop.
        (#line, try run(noLease: true), (.unproven, "", .unknown)),
        (#line, try run { $0.receiptPending = false }, (.unproven, "close", .unknown)),
        (#line, try run { $0.reads = [.receiptMismatch] }, (.unproven, "read close", .unknown)),
        // This key's receipt that shows no outcome is rejected.
        (#line, try run(proves: false), (.unproven, "read reject close", .unknown)),
        (#line, try run { $0.receipt = receipt(key, MGT_MAILBOX_ERROR.rawValue) }, (.unproven, "read reject close", .unknown)),
        (#line, try run { $0.receipt = receipt(key, status: 1) }, (.unproven, "read reject close", .unknown)),
        (#line, try run { $0.receipt = receipt(other) }, (.unproven, "read reject close", .unknown)),
    ]
    for (line, actual, expected) in cases { try require(actual == expected, line: line) }

    let format = JournalFormat.availableReceipts(version: 2, previous: .ownedMailboxReceipts(version: 1),
                                                  retainAcknowledged: true)
    let owned = OwnedMailboxReceiptKey(key, requestID: "lost", lifetime: owner)!
    func settled(_ name: String) throws -> RuntimeRecoveryJournal {
        let journal = RuntimeRecoveryJournal(path: directory.appendingPathComponent(name), codec: format)
        let tx = try journal.beginOnline(owner, method: "set", receiptKey: owned)
        try tx.recordConfirmation(["actual": 7])
        try tx.acknowledgeConfirmed {}
        try tx.retireConfirmedAfterAck()
        return journal
    }
    let historical = try settled("settled.json")
    let pending = ScriptedLease(receipt(key))
    var proofs = 0
    try require(try !historical.recoverOutcome(owner, requestID: "lost", acquire: { _ in pending }) { _, _ in
        proofs += 1
        return ["actual": 7]
    })
    try require(proofs == 0 && pending.calls == ["close"])
    // A reply-derived preference must be durable before a positive ACK.
    // Failing either save leaves the proof retryable, while losing the ACK
    // after confirmation must never commit the preference twice.
    let storage = RuntimeRecoveryJournal(path: directory.appendingPathComponent("storage.json"), codec: format)
    let original = try storage.beginOnline(owner, method: "set", receiptKey: owned)
    let proof = ["actual": 7]
    struct WriteFailed: Error {}
    do {
        try original.recordConfirmation(proof) { throw WriteFailed() }
        throw Failure.check(#line)
    } catch is WriteFailed {}
    try require(try storage.ownedMailboxRow(owner, requestID: "lost")?.outcome == .unknown)
    var writes = 0
    func commit(_ lease: ScriptedLease, writable: Bool = true) throws -> Bool {
        try storage.recoverOutcome(owner, requestID: "lost", acquire: { _ in lease }, beforeConfirmation: {
            guard writable else { throw WriteFailed() }
            writes += 1
        }) { _, _ in proof }
    }
    let unwritable = ScriptedLease(receipt(key))
    do {
        _ = try commit(unwritable, writable: false)
        throw Failure.check(#line)
    } catch is WriteFailed {}
    try require(try unwritable.calls == ["read", "close"] && writes == 0 &&
                storage.ownedMailboxRow(owner, requestID: "lost")?.outcome == .unknown)
    let interrupted = ScriptedLease(receipt(key))
    interrupted.accepts = [lost]
    do {
        _ = try commit(interrupted)
        throw Failure.check(#line)
    } catch let failure as MailboxFailure { try require(failure == lost) }
    try require(try interrupted.calls == ["read", "accept", "close"] && writes == 1 &&
                storage.ownedMailboxRow(owner, requestID: "lost")?.outcome == .confirmed)
    try require(try commit(ScriptedLease(receipt(key))) && writes == 1)
    let again = ScriptedLease(receipt(key))
    again.receiptPending = false
    try require(try commit(again) && writes == 1 && again.calls == ["close"])

    // Swap one independently valid row during lease acquisition. The key
    // names a native ticket, not the Worker dispatch that observed it. Loss
    // of identity must leave the replacement byte-for-byte intact.
    let race = RuntimeRecoveryJournal(path: directory.appendingPathComponent("race.json"), codec: format)
    func encoded(_ row: RecoveryDocument.Entry) throws -> Data {
        try JSONSerialization.data(withJSONObject: format.encode(.init(lifetime: owner, requests: [row])))
    }
    for outcome in [RecoveryOutcome.unknown, .confirmed, .unconfirmed, .settled, .settledRefusal] {
        let proof = outcome == .unknown || outcome == .settledRefusal ? nil : ["actual": 7]
        let original = RecoveryDocument.Entry(id: "é", method: "café", requestID: "lost",
                                             outcome: outcome, receipt: proof, ownedMailbox: owned)
        let changedID = RecoveryDocument.Entry(id: "e\u{301}", method: original.method, requestID: "lost",
                                              outcome: outcome, receipt: proof, ownedMailbox: owned)
        let changedMethod = RecoveryDocument.Entry(id: original.id, method: "cafe\u{301}", requestID: "lost",
                                                  outcome: outcome, receipt: proof, ownedMailbox: owned)
        var replacements = [changedID, changedMethod]
        var changedResult = original
        if proof != nil {
            changedResult.receipt = ["actual": 8]
            replacements.append(changedResult)
        }
        if outcome == .unknown {
            changedResult.outcome = .confirmed
            changedResult.receipt = ["actual": 7]
            replacements.append(changedResult)
        }
        for replacement in replacements {
            let bytes = try encoded(replacement)
            for pending in [false, true] {
                try encoded(original).write(to: race.path, options: .atomic)
                let changed = ScriptedLease(receipt(key))
                changed.receiptPending = pending
                try require(try !race.recoverOutcome(owner, requestID: "lost", acquire: { _ in
                    try bytes.write(to: race.path, options: .atomic)
                    return changed
                }, mayReleaseUnconfirmed: { _, _ in true }, beforeConfirmation: {
                    throw Failure.check(#line)
                }) { _, _ in ["actual": 7] })
                try require(try Data(contentsOf: race.path) == bytes)
                try require(changed.calls == (pending && !outcome.historical ? ["read", "reject", "close"] : ["close"]))
            }
        }
    }

    let uncertain = RuntimeRecoveryJournal(path: directory.appendingPathComponent("uncertain.json"), codec: format)
    let tx = try uncertain.beginOnline(owner, method: "set", receiptKey: owned)
    try tx.recordUnconfirmed(["requestId": "lost"])
    let unresolved = ScriptedLease(receipt(key))
    do {
        _ = try uncertain.recoverOutcome(owner, requestID: "lost", acquire: { _ in unresolved }) { _, _ in
            proofs += 1
            return ["actual": 7]
        }
        throw Failure.check(#line)
    } catch is RecoveredUnconfirmedOutcome {}
    try require(proofs == 0 && unresolved.calls == ["read", "accept", "close"])
    try require(try uncertain.unconfirmed(in: owner).count == 1)
    let competing = ScriptedLease(receipt(key))
    competing.receiptPending = false
    try require(try !uncertain.recoverOutcome(owner, requestID: "lost", acquire: { _ in
        _ = try uncertain.begin(owner, method: "another", requestID: "another")
        return competing
    }) { _, _ in nil })
    try require(try competing.calls == ["close"] && uncertain.unresolvedRequestID(for: owner) == "another")
}

private func descriptorCount() throws -> Int {
    try FileManager.default.contentsOfDirectory(atPath: "/dev/fd").count
}

/// libdispatch may create process-lifetime bookkeeping on its first read
/// source. Establish that baseline without acquiring or hiding a mailbox lease.
private func warmDispatchReadSource() throws {
    var pair = [Int32](repeating: -1, count: 2)
    try require(socketpair(AF_UNIX, SOCK_DGRAM, 0, &pair) == 0)
    defer { Darwin.close(pair[1]) }
    let readFD = pair[0]
    let ready = DispatchSemaphore(value: 0)
    let cancelled = DispatchSemaphore(value: 0)
    let source = DispatchSource.makeReadSource(fileDescriptor: readFD, queue: DispatchQueue(label: "FixtureRead"))
    source.setEventHandler {
        var byte: UInt8 = 0
        _ = recv(readFD, &byte, 1, MSG_DONTWAIT)
        ready.signal()
    }
    source.setCancelHandler {
        Darwin.close(readFD)
        cancelled.signal()
    }
    source.resume()
    // Cancel on every failure path; only capture the warmed baseline after
    // the cancel handler has actually closed its descriptor.
    defer { source.cancel() }
    var byte: UInt8 = 1
    try require(send(pair[1], &byte, 1, 0) == 1)
    try require(ready.wait(timeout: .now() + .seconds(2)) == .success)
    source.cancel()
    try require(cancelled.wait(timeout: .now() + .seconds(1)) == .success)
}

final class SelectedWorkerAdapter: WorkerAdapter {
    init(dataDirectory: URL) throws {}
    func close() {}

    func response(_ request: WorkerInvocation) throws -> any WorkerResponse {
        let params = request.moduleParameters()
        let context = "arch=\(params["arch"] as? String ?? "unknown") mode=\(request.command)"
        do {
            return try dispatch(request.command, params: params, requestID: request.id).wireResponse
        } catch Failure.check(let line) {
            throw WorkerFailure("operation_failed", "host.backend.error.operationFailed",
                                diagnostic: "Mailbox fixture assertion at line \(line) \(context)")
        } catch Failure.descriptors(let line, let expected, let actual) {
            throw WorkerFailure("operation_failed", "host.backend.error.operationFailed",
                                diagnostic: "Mailbox fixture descriptor count at line \(line) \(context): expected \(expected), actual \(actual)")
        }
    }

    func dispatch(_ mode: String, params: [String: Any], requestID: String) throws -> WorkerReply {
        let pid = params["pid"] as! pid_t
        let dylib = URL(fileURLWithPath: params["helper"] as! String)
        let game = UUID(uuidString: params["uuid"] as! String)!
        let cpu = params["arch"] as! String == "arm64" ? CPU_TYPE_ARM64 : CPU_TYPE_X86_64
        var replaced = false
        func endpoint(_ target: pid_t, image: UUID = game, slice: cpu_type_t = cpu) throws -> MailboxEndpoint {
            try MailboxEndpoint(tag: "test", pid: target, game: image, helperFile: dylib, cpu: slice,
                                isCurrent: { !replaced && kill(target, 0) == 0 })
        }
        let peer = try endpoint(pid)
        // A fixture-owned peer sends correct identities and versions except
        // for the one deliberate mismatch. It observes exactly one exchange.
        if mode == "peer_ping_version" {
            if params["compatible"] as? Bool == true {
                let reply = try peer.ping()
                try require(reply?.ready == true)
            } else {
                try expect(.incompatible) { _ = try peer.ping() }
            }
            return WorkerReply([:])
        }
        if mode == "peer_retained_version" {
            let key = MailboxRetainedKey(generationHigh: 7, generationLow: 9, sequence: 3)
            if params["compatible"] as? Bool == true {
                let receipt = try peer.readRetained(key, generation: (11, 12))
                try require(receipt == MailboxRetainedReceipt(key: key, outcome: MGT_MAILBOX_SUCCESS.rawValue,
                                                             status: 0, bytes: Data("version proof".utf8)))
            } else {
                try expect(.incompatible) { _ = try peer.readRetained(key, generation: (11, 12)) }
            }
            return WorkerReply([:])
        }
        if mode.hasPrefix("retained_") {
            try retained(mode, peer: peer, journal: URL(fileURLWithPath: params["journal"] as! String))
            return WorkerReply([:])
        }
        if mode == "recovery_rules" {
            try checkRecoveryRules(in: URL(fileURLWithPath: params["journal"] as! String).deletingLastPathComponent())
            return WorkerReply([:])
        }
        if mode.hasPrefix("recover_acknowledged_") {
            try recoveredAcknowledged(mode, peer: peer, pid: pid, journal: URL(fileURLWithPath: params["journal"] as! String))
            return WorkerReply([:])
        }
        if mode.hasPrefix("recover_terminal_") {
            try recoveredTerminal(mode, peer: peer, pid: pid, journal: URL(fileURLWithPath: params["journal"] as! String))
            return WorkerReply([:])
        }
        if mode.hasPrefix("recover_") {
            try recovered(mode, peer: peer, pid: pid, journal: URL(fileURLWithPath: params["journal"] as! String))
            return WorkerReply([:])
        }
        if mode == "mutation" || mode == "count" {
            let box = try CommandMailbox(peer)
            let result = try execute(box, mode)
            guard Int(result.text) != nil else {
                box.poison()
                throw WorkerFailure("outcome_unknown", "host.backend.error.outcomeUnknown")
            }
            try box.acknowledge(result.ticket)
            try box.close()
            return WorkerReply(["count": result.text])
        }
        if mode == "unkeyed-retained" {
            let box = try CommandMailbox(peer)
            try require(box.receiptPending && !box.tainted)
            try expect(.restartRequired) { _ = try execute(box, "must-not-run") }
            try box.close()
            return WorkerReply([:])
        }
        if mode == "reconnect" {
            try expect(.restartRequired) { _ = try CommandMailbox(peer) }
            return WorkerReply([:])
        }
        if mode == "bind_retire_eof" {
            let speedHelper = (params["speedHelper"] as? String).flatMap(UUID.init(uuidString:))
            func speedPayload(_ speed: Double) -> Data {
                if let speedHelper {
                    return withUnsafeBytes(of: speed) { Data($0) } + withUnsafeBytes(of: speedHelper.uuid) { Data($0) }
                }
                return speed == 1 ? Data() : withUnsafeBytes(of: Float(speed)) { Data($0) }
            }
            let box = try CommandMailbox(peer)
            let retiredKey = box.nextReceiptKey
            _ = try accepted(box, "before-retire")
            let (_, ticket) = try box.control(.init(2, payload: speedPayload(2)), mutating: true) { reply in
                guard reply.status == 0, reply.number == 2 else { return .failed(.unknown("bad speed set")) }
                if speedHelper != nil { return .accepted }
                return .acknowledgeWith(.init(4, payload: withUnsafeBytes(of: reply.value) { Data($0) }))
            }
            if let ticket { try box.acknowledge(ticket) }
            let (readBack, _) = try box.control(.init(1, payload: speedPayload(2)), mutating: false) { reply in
                guard reply.status == 0, reply.number == 2 else { return .failed(.unknown("bad speed read")) }
                return .accepted
            }
            try require(readBack.number == 2)
            // Retire the bound lease: no further execute/control may pass through it,
            // and its retired generation is unauthorized on the rendezvous socket.
            try box.close()
            try expect(.notSent(ESRCH)) { _ = try execute(box, "after-retire") }
            try expect(.notSent(ESRCH)) { _ = try box.control(.init(1, payload: speedPayload(1)), mutating: false) { _ in .accepted } }
            let retiredReply = try peer.control(.init(1, payload: speedPayload(1)),
                                                generation: (retiredKey.generationHigh, retiredKey.generationLow),
                                                mutating: false)
            try require(retiredReply.status == MGT_RDV_UNAUTHORIZED)
            // Bind a replacement lease, restore speed, then exit cleanly on EOF without close().
            let second = try CommandMailbox(peer)
            _ = try accepted(second, "rebound")
            let (reset, _) = try second.control(.init(3, payload: speedPayload(1)), mutating: true) { _ in .accepted }
            try require(reset.status == 0 && reset.number == 1)
            _exit(0)
        }
        try require(try peer.ping()?.ready == true)
        if mode == "fresh" {
            let box = try CommandMailbox(peer)
            _ = try accepted(box, "fresh")
            try box.close()
            return WorkerReply([:])
        }
        if mode.hasPrefix("slow_") {
            let box = try CommandMailbox(peer)
            let word = String(mode.dropFirst(5))
            let start = mgt_mailbox_monotonic_ns()
            do {
                let reply = try slow(box, word, claimed: word == "overrun" ? 0.5 : 3)
                try require(word == "success" && reply.text == "echo:success")
                try require(mgt_mailbox_monotonic_ns() - start >= 800_000_000)
                try box.acknowledge(reply.ticket)
            } catch Failure.refused {
                try require(word == "refuse")
            } catch MailboxFailure.unknown {
                // Past its claimed budget, or a definite unknown: never settled, never replayed.
                try require(["unknown", "marker", "overrun"].contains(word) && box.tainted)
                try expect(.restartRequired) { _ = try execute(box, "must-not-replay") }
                try box.close()
                return WorkerReply([:])
            }
            try require(!box.tainted)
            _ = try accepted(box, "after")
            try box.close()
            return WorkerReply([:])
        }
        if mode != "normal" {
            let box = try CommandMailbox(peer)
            if mode == "worker_loss" {
                _ = try execute(box, "mutation")
                _exit(0)  // Successful receipt in flight: no close or ACK.
            }
            do {
                if mode == "tainted_control" {
                    let payload = withUnsafeBytes(of: Float(3)) { Data($0) }
                    _ = try box.control(.init(2, payload: payload), mutating: true) { reply in
                        if reply.tainted && reply.status == -2 && reply.value == 4 {
                            return .failed(.unknown(reply.diagnostic))
                        }
                        return .failed(.refusal(Failure.refused))
                    }
                } else if mode == "lost_control" {
                    _ = try box.control(.init(5), mutating: true) { _ in .accepted }
                } else {
                    _ = try execute(box, mode, timeout: 0.5)
                }
                throw Failure.check(#line)
            } catch MailboxFailure.unknown(let detail) {
                if mode == "tainted_control" { try require(detail == "clock readback failed") }
                try require(box.tainted)
                try expect(.restartRequired) { _ = try execute(box, "must-not-replay") }
                try box.close()
            }
            return WorkerReply([:])
        }
        try expect(.incompatible) { _ = try endpoint(pid, image: UUID()).ping() }
        try expect(.incompatible) {
            _ = try endpoint(pid, slice: cpu == CPU_TYPE_ARM64 ? CPU_TYPE_X86_64 : CPU_TYPE_ARM64).ping()
        }
        try expect(.wrongPeer) { _ = try endpoint(getppid()).ping() }
        try warmDispatchReadSource()
        let baseline = try descriptorCount()
        let box = try CommandMailbox(peer)
        let other = try CommandMailbox(endpoint(params["other"] as! pid_t))
        do { _ = try CommandMailbox(peer); throw Failure.check(#line) }
        catch MailboxFailure.rejected(let code, _) { try require(code == MGT_RDV_FAILURE) }
        let one = try execute(box, "one")
        try expect(.unacknowledged) { _ = try execute(box, "blocked") }
        let two = try execute(other, "two")
        try expect(.unacknowledged) { try other.acknowledge(one.ticket) }
        try other.acknowledge(two.ticket)
        try box.acknowledge(one.ticket)
        try other.close()
        do { _ = try execute(box, "refuse"); throw Failure.check(#line) } catch Failure.refused {}
        try checkControls(box, speedHelper: (params["speedHelper"] as? String).flatMap(UUID.init(uuidString:)))
        replaced = true
        try expect(.notSent(ESRCH)) { _ = try execute(box, "stale") }
        try expect(.notSent(ESRCH)) { _ = try box.control(.init(2), mutating: true) { _ in .accepted } }
        replaced = false
        _ = try accepted(box, "pause")
        try expect(.notStarted(targetLost: false)) { _ = try execute(box, "cancelled", timeout: 0.01) }
        _ = try accepted(box, "resumed")
        // A claimed budget never delays cancelling a request the game has not claimed.
        _ = try accepted(box, "pause")
        let cancelling = mgt_mailbox_monotonic_ns()
        try expect(.notStarted(targetLost: false)) {
            _ = try box.execute("cancelled", timeout: 0.01, claimedTimeout: 3) { _, message in .unknown(message) }
        }
        try require(mgt_mailbox_monotonic_ns() - cancelling < 1_000_000_000)
        _ = try accepted(box, "resumed")
        let idle = clock()
        usleep(100000)
        let cpuUS = clock() - idle
        try box.close()
        try box.close()

        var data = [String: [UInt64]]()
        for _ in 0..<20 {
            let start = mgt_mailbox_monotonic_ns()
            try require(try peer.ping()?.ready == true)
            let connected = try CommandMailbox(peer)
            _ = try accepted(connected, "first")
            data["reconnect", default: []].append(mgt_mailbox_monotonic_ns() - start)
            for _ in 0..<10 {
                let reply = try accepted(connected, "direct")
                data["total", default: []].append(reply.roundTripNS)
                data["queue", default: []].append(reply.queueNS)
                data["execution", default: []].append(reply.executionNS)
                data["client", default: []].append(reply.roundTripNS - reply.queueNS - reply.executionNS)
            }
            try connected.close()
        }
        let after = try descriptorCount()
        guard after == baseline else {
            throw Failure.descriptors(line: #line, expected: baseline, actual: after)
        }
        data["idle_us"] = [UInt64(cpuUS)]
        return WorkerReply(data)
    }
}
