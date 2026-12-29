import CoreFoundation
import Foundation

// The Dave-specific game command and readback, independent of the transport.
extension DaveLive {
    static let features: [String: UInt32] = [
        "oxygen": 1, "ammo": 2, "gameSpeed": 4, "infiniteDrones": 8, "damage": 32, "infiniteTraps": 64,
        "weightless": 128, "stealth": 256, "perfectCatch": 512, "infiniteWasabi": 1024,
        "infiniteStamina": 2048, "patientCustomers": 4096, "keepMenuPortions": 8192,
        "damageMultiplier": 1 << 14, "autoHarpoon": 1 << 15, "freezeFish": 1 << 16, "infiniteItems": 1 << 17,
        "moneyMultiplier": 1 << 18, "itemMultiplier": 1 << 19,
        "noMaterialConsume": 1 << 20, "perfectServiceResult": 1 << 21, "fishFarmIgnoreDensity": 1 << 22
    ]
    // What the loaded save accepts now. Reported with the features, never switched.
    static let actions: [String: UInt32] = ["crops": 1 << 23, "breeding": 1 << 24, "storage": 1 << 25]
    // Ordered like DaveStore in DaveRuntime.h. item_catalog.json uses these names.
    static let stores = ["ingredients", "inventory", "seaPeople", "jungleIngredients", "jungleItems"]
    static let toggles = Set(features.keys).subtracting(["gameSpeed", "damageMultiplier"])
    private static let switches = toggles.reduce(UInt32.zero) { $0 | features[$1]! }
    private static let reset: UInt32 = 16
    private static let counts: UInt32 = 0x0400_0000
    private static let stock: UInt32 = 0x0800_0000
    private static let run: UInt32 = 0x1000_0000
    private static let plan: UInt32 = 0x2000_0000
    private static let lock: UInt32 = 0x4000_0000
    private static let edit: UInt32 = 0x8000_0000
    private static let featureMask = features.values.reduce(0, |)
    private static let actionMask = actions.values.reduce(0, |)
    private static let restaurantMask = ["infiniteWasabi", "infiniteStamina", "patientCustomers", "perfectServiceResult", "keepMenuPortions"]
        .reduce(UInt32.zero) { $0 | features[$1]! }
    // These rules belong to the process, not to a scene.
    private static let sharedMask = ["moneyMultiplier", "itemMultiplier", "noMaterialConsume", "fishFarmIgnoreDensity"]
        .reduce(UInt32.zero) { $0 | features[$1]! }
    private static let diveMask = featureMask & ~(restaurantMask | sharedMask | features["gameSpeed"]!)
    // Matches DaveMetric in DaveRuntime.h. A missing field is unavailable.
    private static let fields = ["oxygenLevel", "oxygenCapacity", "rounds", "magazine", "drones", "traps",
                                 "swimSpeed", "depthBonus", "hitGrace", "breathTime", "gameSpeed",
                                 "carryCapacity", "gold", "bei", "chefFlame", "followers", "wasabi", "stamina",
                                 "lootPrice", "cargoPrice", "research", "trust", "serving", "likes",
                                 "charm", "tips", "otherSales", "battery", "damageMultiplier", "itemCount"]
    static let integerFields: Set<String> = [
        "oxygenLevel", "oxygenCapacity", "rounds", "magazine", "drones", "traps",
        "gold", "bei", "chefFlame", "followers", "wasabi", "research", "trust", "likes", "charm", "tips", "otherSales",
        "itemCount"
    ]

    /// Whole fields preserve every integer digit from the native Float, while
    /// real controls use the shortest decimal that round-trips to that Float.
    static func displayedValue(_ field: String, _ value: Float) -> Double {
        integerFields.contains(field) ? Double(value) : Double(String(value))!
    }

    // Paired settings and supplies use their native toggle instead.
    static let lockable = Set(fields).subtracting([
        "oxygenLevel", "oxygenCapacity", "rounds", "magazine", "gameSpeed",
        "drones", "traps", "wasabi", "stamina", "battery", "itemCount"
    ])

