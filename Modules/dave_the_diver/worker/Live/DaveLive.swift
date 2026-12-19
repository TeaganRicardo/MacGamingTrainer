import CoreFoundation
import Foundation

/// Readiness is specific to an observed Direct session. No intent survives detach.
final class DaveLive {
    static let unavailable = WorkerFailure("runtime_unavailable", "daveTheDiver.status.unavailable")
    static let unknown = WorkerFailure("outcome_unknown", "daveTheDiver.status.restart")
    private static let features: [String: UInt16] = [
        "oxygen": 1, "ammo": 2, "gameSpeed": 4, "infiniteDrones": 8, "damage": 32, "infiniteTraps": 64,
        "weightless": 128, "stealth": 256, "perfectCatch": 512, "infiniteWasabi": 1024,
        "infiniteStamina": 2048, "patientCustomers": 4096, "infiniteBattery": 8192
    ]
    private static let reset: UInt16 = 16
    private static let edit: UInt16 = 0x8000
    private static let featureMask = UInt32(features.values.reduce(0, |))
    private static let restaurantMask = ["infiniteWasabi", "infiniteStamina", "patientCustomers"]
        .reduce(UInt16.zero) { $0 | features[$1]! }
    private static let diveMask = UInt16(featureMask) & ~(restaurantMask | features["gameSpeed"]!)
    // Matches DaveMetric in DaveRuntime.h. A missing field is unavailable.
    private static let fields = ["oxygenLevel", "oxygenCapacity", "rounds", "magazine", "drones", "traps",
                                 "swimSpeed", "depthBonus", "hitGrace", "breathTime", "gameSpeed",
                                 "carryCapacity", "gold", "bei", "chefFlame", "followers", "wasabi", "stamina",
                                 "lootPrice", "cargoPrice", "research", "trust", "serving", "likes",
                                 "charm", "tips", "otherSales", "battery"]
    private static let integerFields: Set<String> = [
        "oxygenLevel", "oxygenCapacity", "rounds", "magazine", "drones", "traps",
        "gold", "bei", "chefFlame", "followers", "wasabi", "research", "trust", "likes", "charm", "tips", "otherSales"
    ]

    private struct Packet {
        var action: UInt16 = 0
        var enabled: Bool = false
        var value: Float = 0

        var frame: [UInt8] {
            [0xd5, UInt8(truncatingIfNeeded: action), enabled ? 1 : 0, UInt8(action >> 8)]
                + withUnsafeBytes(of: value.bitPattern.littleEndian) { Array($0) }
        }

        var echo: [UInt32] { [0xd5, UInt32(action), enabled ? 1 : 0, value.bitPattern] }
    }

    private struct Snapshot {
        let available: UInt16
        let active: UInt16
        let accepted: Bool
        let baseRounds, generation, maxWasabi: UInt32
        var values = [String: Float]()

        init(_ reply: [UInt32], request: Packet) throws {
            let names = DaveLive.fields
            guard reply.count == 13 + names.count, reply.starts(with: request.echo), reply[4] <= 1,
                  reply[5] & ~DaveLive.featureMask == 0, reply[6] & ~reply[5] == 0, reply[7] & ~33 == 0,
                  reply[7] & reply[5] == reply[6] & 33, reply[8] >> names.count == 0 else {
                throw DaveLive.unavailable
            }
            accepted = reply[4] == 1
            available = UInt16(reply[5])
            active = UInt16(reply[6])
            baseRounds = reply[9]
            generation = reply[10]
            let region = reply[11]
            maxWasabi = reply[12]
            for (index, name) in names.enumerated() {
                let number = Float(bitPattern: reply[index + 13])
                guard number.isFinite else { throw DaveLive.unavailable }
                if reply[8] & (1 << index) != 0 { values[name] = number }
                else if number != 0 { throw DaveLive.unavailable }
            }
            let dive = region == 1, restaurant = region == 2
            guard region <= 3, region != 0 || (values.isEmpty && available == 0),
                  dive || (available & DaveLive.diveMask == 0 && names.prefix(10).allSatisfy { values[$0] == nil }
                           && values["carryCapacity"] == nil && values["lootPrice"] == nil && values["cargoPrice"] == nil
                           && values["battery"] == nil),
                  restaurant || (available & DaveLive.restaurantMask == 0 &&
                    ["wasabi", "stamina", "serving", "likes", "charm", "tips", "otherSales"].allSatisfy { values[$0] == nil }) else {
                throw DaveLive.unavailable
            }
            if dive {
                guard let hp = values["oxygenLevel"], let max = values["oxygenCapacity"], hp > 0, hp <= max
                else { throw DaveLive.unavailable }
            }
            if let rounds = values["rounds"] {
                guard let size = values["magazine"], baseRounds > 0, Float(baseRounds) <= size,
                      rounds >= 0, rounds <= size else { throw DaveLive.unavailable }
            } else if baseRounds != 0 || available & 2 != 0 { throw DaveLive.unavailable }
            if let count = values["wasabi"] {
                guard (1...999).contains(maxWasabi), count <= Float(maxWasabi) else { throw DaveLive.unavailable }
            } else if maxWasabi != 0 { throw DaveLive.unavailable }
            if let stamina = values["stamina"], !(0...1).contains(stamina) { throw DaveLive.unavailable }
            if let battery = values["battery"], !(0...100).contains(battery) { throw DaveLive.unavailable }
            for (name, bit) in [("drones", UInt16(8)), ("traps", UInt16(64)), ("battery", UInt16(8192)),
                                ("wasabi", UInt16(1024)), ("stamina", UInt16(2048))] {
                if let count = values[name] {
                    guard count >= 0, !DaveLive.integerFields.contains(name) || count.rounded() == count,
                          (count > 0) == (available & bit != 0)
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
            } else if accepted && bit >= DaveLive.edit {
                let field = Int(bit - DaveLive.edit)
                guard names.indices.contains(field), let observed = values[names[field]] else {
                    throw DaveLive.unavailable
                }
                let tolerance: Float = switch names[field] {
                case "stamina": 0.000001
                case "carryCapacity": 0.001
                case "battery": 0.0001
                default: 0
                }
                guard abs(observed - request.value) <= tolerance else { throw DaveLive.unavailable }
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
            payload["preparation"] = direct.preparation.rawValue
            payload["canLaunch"] = direct.canLaunch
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
            payload["maxWasabi"] = snapshot.maxWasabi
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
               value.floatValue.isFinite, !Self.integerFields.contains(key) ||
               (value.doubleValue.rounded() == value.doubleValue && Double(value.floatValue) == value.doubleValue) {
                return Packet(action: Self.edit + UInt16(index), value: value.floatValue)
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
