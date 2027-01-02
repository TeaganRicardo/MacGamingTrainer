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
    static let criticalRate = Self(rawValue: 1 << 7)
    static let nativeStatEvents: Self = [.health,.stamina,.fable,.legion]
    static let ergoGain = Self(rawValue: 1 << 8)
    static let consumables = Self(rawValue: 1 << 9)
    static let pulseCells = Self(rawValue: 1 << 10)
    static let weightPenalty = Self(rawValue: 1 << 11)
    static let damage = Self(rawValue: 1 << 12)
    static let defense = Self(rawValue: 1 << 13)
    static let movement = Self(rawValue: 1 << 14)
    static let perfectGuard = Self(rawValue: 1 << 15)
    static let attackSpeed = Self(rawValue: 1 << 16)
    static let visualConcealment = Self(rawValue: 1 << 17)
    static let retainDeathErgo = Self(rawValue: 1 << 18)
    static let oneHitOrdinary = Self(rawValue: 1 << 19)
    static let lightDash = Self(rawValue: 1 << 20)
    static let preventEnvironmentalBuildup = Self(rawValue: 1 << 21)
    static let holdConsumableBuffs = Self(rawValue: 1 << 22)
    static let ordinaryStagger = Self(rawValue: 1 << 23)
    static let enemyAnimation = Self(rawValue: 1 << 24)
    static let selectedItem = Self(rawValue: 1 << 25) // bound explicit query/set only
    static let humanityIncrease = Self(rawValue: 1 << 26) // bound explicit positive native progression
    static let wheelGrant = Self(rawValue: 1 << 27) // bound existing ordinary stack only
    static let keepReinforcementMaterials = Self(rawValue: 1 << 28) // pure native eligible debit policy
    static let keepSpecialGrindstone = Self(rawValue: 1 << 29) // pure native eligible use policy
    static let dropRate100 = Self(rawValue: 1 << 30)
    static let flight = Self(rawValue: 1 << 31)
    static let nativeToggles: Self = [.nativeStatEvents,.durability,.invulnerability,.consumables,.pulseCells,.visualConcealment,.retainDeathErgo,.oneHitOrdinary,.lightDash,.preventEnvironmentalBuildup,.holdConsumableBuffs,.ordinaryStagger,.keepReinforcementMaterials,.keepSpecialGrindstone,.dropRate100,.flight]
    static let nativeIntent: Self = [.nativeToggles,.ergoGain,.damage,.defense,.movement,.perfectGuard,.attackSpeed,.enemyAnimation,.criticalRate]
    static let nativeEvents: Self = [.nativeIntent,.gameSpeed,.weightPenalty,.selectedItem,.humanityIncrease,.wheelGrant]
}

/// The multiplier remains in effect for the current character. Only an
/// explicit lock carries the policy across a native owner replacement.
struct LiesOfPMultiplier {
    let id: String
    let command: SelectedWorkerCommand
    let storageKey: String
    let capability: LiesOfPEventCapabilities
    let setting: WritableKeyPath<LiesOfPSettings, Double>
    let reading: WritableKeyPath<LiesOfPObservation, Double?>
    var bounds: ClosedRange<Double> {
        switch capability {
        case .ergoGain: 1...10
        case .enemyAnimation: 0.25...1
        default: LiesOfPSettings.speeds
        }
    }
    var errorKey: String {
        switch capability {
        case .ergoGain: "liesOfP.error.ergoGain"
        case .enemyAnimation: "liesOfP.error.enemyAnimationFactor"
        default: "liesOfP.error.factor"
        }
    }
    func accepts(_ factor: Double) -> Bool {
        bounds.contains(factor) && (factor * 100).rounded() / 100 == factor
    }
    func acceptsNative(_ factor: Float) -> Bool {
        // Ergo reports its native factor, while the other fields report the exact input grid.
        (Float(bounds.lowerBound)...Float(bounds.upperBound)).contains(factor)
            && (capability == .ergoGain || (factor * 100).rounded() / 100 == factor)
    }

