import CoreFoundation
import Foundation

// The Dave-specific game command and readback, independent of the transport.
extension DaveLive {
    static let features: [String: UInt32] = [
        "oxygen": 1, "ammo": 2, "gameSpeed": 4, "infiniteDrones": 8, "damage": 32, "infiniteTraps": 64,
        "weightless": 128, "stealth": 256, "perfectCatch": 512, "infiniteWasabi": 1024,
        "infiniteStamina": 2048, "patientCustomers": 4096, "infiniteBattery": 8192,
        "damageMultiplier": 1 << 14, "autoHarpoon": 1 << 15, "freezeFish": 1 << 16, "infiniteItems": 1 << 17,
        "moneyMultiplier": 1 << 18, "itemMultiplier": 1 << 19,
        "noMaterialConsume": 1 << 20, "perfectServiceResult": 1 << 21
    ]
    static let toggles = Set(features.keys).subtracting(["gameSpeed", "damageMultiplier", "moneyMultiplier", "itemMultiplier"])
    private static let switches = toggles.reduce(UInt32.zero) { $0 | features[$1]! }
    private static let reset: UInt32 = 16
    private static let plan: UInt32 = 0x2000_0000
    private static let lock: UInt32 = 0x4000_0000
    private static let edit: UInt32 = 0x8000_0000
    private static let featureMask = features.values.reduce(0, |)
    private static let restaurantMask = ["infiniteWasabi", "infiniteStamina", "patientCustomers", "perfectServiceResult"]
        .reduce(UInt32.zero) { $0 | features[$1]! }
    private static let sharedMask = ["gameSpeed", "moneyMultiplier", "itemMultiplier", "noMaterialConsume"]
        .reduce(UInt32.zero) { $0 | features[$1]! }
    private static let diveMask = featureMask & ~(restaurantMask | sharedMask)
    // Matches DaveMetric in DaveRuntime.h. A missing field is unavailable.
    private static let fields = ["oxygenLevel", "oxygenCapacity", "rounds", "magazine", "drones", "traps",
                                 "swimSpeed", "depthBonus", "hitGrace", "breathTime", "gameSpeed",
                                 "carryCapacity", "gold", "bei", "chefFlame", "followers", "wasabi", "stamina",
                                 "lootPrice", "cargoPrice", "research", "trust", "serving", "likes",
                                 "charm", "tips", "otherSales", "battery", "damageMultiplier", "itemCount",
                                 "moneyMultiplier", "itemMultiplier"]
    private static let integerFields: Set<String> = [
        "oxygenLevel", "oxygenCapacity", "rounds", "magazine", "drones", "traps",
        "gold", "bei", "chefFlame", "followers", "wasabi", "research", "trust", "likes", "charm", "tips", "otherSales",
        "itemCount"
    ]

    // Paired vitals and supplies use their native toggle instead.
    private static let lockable = Set(fields).subtracting([
        "oxygenLevel", "oxygenCapacity", "rounds", "magazine", "gameSpeed", "moneyMultiplier", "itemMultiplier",
        "drones", "traps", "wasabi", "stamina", "battery", "itemCount"
    ])

    static func settingsPacket(_ settings: DavePreferences) -> Packet {
        let mask = settings.switches.reduce(plan) { $0 | features[$1]! }
        return Packet(action: mask, value: settings.speed)
    }

    struct Packet {
        var action: UInt32 = 0
        var enabled: Bool = false
        var value: Float = 0

        static let tag: UInt8 = 0xd9
        var frame: [UInt8] {
            var data: [UInt8] = [Self.tag, enabled ? 1 : 0, 0, 0]
            withUnsafeBytes(of: action.littleEndian) { data.append(contentsOf: $0) }
            withUnsafeBytes(of: value.bitPattern.littleEndian) { data.append(contentsOf: $0) }
            return data
        }

        var echo: [UInt32] { [UInt32(Self.tag), action, enabled ? 1 : 0, value.bitPattern] }
    }

    struct Snapshot {
        let available: UInt32
        let active: UInt32
        let accepted: Bool
        let baseRounds, generation, maxWasabi: UInt32
        let region, releases, requested: UInt32
        let frozenFish, removedStops: UInt32
        var locked = [String]()
        var readOnly = [String]()
        var values = [String: Float]()