    static func validLockValue(_ field: String, _ value: Float) -> Bool {
        guard lockable.contains(field), value.isFinite,
              !integerFields.contains(field) || value.rounded() == value else { return false }
        switch field {
        case "swimSpeed": return (Float(0.1)...5).contains(value)
        case "damageMultiplier": return (Float(0.1)...100).contains(value)
        case "depthBonus": return (0...1000).contains(value)
        case "hitGrace": return (0...60).contains(value)
        case "breathTime", "lootPrice", "cargoPrice": return (Float(0.1)...10).contains(value)
        case "carryCapacity", "serving": return (1...9999).contains(value)
        case "charm": return (0...9999).contains(value)
        case "gold", "bei", "followers", "tips", "otherSales": return (0...9_999_999).contains(value)
        case "chefFlame", "research", "trust", "likes": return (0...999_999).contains(value)
        default: return false
        }
    }

    static func settingsPacket(_ settings: DavePreferences) -> Packet {
        let mask = settings.switches.reduce(plan) { $0 | features[$1]! }
        var extra: [UInt32] = []
        if !settings.locks.isEmpty {
            var lockMask: UInt32 = 0
            var values: [UInt32] = []
            for (index, name) in fields.enumerated() {
                if let value = settings.locks[name] {
                    lockMask |= 1 << index
                    values.append(value.bitPattern)
                }
            }
            if lockMask != 0 { extra = [lockMask, UInt32(truncatingIfNeeded: settings.lockOwner), UInt32(settings.lockOwner >> 32)] + values }
        }
        return Packet(action: mask, value: settings.speed, first: settings.rates["moneyMultiplier"]!.bitPattern,
                      second: settings.rates["itemMultiplier"]!.bitPattern, extra: extra)
    }

    struct Packet {
        var action: UInt32 = 0
        var enabled: Bool = false
        var value: Float = 0
        var first: UInt32 = 0
        var second: UInt32 = 0
        var extra: [UInt32] = []

        static let counts = Packet(action: DaveLive.counts)
        static let tag: UInt8 = 0xdc
        var frame: [UInt8] {
            var data: [UInt8] = [Self.tag, enabled ? 1 : 0, 0, 0]
            for word in [action, value.bitPattern, first, second] + extra {
                withUnsafeBytes(of: word.littleEndian) { data.append(contentsOf: $0) }
            }
            return data
        }

        var echo: [UInt32] { [UInt32(Self.tag), action, enabled ? 1 : 0, value.bitPattern, first, second] }

        /// Whether `command` sends this kind of packet.
        func carries(_ command: SelectedWorkerCommand) -> Bool {
            func isOne(of names: [String], from base: UInt32) -> Bool {
                action >= base && action - base < UInt32(names.count)
            }
            switch command {
            case .disableAll: return action == DaveLive.reset && enabled
            case .disconnect: return action == DaveLive.reset && !enabled
            case .setFeature, .setGameSpeed, .setMultiplier: return action & ~DaveLive.featureMask == DaveLive.plan
            case .setLock: return isOne(of: DaveLive.fields, from: DaveLive.lock)
            case .setValue: return isOne(of: DaveLive.fields, from: DaveLive.edit)
            case .setItemCount: return isOne(of: DaveLive.stores, from: DaveLive.stock)
            case .waterCrops, .ripenCrops, .breedFish: return action == DaveLive.farmAction(command)
            default: return false
            }
        }
    }

    // Ordered like DaveRun in DaveRuntime.h.
    private static func farmAction(_ command: SelectedWorkerCommand) -> UInt32? {
        [SelectedWorkerCommand.waterCrops, .ripenCrops, .breedFish].firstIndex(of: command).map { run | UInt32($0 + 1) }
    }