    // Order is native Apply words 12–18. Storage, wire, receipt and UI share these identities.
    static let all: [Self] = [
        .init(id: "ergoGainMultiplier", command: .setErgoGain, storageKey: "ergoGain", capability: .ergoGain, setting: \.ergoGain, reading: \.ergoGainFactor),
        .init(id: "damageMultiplier", command: .setDamageMultiplier, storageKey: "damageFactor", capability: .damage, setting: \.damageFactor, reading: \.damageFactor),
        .init(id: "defenseMultiplier", command: .setDefenseMultiplier, storageKey: "defenseFactor", capability: .defense, setting: \.defenseFactor, reading: \.defenseFactor),
        .init(id: "movementSpeedMultiplier", command: .setMovementMultiplier, storageKey: "movementFactor", capability: .movement, setting: \.movementFactor, reading: \.movementFactor),
        .init(id: "perfectGuardMultiplier", command: .setPerfectGuardMultiplier, storageKey: "guardFactor", capability: .perfectGuard, setting: \.guardFactor, reading: \.guardFactor),
        .init(id: "attackSpeedMultiplier", command: .setAttackSpeedMultiplier, storageKey: "attackSpeedFactor", capability: .attackSpeed, setting: \.attackSpeedFactor, reading: \.attackSpeedFactor),
        .init(id: "enemyAnimationMultiplier", command: .setEnemyAnimationMultiplier, storageKey: "enemyAnimationFactor", capability: .enemyAnimation, setting: \.enemyAnimationFactor, reading: \.enemyAnimationFactor),
    ]
    static let mask = all.reduce(UInt32(0)) { $0 | $1.capability.rawValue }
}

struct LiesOfPSettings: Equatable {
    var factorLocks: LiesOfPEventCapabilities = []

    mutating func retireUnlockedFactors() {
        for factor in LiesOfPMultiplier.all where !factorLocks.contains(factor.capability) {
            self[keyPath: factor.setting] = 1
        }
    }

    var health = false // prevent HP loss without healing or suppressing hit reactions
    var invulnerability = false // distinct pre-reaction policy; never inferred from an old health setting
    var stamina = false
    var fable = false
    var legion = false
    var speed = 1.0
    var ergoGain = 1.0
    var damageFactor = 1.0
    var defenseFactor = 1.0
    var movementFactor = 1.0
    var guardFactor = 1.0
    var attackSpeedFactor = 1.0
    var enemyAnimationFactor = 1.0
    var criticalRate: Int? // nil restores native behavior, 0 suppresses critical hits
    var dropRate100 = false
    var flight = false
    var weightPenalty = false // stored preference only; explicit stateful command is separate
    var durability = false
    var consumables = false
    var pulseCells = false
    var visualConcealment = false
    var retainDeathErgo = false
    var oneHitOrdinary = false
    var lightDash = false
    var preventEnvironmentalBuildup = false
    var holdConsumableBuffs = false
    var ordinaryStagger = false
    var keepReinforcementMaterials = false
    var keepSpecialGrindstone = false
    static let attributeIDs = ["vitality", "vigor", "capacity", "motivity", "technique", "advance"]
    static let attributeRange = 0...100
    static let ergoRange = 0...999_999_999
    var boosts = Array(repeating: 0, count: attributeIDs.count)

    static let speeds = 0.25...3.0
    /// Every non-neutral Apply is scoped to the last confirmed player if present.
    var needsPlayerBinding: Bool {
        mask != 0 || !factorLocks.isEmpty || criticalRate != nil || speed != 1
            || LiesOfPMultiplier.all.contains { self[keyPath: $0.setting] != 1 }
    }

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
    let reading: KeyPath<LiesOfPObservation, LiesOfPVital?>?
    func currentReading(in observation: LiesOfPObservation) -> LiesOfPVital? {
        guard let reading else { return nil }
        return observation[keyPath:reading]
    }
    func canBeActive(in observation: LiesOfPObservation) -> Bool {
        guard observation.binding != nil && observation.state == .connected else { return false }
        if reading == nil { return true } // qualified bound policy, not proof an event occurred
        guard let observed=currentReading(in:observation) else { return false }
        return id != "durability" || observed.current>0
    }
    var eventCapability: LiesOfPEventCapabilities { .init(rawValue: bit) }

