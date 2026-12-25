import CoreFoundation
import Foundation

/// Switches, rates, speed and numeric locks survive a worker restart within
/// one trainer launch. Starting a new trainer, even after a crash, must never
/// arm a previous session's plan.
struct DavePreferences: Equatable {
    static let defaultRates: [String: Float] = ["moneyMultiplier": 2, "itemMultiplier": 2]
    private(set) var switches: Set<String> = []
    private(set) var speed: Float = 1
    private(set) var rates = Self.defaultRates
    private(set) var locks: [String: Float] = [:]

    var payload: [String: Any] {
        ["desired": switches.sorted(), "desiredSpeed": speed, "desiredRates": rates, "desiredLocks": locks]
    }

    static func load(_ store: VersionedDocumentStore, trainer: String) throws -> Self {
        guard let saved = try store.load() else { return Self() }
        guard let names = saved.document["desired"] as? [String],
              Set(names).isSubset(of: DaveLive.toggles),
              let speed = number(saved.document["desiredSpeed"], in: speeds) else { throw BackendStorageError.malformed }
        var rates = defaultRates
        if saved.version >= 3 {
            guard let raw = saved.document["desiredRates"] as? [String: Any], Set(raw.keys) == Set(rates.keys)
            else { throw BackendStorageError.malformed }
            for (name, value) in raw {
                guard let rate = number(value, in: gains) else { throw BackendStorageError.malformed }
                rates[name] = rate
            }
        }
        var locks: [String: Float] = [:]
        if saved.version >= 4 {
            guard let raw = saved.document["desiredLocks"] as? [String: Any]
            else { throw BackendStorageError.malformed }
            for (field, value) in raw {
                guard let parsed = lockValue(value, field: field) else { throw BackendStorageError.malformed }
                locks[field] = parsed
            }
        }
        // Version 1 had no trainer owner. Do not run those settings on first
        // launch after the upgrade. Leave the old file untouched until an edit.
        if saved.version == 1 { return Self() }
        guard let previous = saved.document["trainer"] as? String, !previous.isEmpty
        else { throw BackendStorageError.malformed }
        guard previous == trainer else { return Self() }
        return Self(switches: Set(names), speed: speed, rates: rates, locks: locks)
    }

    func save(_ store: VersionedDocumentStore, trainer: String) throws {
        var document = payload
        document["trainer"] = trainer
        try store.save(document, requireSupportedVersion: true)
    }

    // The game speed and the gain rates are factors, and Float on the wire.
    private static let speeds: ClosedRange<Double> = 0.1...5
    private static let gains: ClosedRange<Double> = 1...100

    private static func number(_ raw: Any?, in range: ClosedRange<Double>) -> Float? {
        guard let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        let value = number.floatValue
        guard range.contains(number.doubleValue), (Float(range.lowerBound)...Float(range.upperBound)).contains(value)
        else { return nil }
        return value
    }

    private static func lockValue(_ raw: Any?, field: String) -> Float? {
        guard let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        let doubleValue = number.doubleValue
        let value = number.floatValue
        guard doubleValue.isFinite,
              !DaveLive.integerFields.contains(field) ||
              (doubleValue.rounded() == doubleValue && Double(value) == doubleValue),
              DaveLive.validLockValue(field, value) else { return nil }
        return value
    }

    func withLock(_ field: String, value: Float?) throws -> Self {
        guard DaveLive.lockable.contains(field) else { throw WorkerFailure.invalid("Invalid Dave lock field.") }
        var next = self
        if let value {
            guard DaveLive.validLockValue(field, value) else { throw WorkerFailure.invalid("Invalid Dave lock value.") }
            next.locks[field] = value
        } else {
            next.locks.removeValue(forKey: field)
        }
        return next
    }

    func updatingLockedValue(_ field: String, value: Float) -> Self? {
        guard locks[field] != nil, DaveLive.validLockValue(field, value) else { return nil }
        var next = self
        next.locks[field] = value
        return next
    }

    func setting(_ command: SelectedWorkerCommand, _ params: [String: Any]) throws -> Self? {
        var next = self
        switch command {
        case .disableAll:
            if params.isEmpty { return Self() }
        case .setFeature:
            if params.count == 2, let name = params["feature"] as? String, DaveLive.toggles.contains(name),
               let value = params["enabled"] as? NSNumber, CFGetTypeID(value) == CFBooleanGetTypeID() {
                if value.boolValue { next.switches.insert(name) } else { next.switches.remove(name) }
                return next
            }
        case .setGameSpeed:
            if params.count == 1, let newSpeed = Self.number(params["value"], in: Self.speeds) {
                next.speed = newSpeed
                return next
            }
        case .setMultiplier:
            if params.count == 2, let name = params["feature"] as? String, next.rates[name] != nil,
               let rate = Self.number(params["value"], in: Self.gains) {
                next.rates[name] = rate
                return next
            }
        default: return nil
        }
        throw WorkerFailure.invalid("Invalid Dave setting.")
    }
}
