import CoreFoundation
import Foundation

/// Readiness is specific to an observed Direct session. No intent survives detach.
final class DaveLive {
    static let unavailable = WorkerFailure("runtime_unavailable", "daveTheDiver.live.unavailable")
    static let unknown = WorkerFailure("outcome_unknown", "daveTheDiver.live.restart")
    private static let features: [String: UInt8] = ["oxygen": 1, "ammo": 2, "slow": 4, "fast": 8]
    private static let reset: UInt8 = 16

    private struct Snapshot {
        let available: UInt8
        let active: UInt8
        let accepted: Bool

        init(_ reply: [UInt8], request: [UInt8]) throws {
            guard reply.count == 6, reply.starts(with: request), reply[3] <= 1,
                  reply[4] < 16, reply[5] & ~reply[4] == 0, reply[5] & 12 != 12 else {
                throw DaveLive.unavailable
            }
            available = reply[4]
            active = reply[5]
            accepted = reply[3] == 1
            let bit = request[1]
            if bit == 0 {
                guard accepted else { throw DaveLive.unavailable }
            } else if bit == DaveLive.reset {
                guard accepted && active == 0 else { throw DaveLive.unavailable }
            } else if accepted {
                guard available & bit != 0, (active & bit != 0) == (request[2] == 1) else {
                    throw DaveLive.unavailable
                }
            }
        }
    }

    private let direct: DaveDirect
    private let journal: RuntimeRecoveryJournal
    private let session: RuntimeTargetSession<Void, Snapshot>

    init(directory: URL) throws {
        direct = try DaveDirect(manifest: WorkerConfiguration.manifestURL)
        journal = RuntimeRecoveryJournal(path: directory.appendingPathComponent("runtime-recovery.json"),
                                         codec: JournalFormat.receipts(version: 1))
        session = RuntimeTargetSession(journal: journal, desired: ())
    }

    func close() {
        direct.close()
        session.detach()
    }

    private func reply(pid: Int32? = nil, restart: Bool = false) -> WorkerReply {
        var payload: [String: Any] = ["connected": session.observed != nil, "liveAvailable": pid != nil,
                                      "directState": direct.state.rawValue,
                                      "liveRestartRequired": restart || direct.state == .restart]
        guard let pid = pid ?? direct.observedPID else {
            return WorkerReply(payload, target: ["kind": "observation"])
        }
        payload["pid"] = Int(pid)
        if let snapshot = session.observed {
            payload["available"] = Self.features.filter { snapshot.available & $0.value != 0 }.keys.sorted()
            payload["active"] = Self.features.filter { snapshot.active & $0.value != 0 }.keys.sorted()
        }
        return WorkerReply(payload, target: ["kind": "process", "pid": Int(pid)])
    }

    /// Keep save inventory available even on Linux, on an unsupported build,
    /// or while the native runtime is unavailable. A scan never opens a new connection.
    func status() -> WorkerReply {
        guard let target = try? direct.locate() else {
            close()
            return reply()
        }
        if direct.state == .restart {
            close()
            return reply(pid: target.lifetime.pid, restart: true)
        }
        if session.binding?.lifetime.same(target.lifetime) != true { close() }
        do {
            if let pending = try journal.read(), !target.lifetime.replaces(pending.lifetime) {
                close()
                return reply(pid: target.lifetime.pid, restart: true)
            }
        } catch {
            close()
            return reply(pid: target.lifetime.pid, restart: true)
        }
        if let owner = session.binding {
            do {
                let snapshot = try exchange([0xD4, 0, 0])
                try session.observe(snapshot, for: owner, verifiedReady: true)
                return reply(pid: target.lifetime.pid, restart: !session.ready)
            } catch { close() }
        }
        return reply(pid: target.lifetime.pid)
    }

    private func exchange(_ request: [UInt8]) throws -> Snapshot {
        try direct.exchange(request) { try Snapshot($0, request: request) }
    }

    func connect() throws -> WorkerReply {
        guard let target = try? direct.locate() else { close(); throw Self.unavailable }
        guard direct.state != .restart else { close(); throw Self.unknown }
        do {
            if session.binding?.lifetime.same(target.lifetime) != true {
                close()
                _ = try session.bind(target)
                try journal.requireClear(target.lifetime)
                try direct.connect()
            }
            guard let owner = session.binding else { throw Self.unavailable }
            let snapshot = try exchange([0xD4, 0, 0])
            try session.observe(snapshot, for: owner, verifiedReady: true)
            guard session.ready else { throw Self.unknown }
            return reply(pid: target.lifetime.pid)
        } catch RecoveryFailure.unknown {
            close()
            throw Self.unknown
        } catch {
            close()
            throw (error as? WorkerFailure) ?? Self.unavailable
        }
    }

    func change(params: [String: Any], requestID: String, disconnect: Bool = false) throws -> WorkerReply {
        let bit: UInt8
        let enable: Bool
        if disconnect && params.isEmpty {
            bit = Self.reset
            enable = false
        } else if !disconnect, params.count == 2, let name = params["feature"] as? String,
                  let feature = Self.features[name], let value = params["enabled"] as? NSNumber,
                  CFGetTypeID(value) == CFBooleanGetTypeID() {
            bit = feature
            enable = value.boolValue
        } else {
            throw WorkerFailure.invalid("Invalid live feature or value.")
        }
        guard let owner = session.binding, let target = try? direct.locate(), direct.state == .ready,
              target.lifetime.same(owner.lifetime) else { close(); throw Self.unavailable }
        let frame: [UInt8] = [0xD4, bit, enable ? 1 : 0]
        let result: Snapshot
        do {
            let request = try session.begin(owner, method: disconnect ? "disconnect" : "set_feature",
                                            requestID: requestID)
            result = try exchange(frame)
            try session.complete(request, for: owner)
            try session.observe(result, for: owner, verifiedReady: true)
        } catch {
            close()
            throw Self.unknown
        }
        if disconnect { close() }
        guard result.accepted else { throw WorkerFailure("not_ready", "daveTheDiver.live.waiting") }
        return reply(pid: target.lifetime.pid)
    }
}