    /// An acknowledged saved policy without a current, supported player
    /// observation is not evidence of an inactive native effect.
    func observedActive(in observation: LiesOfPObservation) -> Bool? {
        if observation.state != .connected { return false }
        guard !observation.awaitingObservation, !observation.retiredByLifecycle,
              observation.binding != nil, observation.eventCapabilities.contains(eventCapability) else { return nil }
        return canBeActive(in: observation) && observation.activeMask & bit != 0
    }

    static let gauges: [Self] = [
        .init(id: "health", toggle: "keepHealth", bit: 1, setting: \.health, reading: \.health),
        .init(id: "stamina", toggle: "keepStamina", bit: 2, setting: \.stamina, reading: \.stamina),
        .init(id: "fable", toggle: "keepFable", bit: 4, setting: \.fable, reading: \.fable),
        .init(id: "legion", toggle: "keepLegion", bit: 8, setting: \.legion, reading: \.legion),
    ]
    static let all = gauges + [
        Self(id: "durability", toggle: "keepDurability", bit: 16, setting: \.durability, reading: \.durability),
        Self(id: "invulnerability", toggle: "preventDamage", bit: 32, setting: \.invulnerability, reading: \.health),
        Self(id: "consumables",toggle:"keepConsumables",bit:512,setting:\.consumables,reading:nil),
        Self(id: "pulseCells",toggle:"keepPulseCells",bit:1024,setting:\.pulseCells,reading:nil),
        Self(id: "visualConcealment",toggle:"visualConcealment",bit:1 << 17,setting:\.visualConcealment,reading:nil),
        Self(id: "retainDeathErgo",toggle:"retainDeathErgo",bit:1 << 18,setting:\.retainDeathErgo,reading:nil),
        Self(id: "oneHitOrdinary",toggle:"oneHitOrdinary",bit:1 << 19,setting:\.oneHitOrdinary,reading:nil),
        Self(id: "lightDash",toggle:"lightDash",bit:1 << 20,setting:\.lightDash,reading:nil),
        Self(id: "preventEnvironmentalBuildup",toggle:"preventEnvironmentalBuildup",bit:1 << 21,setting:\.preventEnvironmentalBuildup,reading:nil),
        Self(id: "holdConsumableBuffs",toggle:"holdConsumableBuffs",bit:1 << 22,setting:\.holdConsumableBuffs,reading:nil),
        Self(id: "ordinaryStagger",toggle:"ordinaryStagger",bit:1 << 23,setting:\.ordinaryStagger,reading:nil),
        Self(id: "keepReinforcementMaterials",toggle:"keepReinforcementMaterials",bit:1 << 28,setting:\.keepReinforcementMaterials,reading:nil),
        Self(id: "keepSpecialGrindstone",toggle:"keepSpecialGrindstone",bit:1 << 29,setting:\.keepSpecialGrindstone,reading:nil),
        Self(id: "dropRate100", toggle: "dropRate100", bit: LiesOfPEventCapabilities.dropRate100.rawValue, setting: \.dropRate100, reading: nil),
        Self(id: "flight", toggle: "flight", bit: LiesOfPEventCapabilities.flight.rawValue, setting: \.flight, reading: nil)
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
        admitted.factorLocks.formIntersection(capabilities)
        if !capabilities.contains(.gameSpeed) { admitted.speed = 1 }
        for factor in LiesOfPMultiplier.all where !capabilities.contains(factor.capability) {
            admitted[keyPath: factor.setting] = 1
        }
        admitted.weightPenalty = false // never route a stateful weight action through pure Apply
        if !capabilities.contains(.criticalRate) { admitted.criticalRate = nil }
        // Retain old attribute choices for round-trips without sending legacy buffs.
        admitted.boosts = Array(repeating: 0, count: boosts.count)
        return admitted
    }

