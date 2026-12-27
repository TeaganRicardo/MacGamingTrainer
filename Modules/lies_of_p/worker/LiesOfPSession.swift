import Foundation

/// Flags are player preferences. No observed value, owner token or one-shot
/// command belongs in the settings Core keeps when replacing the Worker.
/// Runtime admission, not a preference or a feature list. A new production
/// observation starts with no persistent event effects until independently
/// validated native hooks can prove their exact lease/owner capability.
struct LiesOfPEventCapabilities: OptionSet {
    let rawValue: UInt32
    static let health = Self(rawValue: 1 << 0)
    static let stamina = Self(rawValue: 1 << 1)
    static let fable = Self(rawValue: 1 << 2)
    static let legion = Self(rawValue: 1 << 3)
    static let durability = Self(rawValue: 1 << 4)
    static let invulnerability = Self(rawValue: 1 << 5)
    static let gameSpeed = Self(rawValue: 1 << 6)
    static let legacyAttributes = Self(rawValue: 1 << 7)
    static let nativeStatEvents: Self = [.health,.stamina,.fable,.legion]
    static let nativeEvents: Self = [.nativeStatEvents,.gameSpeed]
    // Only the synthetic business/receipt fixture may simulate all these.
    // This does not declare that the legacy timed implementation is supported.
    static let allLegacy: Self = [.health, .stamina, .fable, .legion, .durability, .invulnerability, .gameSpeed, .legacyAttributes]
}

struct LiesOfPSettings: Equatable {
    var health = false // scoped HP debit interception, never auto-recover
    var invulnerability = false // never inferred from an old health setting
    var stamina = false
    var fable = false
    var legion = false
    var speed = 1.0
    var durability = false
    static let attributeIDs = ["vitality", "vigor", "capacity", "motivity", "technique", "advance"]
    static let attributeRange = 0...100
    static let ergoRange = 0...999_999_999
    var boosts = Array(repeating: 0, count: attributeIDs.count)

    static let speeds = 0.25...3.0
    var mask: UInt32 {
        LiesOfPResource.all.reduce(0) { self[keyPath: $1.setting] ? $0 | $1.bit : $0 }
    }
}

/// A single mapping ties each durable choice to its own native bit and reading.
struct LiesOfPResource {
    let id: String
    let toggle: String
    let bit: UInt32
    let setting: WritableKeyPath<LiesOfPSettings, Bool>
    let reading: KeyPath<LiesOfPObservation, LiesOfPVital?>
    var eventCapability: LiesOfPEventCapabilities { .init(rawValue: bit) }

    static let gauges: [Self] = [
        .init(id: "health", toggle: "keepHealth", bit: 1, setting: \.health, reading: \.health),
        .init(id: "stamina", toggle: "keepStamina", bit: 2, setting: \.stamina, reading: \.stamina),
        .init(id: "fable", toggle: "keepFable", bit: 4, setting: \.fable, reading: \.fable),
        .init(id: "legion", toggle: "keepLegion", bit: 8, setting: \.legion, reading: \.legion),
    ]
    static let all = gauges + [
        Self(id: "durability", toggle: "keepDurability", bit: 16, setting: \.durability, reading: \.durability),
        Self(id: "invulnerability", toggle: "preventDamage", bit: 32, setting: \.invulnerability, reading: \.health)
    ]
}

extension BackendValue {
    /// A field declared as a whole count also requires an integer wire token.
    func liesOfPCount(in range: ClosedRange<Int>) -> Int? {
        let count: Int?
        switch self {
        case .integer(let n): count = Int(exactly: n)
        case .unsigned(let n): count = Int(exactly: n)
        default: return nil
        }
        guard let count, range.contains(count) else { return nil }
        return count
    }
}

extension LiesOfPSettings {
    /// The workbench's one-point percentage step is encoded as a factor.
    static func validSpeed(_ speed: Double) -> Bool {
        speeds.contains(speed) && (speed * 100).rounded() / 100 == speed
    }