        init(_ reply: [UInt32], request: Packet) throws {
            let names = DaveLive.fields
            let headerCount = 19
            guard reply.count == headerCount + names.count, reply.starts(with: request.echo), reply[4] <= 1,
                  reply[5] & ~DaveLive.featureMask == 0, reply[6] & ~reply[5] == 0, reply[7] & ~33 == 0,
                  reply[7] & reply[5] == reply[6] & 33 else {
                throw DaveLive.unavailable
            }
            accepted = reply[4] == 1
            available = reply[5]
            active = reply[6]
            baseRounds = reply[9]
            generation = reply[10]
            region = reply[11]
            maxWasabi = reply[12]
            releases = reply[15]
            requested = reply[16]
            frozenFish = reply[17]
            removedStops = reply[18]
            guard frozenFish <= 2048, frozenFish == 0 || active & DaveLive.features["freezeFish"]! != 0,
                  removedStops == 0 || region == 1
            else { throw DaveLive.unavailable }
            guard reply[13] & ~reply[8] == 0, reply[14] & ~reply[8] == 0, reply[13] & reply[14] == 0,
                  releases & ~511 == 0, requested & ~DaveLive.switches == 0,
                  active & DaveLive.switches & ~requested == 0 else { throw DaveLive.unavailable }
            for (index, name) in names.enumerated() {
                if reply[13] & (1 << index) != 0 {
                    guard DaveLive.lockable.contains(name) else { throw DaveLive.unavailable }
                    locked.append(name)
                }
                if reply[14] & (1 << index) != 0 { readOnly.append(name) }
                let number = Float(bitPattern: reply[index + headerCount])
                guard number.isFinite else { throw DaveLive.unavailable }
                if reply[8] & (1 << index) != 0 { values[name] = number }
                else if number != 0 { throw DaveLive.unavailable }
            }
            let dive = region == 1, restaurant = region == 2
            guard region <= 3, region != 0 || (values.isEmpty && available == 0),
                  dive || (available & DaveLive.diveMask == 0 && names.prefix(10).allSatisfy { values[$0] == nil }
                           && values["carryCapacity"] == nil && values["lootPrice"] == nil && values["cargoPrice"] == nil
                           && values["battery"] == nil && values["damageMultiplier"] == nil && values["itemCount"] == nil),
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
            let wasabi = DaveLive.features["infiniteWasabi"]!
            if let count = values["wasabi"] {
                guard (1...999).contains(maxWasabi), count >= 0, count.rounded() == count,
                      count <= Float(maxWasabi), active & wasabi == 0 || count > 0 else { throw DaveLive.unavailable }
            } else if maxWasabi != 0 || available & wasabi != 0 { throw DaveLive.unavailable }
            if let stamina = values["stamina"], !(0...1).contains(stamina) { throw DaveLive.unavailable }
            if let battery = values["battery"], !(0...100).contains(battery) { throw DaveLive.unavailable }
            let items = DaveLive.features["infiniteItems"]!
            if let uses = values["itemCount"] {
                guard values["battery"] == nil, (1...99).contains(uses), active & items == 0 || uses >= 2
                else { throw DaveLive.unavailable }
            }
            for (name, toggle) in [("drones", "infiniteDrones"), ("traps", "infiniteTraps"),
                                   ("battery", "infiniteBattery"), ("itemCount", "infiniteItems"),
                                   ("stamina", "infiniteStamina")] {
                let bit = DaveLive.features[toggle]!
                if let count = values[name] {
                    guard count >= 0, !DaveLive.integerFields.contains(name) || count.rounded() == count,
                          (count > 0) == (available & bit != 0)
                    else { throw DaveLive.unavailable }
                } else if available & bit != 0 { throw DaveLive.unavailable }
            }
            for (name, lower, limit) in [("gameSpeed", Float(0.1), Float(5)),
                                         ("damageMultiplier", Float(0.1), Float(100)),
                                         ("moneyMultiplier", Float(1), Float(100)),
                                         ("itemMultiplier", Float(1), Float(100))] {
                let bit = DaveLive.features[name]!
                if let rate = values[name] {
                    guard available & bit != 0, (lower...limit).contains(rate), (rate != 1) == (active & bit != 0)
                    else { throw DaveLive.unavailable }
                } else if available & bit != 0 { throw DaveLive.unavailable }
            }
            let bit = request.action
            if bit == 0 || bit == DaveLive.reset {
                guard accepted, bit == 0 || (active == 0 && locked.isEmpty && requested == 0)
                else { throw DaveLive.unavailable }
            } else if bit & DaveLive.plan != 0 {
                guard accepted, bit == DaveLive.plan | requested,
                      values["gameSpeed"].map({ $0 == request.value }) ?? true else { throw DaveLive.unavailable }
            } else if accepted && bit & DaveLive.lock != 0 {
                let index = Int(bit - DaveLive.lock)
                guard names.indices.contains(index), locked.contains(names[index]) == request.enabled
                else { throw DaveLive.unavailable }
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
            } else if accepted { throw DaveLive.unavailable }
        }
    }

    static func packet(_ command: SelectedWorkerCommand, _ params: [String: Any], observed: Snapshot?) throws -> Packet {
        // A scene read already in the FIFO may have replaced the worker's
        // last snapshot by the time an edit from the old UI reaches us.
        // Reject it before creating a journal entry or sending any write.
        var params = params
        if command == .setValue || command == .setLock {
            guard let observed else { throw Self.unavailable }
            guard let raw = params.removeValue(forKey: "generation") as? NSNumber,
                  CFGetTypeID(raw) != CFBooleanGetTypeID(), let generation = UInt32(exactly: raw.doubleValue)
            else { throw WorkerFailure.invalid("Invalid Dave scene generation.") }
            guard generation == observed.generation, observed.region != 0 else {
                throw WorkerFailure("not_ready", "daveTheDiver.status.waiting")
            }
        }
        switch command {
        case .disableAll, .disconnect:
            if params.isEmpty { return Packet(action: Self.reset) }
        case .setLock:
            if params.count == 2, let key = params["field"] as? String, Self.lockable.contains(key),
               let index = Self.fields.firstIndex(of: key), let locked = params["locked"] as? NSNumber,
               CFGetTypeID(locked) == CFBooleanGetTypeID() {
                return Packet(action: Self.lock + UInt32(index), enabled: locked.boolValue)
            }
        case .setValue:
            if params.count == 2, let key = params["field"] as? String, key != "gameSpeed",
               let index = Self.fields.firstIndex(of: key),
               let value = params["value"] as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID(),
               value.floatValue.isFinite, !Self.integerFields.contains(key) ||
               (value.doubleValue.rounded() == value.doubleValue && Double(value.floatValue) == value.doubleValue) {
                return Packet(action: Self.edit + UInt32(index), value: value.floatValue)
            }
        default: break
        }
        throw WorkerFailure.invalid("Invalid live feature or value.")
    }
}