    var fields: BackendFields {
        let attributes = Dictionary(uniqueKeysWithValues: zip(Self.attributeIDs, boosts.map { BackendValue.integer(Int64($0)) }))
        var values: BackendFields = ["speed": .init(number: speed), "weightPenalty": .bool(weightPenalty), "attributes": .object(attributes)]
        for factor in LiesOfPMultiplier.all { values[factor.storageKey] = .init(number: self[keyPath: factor.setting]) }
        if !factorLocks.isEmpty { values["factorLocks"] = .integer(Int64(factorLocks.rawValue)) }
        values["criticalRate"] = criticalRate.map { .integer(Int64($0)) } ?? .null
        for resource in LiesOfPResource.all { values[resource.id] = .bool(self[keyPath: resource.setting]) }
        return values
    }

    init?(fields: BackendFields) {
        // Old profiles/settings lack this separate choice; preserve all old
        // intent, but never reinterpret health-debit prevention as pre-reaction invulnerability.
        let optionalChoices=Set(["invulnerability","consumables","pulseCells","visualConcealment","retainDeathErgo","oneHitOrdinary","lightDash","preventEnvironmentalBuildup","holdConsumableBuffs","ordinaryStagger","keepReinforcementMaterials","keepSpecialGrindstone","dropRate100","flight"])
        let absent=optionalChoices.filter { fields[$0] == nil }
        let missingWeight = fields["weightPenalty"] == nil
        let absentFactors = LiesOfPMultiplier.all.filter { fields[$0.storageKey] == nil }
        let baseCount = LiesOfPResource.all.count + 10 - absent.count - absentFactors.count
        if let bits = fields["factorLocks"] {
            guard let raw = bits.liesOfPCount(in: 0...Int(LiesOfPMultiplier.mask)),
                  UInt32(raw) & ~LiesOfPMultiplier.mask == 0 else { return nil }
            factorLocks = .init(rawValue: UInt32(raw))
        }
        let expectedCount = baseCount + (fields["factorLocks"] == nil ? 0 : 1) - (missingWeight ? 1 : 0) + (fields["criticalRate"] == nil ? 0 : 1)
        if let stored = fields["criticalRate"], stored != .null {
            guard let percent = stored.liesOfPCount(in: 0...100) else { return nil }
            criticalRate = percent
        }
        guard fields.count == expectedCount,
              case .object(let attributes)? = fields["attributes"], attributes.count == Self.attributeIDs.count,
              let value = fields["speed"]?.number, Self.validSpeed(value) else { return nil }
        speed = value
        for factor in LiesOfPMultiplier.all {
            guard let stored = fields[factor.storageKey] else { continue }
            guard let value = stored.number, factor.accepts(value) else { return nil }
            self[keyPath: factor.setting] = value
        }
        if !missingWeight {
            guard case .bool(let chosen)? = fields["weightPenalty"] else { return nil };weightPenalty=chosen
        }
        for (index, id) in Self.attributeIDs.enumerated() {
            guard let amount = attributes[id]?.liesOfPCount(in: Self.attributeRange) else { return nil }
            boosts[index] = amount
        }
        for resource in LiesOfPResource.all {
            if absent.contains(resource.id) { continue }
            guard case .bool(let enabled)? = fields[resource.id] else { return nil }
            self[keyPath: resource.setting] = enabled
        }
    }
}

/// Selected-inventory results are one explicit capture, not continuous
/// observation or a player preference. Only a query issues an edit nonce.
struct LiesOfPSelectedItem: Equatable {
    let rule: Int
    let count: Int
    let cap: Int
    let stored: Int
    let nonce: String?
    let savePending: Bool