    struct Snapshot {
        let available: UInt32
        let active: UInt32
        let accepted: Bool
        let baseRounds, generation, maxWasabi: UInt32
        let saveToken: UInt64
        let region, releases, requested: UInt32
        let frozenFish, removedStops: UInt32
        var locked = [String]()
        var readOnly = [String]()
        var values = [String: Float]()
        // Rates that are running now, and the outcome of an item or farm request.
        var rates = [String: Float]()
        let results: [UInt32]

        private static let headerCount = 27
        private static var wordCount: Int { headerCount + DaveLive.fields.count }

        /// A retained terminal packet with the exact supported shape and
        /// command echo, independent of whether the effect can be verified.
        static func carriesRetainedReceipt(_ bytes: Data, method: String) -> Bool {
            guard let words = try? JSONDecoder().decode([UInt32].self, from: bytes) else { return false }
            return retainedPacket(words, method: method) != nil
        }

        private static func retainedPacket(_ words: [UInt32], method: String) -> Packet? {
            guard words.count == wordCount, let command = SelectedWorkerCommand(rawValue: method),
                  let packet = Packet(echo: words), words.starts(with: packet.echo),
                  packet.carries(command) else { return nil }
            return packet
        }

        /// Keep the packet together with the result, so a recovered lock
        /// uses the same field, save owner and readback as a live reply.
        static func provenRetainedReply(_ bytes: Data, method: String) -> (packet: Packet, snapshot: Snapshot)? {
            guard let reply = try? JSONDecoder().decode([UInt32].self, from: bytes),
                  let packet = retainedPacket(reply, method: method),
                  let snapshot = try? Snapshot(reply, request: packet) else { return nil }
            return (packet, snapshot)
        }

        /// Refusals prove the command ended without changing the saved lock.
        /// A verified edit updates only an existing lock for this save.
        func confirmedLocks(for packet: Packet, in desired: DavePreferences) throws -> DavePreferences? {
            guard accepted else { return nil }
            if packet.carries(.setLock) {
                let field = DaveLive.fields[Int(packet.action - DaveLive.lock)]
                let actual = values[field]
                guard !packet.enabled || actual != nil else { throw DaveLive.unavailable }
                return try desired.withLock(field, value: packet.enabled ? actual : nil, owner: saveToken)
            }
            if packet.carries(.setValue) {
                let field = DaveLive.fields[Int(packet.action - DaveLive.edit)]
                guard let actual = values[field] else { throw DaveLive.unavailable }
                return desired.updatingLockedValue(field, value: actual, owner: saveToken)
            }
            return nil
        }

        /// Only a decoded reply with this packet's verified echo reaches here.
        /// A fully verified rejection is a known outcome, never a claimed success.
        func receipt(method: String, requestID: String?, sequence: UInt64) -> [String: Any] {
            var receipt: [String: Any] = ["method": method, "ackSequence": sequence,
                                          "accepted": accepted, "generation": Int(generation)]
            receipt["requestId"] = requestID
            return receipt
        }

