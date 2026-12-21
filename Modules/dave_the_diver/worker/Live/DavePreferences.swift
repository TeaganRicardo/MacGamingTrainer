import CoreFoundation
import Foundation

/// Switches survive a worker restart within one trainer launch. Starting a
/// new trainer, even after a crash, must never arm a previous session's plan.
struct DavePreferences: Equatable {
    private(set) var switches: Set<String> = []
    private(set) var speed: Float = 1

    var payload: [String: Any] { ["desired": switches.sorted(), "desiredSpeed": speed] }

    static func load(_ store: VersionedDocumentStore, trainer: String) throws -> Self {
        guard let saved = try store.load() else { return Self() }
        guard let names = saved.document["desired"] as? [String],
              Set(names).isSubset(of: DaveLive.toggles),
              let speed = rate(saved.document["desiredSpeed"]) else { throw BackendStorageError.malformed }
        // Version 1 had no trainer owner. Do not run those settings on first
        // launch after the upgrade. Leave the old file untouched until an edit.
        if saved.version == 1 { return Self() }
        guard let previous = saved.document["trainer"] as? String, !previous.isEmpty
        else { throw BackendStorageError.malformed }
        guard previous == trainer else { return Self() }
        return Self(switches: Set(names), speed: speed)
    }

    func save(_ store: VersionedDocumentStore, trainer: String) throws {
        var document = payload
        document["trainer"] = trainer
        try store.save(document, requireSupportedVersion: true)
    }

    private static func rate(_ raw: Any?) -> Float? {
        guard let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        let value = number.floatValue
        guard (0.1...5).contains(number.doubleValue), (Float(0.1)...Float(5)).contains(value) else { return nil }
        return value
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
            if params.count == 1, let newSpeed = Self.rate(params["value"]) {
                next.speed = newSpeed
                return next
            }
        default: return nil
        }
        throw WorkerFailure.invalid("Invalid Dave setting.")
    }
}