    // Exact stock-rule order in LiesOfPItemEventPolicy.h; actual current cap
    // can be smaller. The localization fixture verifies both order and caps.
    static let stockCaps = [3,3,3,3,3,5,5,5,5,5,1,1,1,1,3,3,3,30,3,3,3,3,5,5,5,3,3,3,3]
    static func validNonce(_ text: String) -> Bool {
        guard let value = UInt64(text), value != 0 else { return false }
        return text == String(value)
    }
    var isValid: Bool {
        (1...Self.stockCaps.count).contains(rule) && cap >= 1 && cap <= Self.stockCaps[rule-1]
        && count >= 1 && count <= cap && stored >= 0 && stored <= Int(Int32.max)
        && (savePending ? nonce == nil : nonce.map(Self.validNonce) == true)
    }
    func confirms(_ value: Int, after capture: Self) -> Bool {
        isValid && capture.isValid && capture.nonce != nil && savePending && nonce == nil
        && rule == capture.rule && cap == capture.cap && stored == capture.stored && count == value
    }
}

/// Both acquisitions require an explicit current capture and native proof.
/// No save or scene pointer belongs in these observations or durable settings.
struct LiesOfPHumanityCapture: Equatable {
    let points: Int
    let band: Int
    let nonce: String?
    let savePending: Bool
    static let maximum = 1800
    static let thresholds = [0,120,243,371,500,630,762,895,1284,1420] // exact supported PCInfo
    static func band(for points: Int) -> Int? {
        guard (0...maximum).contains(points) else { return nil }
        return thresholds.lastIndex(where: { $0 <= points }).map { $0 + 1 }
    }
    var isValid: Bool {
        Self.band(for: points) == band && (savePending ? nonce == nil : nonce.map(LiesOfPSelectedItem.validNonce) == true)
    }
    var remaining: Int { Self.maximum - points }
    func confirms(_ amount: Int, after capture: Self) -> Bool {
        isValid && capture.isValid && capture.nonce != nil && savePending && nonce == nil
        && amount >= 1 && amount <= capture.remaining && points == capture.points + amount
    }
}

struct LiesOfPWheelCapture: Equatable {
    let count: Int
    let cap: Int
    let stored: Int
    let nonce: String?
    let savePending: Bool
    var isValid: Bool {
        (1...30).contains(cap) && (1...cap).contains(count) && (0...Int(Int32.max)).contains(stored)
        && (savePending ? nonce == nil : nonce.map(LiesOfPSelectedItem.validNonce) == true)
    }
    var remaining: Int { cap - count }
    func confirms(_ amount: Int, after capture: Self) -> Bool {
        isValid && capture.isValid && capture.nonce != nil && savePending && nonce == nil
        && amount >= 1 && amount <= capture.remaining && count == capture.count + amount
        && cap == capture.cap && stored == capture.stored
    }
}

/// A positive amount staged in this Worker only; a current captured nonce
/// and exact owner are required again at the separately confirmed action.
struct LiesOfPAcquisitionDraft: Equatable {
    enum Kind: Equatable { case humanity, wheel }
    let kind: Kind
    let player: String
    let nonce: String
    let amount: Int
    func isCurrent(in observation: LiesOfPObservation) -> Bool {
        guard observation.state == .connected, observation.binding == player, amount >= 1 else { return false }
        switch kind {
        case .humanity:
            guard observation.eventCapabilities.contains(.humanityIncrease), let capture = observation.humanityCapture,
                  capture.isValid, capture.nonce == nonce else { return false }
            return amount <= capture.remaining
        case .wheel:
            guard observation.eventCapabilities.contains(.wheelGrant), let capture = observation.wheelCapture,
                  capture.isValid, capture.nonce == nonce else { return false }
            return amount <= capture.remaining
        }
    }
}

struct LiesOfPVital: Equatable {
    let current: Int
    let maximum: Int
}

/// One number of the current character with an absolute native edit. The raw
/// value is the metric word in LiesOfPWire.h, and the case name its control ID.
enum LiesOfPMetric: UInt32, CaseIterable {
    case health, stamina, fable, legion, durability, humanity, humanityLevel
    case maxHealth, maxStamina, maxFable, maxLegion, maxDurability
    case level, vitality, vigor, capacity, motivity, technique, advance

    static let maximumRange = 1...999_999

    var id: String { String(describing: self) }
    var isHumanity: Bool { self == .humanity || self == .humanityLevel }
    var isDurability: Bool { self == .durability || self == .maxDurability }