        init(_ reply: [UInt32], request: Packet) throws {
            let names = DaveLive.fields
            let headerCount = Self.headerCount, actions = DaveLive.actionMask
            guard reply.count == Self.wordCount, reply.starts(with: request.echo), reply[6] <= 1,
                  reply[7] & ~(DaveLive.featureMask | actions) == 0, reply[8] & ~(reply[7] & ~actions) == 0,
                  reply[9] & ~33 == 0, reply[9] & reply[7] == reply[8] & 33 else {
                throw DaveLive.unavailable
            }
            accepted = reply[6] == 1
            available = reply[7]
            active = reply[8]
            baseRounds = reply[11]
            generation = reply[12]
            region = reply[13]
            maxWasabi = reply[14]
            releases = reply[17]
            requested = reply[18]
            frozenFish = reply[19]
            removedStops = reply[20]
            results = [reply[23], reply[24]]
            saveToken = UInt64(reply[25]) | UInt64(reply[26]) << 32
            guard reply[15] == 0 || saveToken != 0 else { throw DaveLive.unavailable }
            guard frozenFish <= 2048, frozenFish == 0 || active & DaveLive.features["freezeFish"]! != 0,
                  removedStops == 0 || region == 1
            else { throw DaveLive.unavailable }
            guard reply[15] & ~reply[10] == 0, reply[16] & ~reply[10] == 0, reply[15] & reply[16] == 0,
                  releases & ~511 == 0, requested & ~DaveLive.switches == 0,
                  active & DaveLive.switches & ~requested == 0 else { throw DaveLive.unavailable }
            for (name, reported) in [("moneyMultiplier", reply[21]), ("itemMultiplier", reply[22])] {
                let rate = Float(bitPattern: reported)
                guard (1...100).contains(rate) else { throw DaveLive.unavailable }
                if active & DaveLive.features[name]! != 0 { rates[name] = rate }
                else if rate != 1 { throw DaveLive.unavailable }
            }
            for (index, name) in names.enumerated() {
                if reply[15] & (1 << index) != 0 {
                    guard DaveLive.lockable.contains(name) else { throw DaveLive.unavailable }
                    locked.append(name)
                }
                if reply[16] & (1 << index) != 0 { readOnly.append(name) }
                let number = Float(bitPattern: reply[index + headerCount])
                guard number.isFinite else { throw DaveLive.unavailable }
                if reply[10] & (1 << index) != 0 { values[name] = number }
                else if number != 0 { throw DaveLive.unavailable }
            }
            let dive = region == 1, restaurant = region == 2
            guard region <= 3, region != 0 || (values.isEmpty && available & ~(DaveLive.sharedMask | actions) == 0),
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
                      count <= Float(maxWasabi) else { throw DaveLive.unavailable }
            } else if maxWasabi != 0 || available & wasabi != 0 { throw DaveLive.unavailable }
            if let stamina = values["stamina"], !(0...1).contains(stamina) { throw DaveLive.unavailable }
            if let battery = values["battery"], !(0...100).contains(battery) { throw DaveLive.unavailable }
            if let uses = values["itemCount"] {
                guard values["battery"] == nil, (1...99).contains(uses), uses.rounded() == uses
                else { throw DaveLive.unavailable }
            }
            // A supported tool must have exactly one live resource. Readings
            // can still be editable if the rule itself is unavailable.
            if available & DaveLive.features["infiniteItems"]! != 0,
               (values["battery"] ?? values["itemCount"] ?? 0) <= 0 { throw DaveLive.unavailable }
            for (name, toggle) in [("drones", "infiniteDrones"), ("traps", "infiniteTraps"),
                                   ("stamina", "infiniteStamina")] {
                let bit = DaveLive.features[toggle]!
                if let count = values[name] {
                    guard count >= 0, !DaveLive.integerFields.contains(name) || count.rounded() == count
                    else { throw DaveLive.unavailable }
                } else if available & bit != 0 { throw DaveLive.unavailable }
            }
            for (name, lower, limit) in [("gameSpeed", Float(0.1), Float(5)),
                                         ("damageMultiplier", Float(0.1), Float(100))] {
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
                let allowedLocks = request.extra.first ?? 0
                if !locked.isEmpty && !request.extra.isEmpty {
                    guard request.extra.count >= 3, saveToken == (UInt64(request.extra[1]) | UInt64(request.extra[2]) << 32)
                    else { throw DaveLive.unavailable }
                }
                guard accepted, bit == DaveLive.plan | requested,
                      request.extra.isEmpty || (reply[15] & ~allowedLocks == 0),
                      values["gameSpeed"].map({ $0 == request.value }) ?? true,
                      rates["moneyMultiplier"].map({ $0.bitPattern == request.first }) ?? true,
                      rates["itemMultiplier"].map({ $0.bitPattern == request.second }) ?? true
                else { throw DaveLive.unavailable }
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
            } else if accepted && bit & (DaveLive.run | DaveLive.stock) == 0 { throw DaveLive.unavailable }
        }
    }

    /// Owned items by store. A store that the game has not loaded is absent,
    /// and an item without an entry in a present store has a count of zero.
    struct ItemCounts {
        private(set) var stores = [String: [String: Int]]()

        init(_ reply: [UInt32]) throws {
            guard reply.count >= 4, reply[0] == UInt32(Packet.tag), reply[1] == DaveLive.counts,
                  reply[2] >> DaveLive.stores.count == 0, reply.count == 4 + 3 * Int(reply[3])
            else { throw DaveLive.unavailable }
            for (index, name) in DaveLive.stores.enumerated() where reply[2] & (1 << index) != 0 { stores[name] = [:] }
            for entry in stride(from: 4, to: reply.count, by: 3) {
                let index = Int(reply[entry])
                guard DaveLive.stores.indices.contains(index), reply[2] & (1 << index) != 0,
                      let id = Int32(exactly: reply[entry + 1]), id > 0,
                      let count = Int32(exactly: reply[entry + 2]), count > 0,
                      stores[DaveLive.stores[index]]?[String(id)] == nil
                else { throw DaveLive.unavailable }
                stores[DaveLive.stores[index]]?[String(id)] = Int(count)
            }
        }
    }

    static func packet(_ command: SelectedWorkerCommand, _ params: [String: Any], observed: Snapshot?) throws -> Packet {
        // A scene read already in the FIFO may have replaced the worker's
        // last snapshot by the time an edit from the old UI reaches us.
        // Reject it before creating a journal entry or sending any write.
        var params = params
        let farm = farmAction(command) != nil
        if command == .setValue || command == .setLock || command == .setItemCount || farm {
            guard let observed else { throw Self.unavailable }
            guard let raw = params.removeValue(forKey: "generation") as? NSNumber,
                  CFGetTypeID(raw) != CFBooleanGetTypeID(), let generation = UInt32(exactly: raw.doubleValue)
            else { throw WorkerFailure.invalid("Invalid Dave scene generation.") }
            // Farm availability belongs to the save and may outlast a scene's
            // numeric owner. Every save-owned action needs positive evidence.
            let needsSave = farm || command == .setLock || command == .setItemCount
            guard generation == observed.generation, farm || observed.region != 0,
                  !needsSave || observed.saveToken != 0 else {
                throw WorkerFailure("not_ready", "daveTheDiver.status.waiting")
            }
        }
        switch command {
        case .disableAll, .disconnect:
            if params.isEmpty { return Packet(action: Self.reset, enabled: command == .disableAll) }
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
        case .setItemCount:
            if params.count == 3, let store = (params["store"] as? String).flatMap({ Self.stores.firstIndex(of: $0) }),
               let id = Self.whole(params["item"], in: 1...Int(Int32.max)),
               let count = Self.whole(params["count"], in: 0...9999) {
                return Packet(action: Self.stock | UInt32(store), first: UInt32(id), second: UInt32(count))
            }
        case .waterCrops, .ripenCrops, .breedFish:
            if params.isEmpty, let action = farmAction(command) { return Packet(action: action) }
        default: break
        }
        throw WorkerFailure.invalid("Invalid live feature or value.")
    }

    private static func whole(_ raw: Any?, in range: ClosedRange<Int>) -> Int? {
        guard let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              let value = Int(exactly: number.doubleValue), range.contains(value) else { return nil }
        return value
    }
}

extension DaveLive.Packet {
    /// The packet that `reply` answers.
    init?(echo reply: [UInt32]) {
        guard reply.count > 5, reply[2] <= 1 else { return nil }
        self.init(action: reply[1], enabled: reply[2] == 1, value: Float(bitPattern: reply[3]),
                  first: reply[4], second: reply[5])
    }
}
