import CoreFoundation
import Foundation

/// Readiness is specific to an observed Direct session. No intent survives detach.
final class DaveLive {
    static let unavailable = WorkerFailure("runtime_unavailable", "daveTheDiver.status.unavailable")
    static let unknown = WorkerFailure("outcome_unknown", "daveTheDiver.status.restart")
    private static let features: [String: UInt8] = [
        "oxygen": 1, "ammo": 2, "gameSpeed": 4, "infiniteDrones": 8, "damage": 32, "infiniteTraps": 64
    ]
    private static let reset: UInt8 = 16
    // Matches DaveMetric in DaveRuntime.h. A missing field is unavailable.
    private static let fields = ["oxygenLevel", "oxygenCapacity", "rounds", "magazine", "drones", "traps",
                                 "swimSpeed", "depthBonus", "hitGrace", "breathTime", "gameSpeed"]

    private struct Packet {
        var action: UInt8 = 0
        var enabled: Bool = false
        var value: Float = 0

        var frame: [UInt8] {
            [0xd4, action, enabled ? 1 : 0, 0] + withUnsafeBytes(of: value.bitPattern.littleEndian) { Array($0) }
        }

        var echo: [UInt32] { [0xd4, UInt32(action), enabled ? 1 : 0, value.bitPattern] }
    }

    private struct Snapshot {
        let available: UInt8
        let active: UInt8
        let accepted: Bool
        let baseRounds, generation: UInt32
        var values = [String: Float]()

        init(_ reply: [UInt32], request: Packet) throws {
            let names = DaveLive.fields
            guard reply.count == 11 + names.count, reply.starts(with: request.echo), reply[4] <= 1,
                  reply[5] & ~111 == 0, reply[6] & ~reply[5] == 0, reply[7] & ~33 == 0,
                  reply[7] & reply[5] == reply[6] & 33, reply[8] >> names.count == 0 else {
                throw DaveLive.unavailable
            }
            accepted = reply[4] == 1
            available = UInt8(reply[5])
            active = UInt8(reply[6])
            baseRounds = reply[9]
            generation = reply[10]
            for (index, name) in names.enumerated() {
                let number = Float(bitPattern: reply[index + 11])
                guard number.isFinite else { throw DaveLive.unavailable }
                if reply[8] & (1 << index) != 0 { values[name] = number }
                else if number != 0 { throw DaveLive.unavailable }
            }
            if !values.isEmpty {
                guard let hp = values["oxygenLevel"], let max = values["oxygenCapacity"], hp > 0, hp <= max
                else { throw DaveLive.unavailable }
            }
            if let rounds = values["rounds"] {
                guard let size = values["magazine"], baseRounds > 0, Float(baseRounds) <= size,
                      rounds >= 0, rounds <= size else { throw DaveLive.unavailable }
            } else if baseRounds != 0 || available & 2 != 0 { throw DaveLive.unavailable }
            for (name, bit) in [("drones", UInt8(8)), ("traps", UInt8(64))] {
                if let count = values[name] {
                    guard count >= 0, count.rounded() == count, (count > 0) == (available & bit != 0)
                    else { throw DaveLive.unavailable }
                } else if available & bit != 0 { throw DaveLive.unavailable }
            }
            if let speed = values["gameSpeed"] {
                guard available & 4 != 0, (0.1...5).contains(speed), (speed != 1) == (active & 4 != 0)
                else { throw DaveLive.unavailable }
            } else if available & 4 != 0 { throw DaveLive.unavailable }
            let bit = request.action
            if bit == 0 || bit == DaveLive.reset {
                guard accepted, bit == 0 || active == 0 else { throw DaveLive.unavailable }
            } else if accepted && bit >= 128 {
                let field = Int(bit - 128)
                guard names.indices.contains(field), values[names[field]] == request.value
                else { throw DaveLive.unavailable }
            } else if accepted {
                guard available & bit != 0, (active & bit != 0) == request.enabled else { throw DaveLive.unavailable }
            }
        }
    }

    private let direct: DaveDirect
    private let journal: RuntimeRecoveryJournal
    private let session: RuntimeTargetSession<Void, Snapshot>

    init(directory: URL) throws {
        direct = try DaveDirect(manifest: WorkerConfiguration.manifestURL, directory: directory)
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
        if pid == nil {
            let setup = direct.preparation
            payload["preparation"] = setup.rawValue
            payload["canLaunch"] = direct.state == .absent && setup == .prepared
        }
        guard let pid = pid ?? direct.observedPID else {
            return WorkerReply(payload, target: ["kind": "observation"])
        }
        payload["pid"] = Int(pid)
        if let snapshot = session.observed {
            payload["available"] = Self.features.filter { snapshot.available & $0.value != 0 }.keys.sorted()
            payload["active"] = Self.features.filter { snapshot.active & $0.value != 0 }.keys.sorted()
            payload["values"] = snapshot.values
            payload["baseRounds"] = snapshot.baseRounds
            payload["generation"] = snapshot.generation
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
                let snapshot = try exchange(Packet())
                try session.observe(snapshot, for: owner, verifiedReady: true)
                return reply(pid: target.lifetime.pid, restart: !session.ready)
            } catch { close() }
        }
        return reply(pid: target.lifetime.pid)
    }

    private func exchange(_ request: Packet) throws -> Snapshot {
        try direct.exchange(request.frame) { try Snapshot($0, request: request) }
    }

    func prepare(restore: Bool) throws -> WorkerReply {
        guard session.binding == nil else { throw Self.unavailable }
        try direct.prepare(restore: restore)
        return status()
    }

    func launch() throws -> WorkerReply {
        guard session.binding == nil else { throw Self.unavailable }
        try direct.launch()
        return WorkerReply([:], target: ["kind": "observation"])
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
            let snapshot = try exchange(Packet())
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

    private func packet(_ command: SelectedWorkerCommand, _ params: [String: Any]) throws -> Packet {
        switch command {
        case .disableAll, .disconnect:
            if params.isEmpty { return Packet(action: Self.reset) }
        case .setFeature:
            if params.count == 2, let name = params["feature"] as? String, name != "gameSpeed",
               let bit = Self.features[name], let value = params["enabled"] as? NSNumber,
               CFGetTypeID(value) == CFBooleanGetTypeID() {
                return Packet(action: bit, enabled: value.boolValue)
            }
        case .setValue:
            if params.count == 2, let key = params["field"] as? String, let index = Self.fields.firstIndex(of: key),
               let value = params["value"] as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID(),
               value.floatValue.isFinite {
                return Packet(action: 128 + UInt8(index), value: value.floatValue)
            }
        default: break
        }
        throw WorkerFailure.invalid("Invalid live feature or value.")
    }

    func change(_ command: SelectedWorkerCommand, params: [String: Any], requestID: String) throws -> WorkerReply {
        let packet = try packet(command, params)
        guard let owner = session.binding, let target = try? direct.locate(), direct.state == .ready,
              target.lifetime.same(owner.lifetime) else { close(); throw Self.unavailable }
        let result: Snapshot
        do {
            let request = try session.begin(owner, method: command.rawValue, requestID: requestID)
            result = try exchange(packet)
            try session.complete(request, for: owner)
            try session.observe(result, for: owner, verifiedReady: true)
        } catch {
            close()
            throw Self.unknown
        }
        if command == .disconnect { close() }
        guard result.accepted else { throw WorkerFailure("not_ready", "daveTheDiver.status.waiting") }
        return reply(pid: target.lifetime.pid)
    }
}