    /// The gauge behind a current value or a maximum.
    private func vital(in observation: LiesOfPObservation) -> LiesOfPVital? {
        switch self {
        case .health, .maxHealth: observation.health
        case .stamina, .maxStamina: observation.stamina
        case .fable, .maxFable: observation.fable
        case .legion, .maxLegion: observation.legion
        case .durability, .maxDurability: observation.durability
        default: nil
        }
    }

    var isMaximum: Bool {
        switch self {
        case .maxHealth, .maxStamina, .maxFable, .maxLegion, .maxDurability: true
        default: false
        }
    }

    private var attribute: Int? { LiesOfPSettings.attributeIDs.firstIndex(of: id) }
    var isProgression: Bool { self == .level || attribute != nil }

    func reading(in observation: LiesOfPObservation) -> Int? {
        switch self {
        case .humanity: return observation.humanity
        case .humanityLevel: return observation.humanityLevel
        case .level: return observation.level
        default:
            if let attribute { return observation.attributes?[attribute] }
            return isMaximum ? vital(in: observation)?.maximum : vital(in: observation)?.current
        }
    }

    /// An unrepresentable maximum is refused and rolled back natively.
    func confirms(_ value: Int, in observation: LiesOfPObservation) -> Bool {
        reading(in: observation) == value
    }

    /// Why a current reading cannot be edited.
    func issueKey(in observation: LiesOfPObservation) -> String? {
        if isHumanity { return observation.eventCapabilities.contains(.humanityIncrease) ? nil : "liesOfP.error.eventUnavailable" }
        if isProgression { return observation.progression == nil ? "liesOfP.error.progression" : nil }
        if isDurability && observation.weaponOwner == nil { return "liesOfP.error.notReady" }
        return isDurability && observation.durability?.current == 0 ? "liesOfP.error.weaponBroken" : nil
    }

    /// The values the game accepts now. Health and durability never reach zero.
    func range(in observation: LiesOfPObservation) -> ClosedRange<Int>? {
        guard issueKey(in: observation) == nil, reading(in: observation) != nil else { return nil }
        if isMaximum { return Self.maximumRange }
        if let attribute { return observation.progression?.attributes[attribute] }
        switch self {
        case .humanity: return 0...LiesOfPHumanityCapture.maximum
        case .humanityLevel: return 1...LiesOfPHumanityCapture.thresholds.count
        case .level: return observation.progression?.level
        default:
            let lowest = self == .health || self == .durability ? 1 : 0
            guard let highest = vital(in: observation)?.maximum, lowest <= highest else { return nil }
            return lowest...highest
        }
    }
}

/// What the level and the six attributes can be edited to. The game reports it
/// only while it would save such an edit.
struct LiesOfPProgression: Equatable {
    let level: ClosedRange<Int>
    let attributes: [ClosedRange<Int>]
}

/// A connected process can be at the main menu. Only native observations
/// with a current player supply a binding for the one-shot action.
enum LiesOfPPreparationState: String {
    case missing, stock, prepared, repair, conflict, newer
}

struct LiesOfPObservation {
    enum State: String {
        case unchecked, notInstalled, notRunning, launching, signatureRequired, incompatible, restartRequired, transportUnavailable, available, connected
    }