    /// Old stored preferences remain intact, but an unproved effect never
    /// goes to the live native apply command or pretends to be active.
    func nativeProjection(_ capabilities: LiesOfPEventCapabilities) -> Self {
        var admitted = self
        for resource in LiesOfPResource.all where !capabilities.contains(resource.eventCapability) {
            admitted[keyPath: resource.setting] = false
        }
        if !capabilities.contains(.gameSpeed) { admitted.speed = 1 }
        if !capabilities.contains(.legacyAttributes) { admitted.boosts = Array(repeating: 0, count: boosts.count) }
        return admitted
    }

    var fields: BackendFields {
        let attributes = Dictionary(uniqueKeysWithValues: zip(Self.attributeIDs, boosts.map { BackendValue.integer(Int64($0)) }))
        var values: BackendFields = ["speed": .init(number: speed), "attributes": .object(attributes)]
        for resource in LiesOfPResource.all { values[resource.id] = .bool(self[keyPath: resource.setting]) }
        return values
    }

    init?(fields: BackendFields) {
        // Old profiles/settings lack this separate choice; preserve all old
        // intent, but never reinterpret a health refill as damage prevention.
        let legacy = fields["invulnerability"] == nil
        guard fields.count == LiesOfPResource.all.count + 2 - (legacy ? 1 : 0),
              case .object(let attributes)? = fields["attributes"], attributes.count == Self.attributeIDs.count,
              let value = fields["speed"]?.number, Self.validSpeed(value) else { return nil }
        speed = value
        for (index, id) in Self.attributeIDs.enumerated() {
            guard let amount = attributes[id]?.liesOfPCount(in: Self.attributeRange) else { return nil }
            boosts[index] = amount
        }
        for resource in LiesOfPResource.all {
            if legacy && resource.id == "invulnerability" { continue }
            guard case .bool(let enabled)? = fields[resource.id] else { return nil }
            self[keyPath: resource.setting] = enabled
        }
    }
}

struct LiesOfPVital: Equatable {
    let current: Int
    let maximum: Int
}

/// A connected process can be at the main menu. Only native observations
/// with a current player supply a binding for the one-shot action.
enum LiesOfPPreparationState: String {
    case missing, stock, prepared, repair, conflict, newer
}

struct LiesOfPObservation {
    enum State: String {
        case unchecked, notInstalled, notRunning, launching, signatureRequired, incompatible, restartRequired, available, connected
    }

    var state: State
    var pid: Int32? = nil
    var preparation: LiesOfPPreparationState = .missing
    var canPrepare = false
    var canRestore = false
    var buildWarnings: [String] = []
    var eventCapabilities: LiesOfPEventCapabilities = []
    var binding: String? = nil
    var health: LiesOfPVital? = nil
    var stamina: LiesOfPVital? = nil
    var fable: LiesOfPVital? = nil
    var legion: LiesOfPVital? = nil
    var activeMask: UInt32 = 0
    var speed: Double? = nil
    var speedOwned = false // exact resident world coefficient ownership, not merely observed speed
    var gameVersion: String? = nil
    var runtimeRevision: String? = nil
    var ergo: Int? = nil
    var attributes: [Int]? = nil
    var level: Int? = nil
    var nextLevelErgo: Int? = nil
    var humanity: Int? = nil
    var humanityLevel: Int? = nil
    var hasWeapon = false
    var durability: LiesOfPVital? = nil
    var activeAttributes: UInt32 = 0
    // Internal receipt provenance, never a Host/workbench field. Only the
    // first fresh native lease read after verified reset may set this.
    var freshDefaultLease = false
}

protocol LiesOfPTransporting: AnyObject {
    /// Passive discovery must not acquire a lease or submit a native command.
    func status(passive: Bool) throws -> LiesOfPObservation
    func launch() throws
    func prepare(restore: Bool) throws -> LiesOfPObservation
    func connect(until: ContinuousClock.Instant) throws -> LiesOfPObservation
    func apply(_ settings: LiesOfPSettings, requestID: String) throws -> LiesOfPObservation
    func refill(binding: String, requestID: String) throws -> LiesOfPObservation
    func setErgo(_ value: Int, binding: String, requestID: String) throws -> LiesOfPObservation
    func makeLifecycleObserver(emit: @escaping (UUID, UInt64, BackendLifecycleSignal) -> Void) -> (any WorkerLifecycleObserver)?
    func disconnect(requestID: String) throws
    func close()
}
