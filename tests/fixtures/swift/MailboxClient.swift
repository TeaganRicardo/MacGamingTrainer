import Darwin
import Foundation
import MGTMailboxClient

private func require(_ condition: @autoclosure () throws -> Bool, line: Int = #line) throws {
    guard try condition() else { throw Failure.check(line) }
}

private enum Failure: Error { case check(Int), refused }

private func expect(_ expected: MailboxFailure, _ work: () throws -> Void) throws {
    do { try work(); throw Failure.check(#line) }
    catch let error as MailboxFailure { try require(error == expected) }
}

private func execute(_ box: CommandMailbox, _ source: String, timeout: Double = 2) throws -> MailboxCommandReply {
    try box.execute(source, timeout: timeout) { status, message in
        if status == -1000 { return .refusal(Failure.refused) }
        return .unknown(message)
    }
}

/// The game claims at once and finishes 800 ms later. Its classifier, not
/// the transport, still decides what a late error means.
private func slow(_ box: CommandMailbox, _ word: String, claimed: Double) throws -> MailboxCommandReply {
    try box.execute("slow:\(word)", timeout: 0.3, claimedTimeout: claimed) { status, message in
        if message.contains("MGT_OUTCOME_UNKNOWN:") { return .unknown(message) }
        if status == -1000 { return .refusal(Failure.refused) }
        return .unknown(message)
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

private func descriptorCount() throws -> Int {
    try FileManager.default.contentsOfDirectory(atPath: "/dev/fd").count
}

final class SelectedWorkerAdapter: WorkerAdapter {
    init(dataDirectory: URL) throws {}
    func close() {}

    func response(_ request: WorkerInvocation) throws -> any WorkerResponse {
        try dispatch(request.command, params: request.moduleParameters(), requestID: request.id).wireResponse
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
        if mode.hasPrefix("retained_") {
            try retained(mode, peer: peer, journal: URL(fileURLWithPath: params["journal"] as! String))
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
        if mode == "reconnect" {
            try expect(.restartRequired) { _ = try CommandMailbox(peer) }
            return WorkerReply([:])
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
        try require(try descriptorCount() == baseline)
        data["idle_us"] = [UInt64(cpuUS)]
        return WorkerReply(data)
    }
}