    var state: State
    var pid: Int32? = nil
    var awaitingObservation = false // verified lease, but no current gameplay binding
    var earlierRequestID: String? = nil // original durable reservation, never this refusal
    var preparation: LiesOfPPreparationState = .missing
    var canPrepare = false
    var canRestore = false
    /// The installed game when it is not the supported build.
    var unsupportedBuild: String? = nil
    var buildWarnings: [String] = []
    var eventCapabilities: LiesOfPEventCapabilities = []
    var intentCapabilities: LiesOfPEventCapabilities = []
    var policyCapabilities: LiesOfPEventCapabilities {
        state == .connected ? (binding == nil ? intentCapabilities : eventCapabilities) : []
    }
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
    var ergoGainFactor: Double? = nil
    var damageFactor: Double? = nil
    var defenseFactor: Double? = nil
    var movementFactor: Double? = nil
    var guardFactor: Double? = nil
    var attackSpeedFactor: Double? = nil
    var enemyAnimationFactor: Double? = nil
    var criticalRate: Int? = nil
    var weightArmed = false
    var weightPending = false
    var weightActive: Bool? = nil // actual affected row only; nil while not confirmed
    var durabilityOrdinaryVerified = false // current ordinary weapon-wear route verification
    var lightDashObserved: Bool? = nil // currently observed native light action, not the armed policy
    var factorLocks: LiesOfPEventCapabilities = []
    var ergoTarget: Int? = nil
    var supportsErgoLock = false
    var ergo: Int? = nil
    var attributes: [Int]? = nil
    var level: Int? = nil
    var progression: LiesOfPProgression? = nil
    var nextLevelErgo: Int? = nil
    var humanity: Int? = nil
    var humanityLevel: Int? = nil
    var hasWeapon = false
    var durability: LiesOfPVital? = nil
    var weaponOwner: String? = nil // opaque native item weak identity
    var selectedItem: LiesOfPSelectedItem? = nil // omitted after any ordinary native read
    var humanityCapture: LiesOfPHumanityCapture? = nil
    var wheelCapture: LiesOfPWheelCapture? = nil
    var activeAttributes: UInt32 = 0
    // Internal receipt provenance, never a Host/workbench field. Only the
    // first fresh native lease read after verified reset may set this.
    var freshDefaultLease = false

    // A later lifecycle hint does not undo a proven command. Its exact
    // terminal result still proves the business action, but is not a
    // current owner/frame and must not become a new public binding.
    var retiredByLifecycle = false

    var currentProjection: Self {
        guard retiredByLifecycle else { return self }
        return .init(state: .connected, pid: pid, awaitingObservation: true,
                     earlierRequestID: earlierRequestID, preparation: preparation,
                     canPrepare: canPrepare, canRestore: canRestore, buildWarnings: buildWarnings,
                     gameVersion: gameVersion, runtimeRevision: runtimeRevision)
    }
}

protocol LiesOfPTransporting: AnyObject {
    /// Passive discovery must not acquire a lease or submit a native command.
    func status(passive: Bool) throws -> LiesOfPObservation
    func launch() throws
    func prepare(restore: Bool) throws -> LiesOfPObservation
    func connect(until: ContinuousClock.Instant) throws -> LiesOfPObservation
    func apply(_ settings: LiesOfPSettings, requestID: String, preserveSpeed: Bool) throws -> LiesOfPObservation
    func setWeightPenalty(_ enabled: Bool, binding: String, requestID: String) throws -> LiesOfPObservation
    func disableAll(requestID: String) throws -> LiesOfPObservation
    func queryHumanity(binding: String, requestID: String) throws -> LiesOfPObservation
    func increaseHumanity(_ amount: Int, binding: String, nonce: String, requestID: String) throws -> LiesOfPObservation
    func queryWheel(binding: String, requestID: String) throws -> LiesOfPObservation
    func grantWheel(_ amount: Int, binding: String, nonce: String, requestID: String) throws -> LiesOfPObservation
    func querySelectedItem(binding: String, requestID: String) throws -> LiesOfPObservation
    func setSelectedItemCount(_ value: Int, binding: String, nonce: String, requestID: String) throws -> LiesOfPObservation
    func lockErgo(_ target: Int?, binding: String, requestID: String) throws -> LiesOfPObservation
    func setErgo(_ value: Int, binding: String, requestID: String) throws -> LiesOfPObservation
    func setMetric(_ metric: LiesOfPMetric, to value: Int, binding: String, weaponOwner: String?, requestID: String) throws -> LiesOfPObservation
    func makeLifecycleObserver(emit: @escaping (UUID, UInt64, BackendLifecycleSignal) -> Void) -> (any WorkerLifecycleObserver)?
    func disconnect(requestID: String) throws
    func close()
}
