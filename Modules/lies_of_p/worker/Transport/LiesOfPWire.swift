import Foundation

/// Exact little-endian payload of LiesOfPWire.h. A character token is supplied
/// by the game. It is never a pointer and is unusable after a scene change.
enum LiesOfPWire {
    enum Operation: UInt32 { case read = 1, apply, ergo = 4, weight, disableAll, querySelectedItem, setSelectedItemCount, queryHumanity, increaseHumanity, queryWheel, grantWheel, lockErgo }
    static let maximumErgo = 999_999_999
    // Supported-build CalculateStat clamps the stamina stat (ELSecondStat 2)
    // to a fixed -100 debt floor, not a fraction of its maximum.
    static let minimumStamina = -100
    private static let preserveSpeedFlag: UInt32 = 1 // Apply word19, disjoint from multiplier-lock bits

    static func encode(_ operation: Operation, settings: LiesOfPSettings = .init(),
                       value: Int = 0, binding: String? = nil, selectedNonce: String? = nil,
                       acquisitionNonce: String? = nil, confirmed: Bool = false,
                       preserveSpeed: Bool = false) throws -> Data {
        let player = binding.flatMap { UInt64($0) } ?? 0
        let selected = operation == .setSelectedItemCount
        let acquisition = operation == .increaseHumanity || operation == .grantWheel
        let nonce = (selected ? selectedNonce : acquisitionNonce).flatMap { UInt64($0) } ?? 0
        let bound = operation == .lockErgo || operation == .ergo || operation == .weight || operation == .querySelectedItem || selected
            || operation == .queryHumanity || operation == .queryWheel || acquisition
        let admitsOptionalBinding = operation == .apply && settings.needsPlayerBinding
        guard (bound ? player != 0 && binding == String(player) :
               admitsOptionalBinding ? (binding == nil || (player != 0 && binding == String(player))) : binding == nil),
              (operation == .lockErgo ? (0...(maximumErgo + 1)).contains(value) : operation == .ergo ? (0...maximumErgo).contains(value) : operation == .weight ? (0...1).contains(value)
              : selected || operation == .grantWheel ? (1...30).contains(value)
              : operation == .increaseHumanity ? (1...LiesOfPHumanityCapture.maximum).contains(value) : value == 0),
              selected ? (nonce != 0 && selectedNonce == String(nonce)) : selectedNonce == nil,
              acquisition ? (nonce != 0 && acquisitionNonce == String(nonce) && confirmed) : acquisitionNonce == nil && !confirmed,
              operation == .apply || settings == LiesOfPSettings(), !settings.weightPenalty,
              !preserveSpeed || (operation == .apply && settings.speed == 1),
              settings.criticalRate.map({ (0...100).contains($0) }) ?? true,
              settings.boosts.count == 6, settings.boosts.allSatisfy({ (0...100).contains($0) }),
              LiesOfPSettings.validSpeed(settings.speed), LiesOfPSettings.validErgoGain(settings.ergoGain), LiesOfPSettings.validSpeed(settings.damageFactor), LiesOfPSettings.validSpeed(settings.defenseFactor), LiesOfPSettings.validSpeed(settings.movementFactor), LiesOfPSettings.validSpeed(settings.guardFactor), LiesOfPSettings.validSpeed(settings.attackSpeedFactor), LiesOfPSettings.validEnemyAnimationFactor(settings.enemyAnimationFactor) else {
            throw WorkerFailure.invalid("Invalid game operation or stale character.")
        }
        // Word 3 is operation-specific. Apply encodes native as 0, percentages as 1...101.
        let operand = operation == .apply ? (settings.criticalRate.map { $0 + 1 } ?? 0) : value
        var words: [UInt32] = [operation.rawValue, settings.mask, Float(settings.speed).bitPattern,
                               UInt32(operand), UInt32(truncatingIfNeeded: player), UInt32(player >> 32)]
        words += settings.boosts.map { UInt32($0) }
        words += [Float(settings.ergoGain).bitPattern,Float(settings.damageFactor).bitPattern,Float(settings.defenseFactor).bitPattern,Float(settings.movementFactor).bitPattern,Float(settings.guardFactor).bitPattern,Float(settings.attackSpeedFactor).bitPattern,Float(settings.enemyAnimationFactor).bitPattern,operation == .apply ? settings.factorLocks.rawValue | (preserveSpeed ? preserveSpeedFlag : 0) : confirmed ? 1 : 0,UInt32(truncatingIfNeeded: nonce),UInt32(nonce >> 32)]
        return words.map(\.littleEndian).withUnsafeBytes { Data($0) }
    }

    struct Report: Decodable {
        let binding: String
        let vitals: [[Int32]]
        let valid: UInt32
        let active: UInt32
        let capabilities: UInt32
        let intentCapabilities: UInt32
        let dilation: UInt32
        let speedOwned: Bool
        let ergoGain: UInt32
        let damageFactor: UInt32
        let defenseFactor: UInt32
        let movementFactor: UInt32
        let guardFactor: UInt32
        let attackSpeedFactor: UInt32
        let enemyAnimationFactor: UInt32
        let criticalRate: Int32?
        let weightArmed: Bool
        let weightPending: Bool
        let weightActive: Bool?
        let durabilityOrdinaryVerified: Bool
        let lightDashObserved: Bool?
        let factorLocks: UInt32?
        let ergoTarget: Int32?
        let ergo: Int32?
        let attributes: [Int32]?
        let activeAttributes: UInt32
        let level: Int32?
        let nextLevel: Int32?
        let humanity: Int32?
        let humanityLevel: Int32?
        let weapon: Bool
        let sharpness: Int32?
        let maxSharpness: Int32?
        let selectedRule: Int32?
        let selectedCount: Int32?
        let selectedCap: Int32?
        let selectedStored: Int32?
        let selectedNonce: String?
        let selectedSavePending: Bool?
        let acqHumanityPoints: Int32?
        let acqHumanityBand: Int32?
        let acqHumanityNonce: String?
        let acqHumanitySavePending: Bool?
        let wheelCount: Int32?
        let wheelCap: Int32?
        let wheelStored: Int32?
        let wheelNonce: String?
        let wheelSavePending: Bool?

        func observation(pid: Int32, version: String) throws -> LiesOfPObservation {
            let speed = Float(bitPattern: dilation)
            let gain = Float(bitPattern: ergoGain)
            let damage = Float(bitPattern: damageFactor), defense = Float(bitPattern: defenseFactor)
            let movement = Float(bitPattern: movementFactor), guardValue = Float(bitPattern: guardFactor), attackSpeed = Float(bitPattern: attackSpeedFactor)
            let enemyAnimation = Float(bitPattern: enemyAnimationFactor)
            let token = UInt64(binding)
            func validFactor(_ bits: UInt32, _ factor: Float, _ capability: LiesOfPEventCapabilities) -> Bool {
                (bits != 0) == (token != 0 && capabilities & capability.rawValue != 0) &&
                (bits == 0 || (factor.isFinite && factor >= 0.25 && factor <= 3 && (factor * 100).rounded() / 100 == factor))
            }
            guard let token, String(token) == binding,
                  valid <= 15,
                  capabilities & ~LiesOfPEventCapabilities.nativeEvents.rawValue == 0,
                  intentCapabilities & ~LiesOfPEventCapabilities.nativeIntent.rawValue == 0,
                  capabilities & LiesOfPEventCapabilities.nativeIntent.rawValue & ~intentCapabilities == 0,
                  token != 0 || capabilities == 0,
                  !weightArmed || (token != 0 && capabilities & LiesOfPEventCapabilities.weightPenalty.rawValue != 0 && !weightPending),
                  !weightPending || (!weightArmed && weightActive == nil && capabilities & LiesOfPEventCapabilities.weightPenalty.rawValue == 0),
                  weightActive == nil || (token != 0 && capabilities & LiesOfPEventCapabilities.weightPenalty.rawValue != 0),
                  weightActive != true || weightArmed,
                  weightArmed || capabilities & LiesOfPEventCapabilities.weightPenalty.rawValue == 0 || weightActive == false,
                  !durabilityOrdinaryVerified || (token != 0 && capabilities & LiesOfPEventCapabilities.durability.rawValue != 0),
                  (lightDashObserved != nil) == (token != 0 && capabilities & LiesOfPEventCapabilities.lightDash.rawValue != 0),
                  lightDashObserved != true || active & LiesOfPEventCapabilities.lightDash.rawValue != 0,
                  active & ~LiesOfPEventCapabilities.nativeToggles.rawValue == 0, active & ~capabilities == 0, active & 15 & ~valid == 0,
                  active & LiesOfPEventCapabilities.invulnerability.rawValue == 0 || valid & 1 != 0,
                  active & 16 == 0 || (weapon && (sharpness ?? 0)>0), activeAttributes == 0,
                  (token == 0) == (valid == 0), token == 0 || valid & 1 != 0,
                  token != 0 || (active == 0 && ergo == nil && attributes == nil && level == nil && !weapon),
                  vitals.count == 4, vitals.allSatisfy({ $0.count == 2 }),
                  attributes.map({ $0.count == 6 }) ?? (activeAttributes == 0),
                  ergo.map({ (0...maximumErgo).contains(Int($0)) }) ?? true,
                  dilation == 0 || (speed.isFinite && speed > 0),
                  !speedOwned || (token != 0 && dilation != 0 &&
                                  capabilities & LiesOfPEventCapabilities.gameSpeed.rawValue != 0),
                  (ergoGain != 0) == (token != 0 && capabilities & LiesOfPEventCapabilities.ergoGain.rawValue != 0),
                  ergoGain == 0 || (gain.isFinite && gain >= 1 && gain <= 10),
                  validFactor(damageFactor,damage,.damage),validFactor(defenseFactor,defense,.defense),
                  validFactor(movementFactor,movement,.movement),validFactor(guardFactor,guardValue,.perfectGuard),validFactor(attackSpeedFactor,attackSpeed,.attackSpeed),
                  (criticalRate != nil) == (token != 0 && capabilities & LiesOfPEventCapabilities.criticalRate.rawValue != 0),
                  criticalRate.map({ (-1...100).contains($0) }) ?? true,
                  validFactor(enemyAnimationFactor,enemyAnimation,.enemyAnimation),enemyAnimationFactor==0 || enemyAnimation<=1 else {
                throw BackendStorageError.malformed
            }
            func gauge(_ index: Int) throws -> LiesOfPVital? {
                guard valid & (1 << index) != 0 else { return nil }
                let current = Int(vitals[index][0]), maximum = Int(vitals[index][1])
                let minimum = index == 0 ? 1 : index == 1 ? minimumStamina : 0
                guard current >= minimum, maximum > 0, current <= maximum else {
                    throw BackendStorageError.malformed
                }
                return .init(current: current, maximum: maximum)
            }
            var result = LiesOfPObservation(state: .connected, pid: pid)
            result.gameVersion = version
            result.runtimeRevision = WorkerConfiguration.backendVersion
            result.binding = token == 0 ? nil : binding
            result.health = try gauge(0)
            result.stamina = try gauge(1)
            result.fable = try gauge(2)
            result.legion = try gauge(3)
            result.eventCapabilities = .init(rawValue: capabilities)
            result.intentCapabilities = .init(rawValue: intentCapabilities)
            result.activeMask = active
            result.activeAttributes = activeAttributes
            result.speed = dilation == 0 ? nil : Double(speed)
            result.speedOwned = speedOwned
            result.ergoGainFactor = ergoGain == 0 ? nil : Double(gain)
            result.damageFactor = damageFactor == 0 ? nil : Double(damage)
            result.defenseFactor = defenseFactor == 0 ? nil : Double(defense)
            result.movementFactor = movementFactor == 0 ? nil : Double(movement)
            result.guardFactor = guardFactor == 0 ? nil : Double(guardValue)
            result.attackSpeedFactor = attackSpeedFactor == 0 ? nil : Double(attackSpeed)
            result.criticalRate = criticalRate.flatMap { $0 < 0 ? nil : Int($0) }
            result.enemyAnimationFactor = enemyAnimationFactor == 0 ? nil : Double(enemyAnimation)
            result.weightArmed=weightArmed;result.weightPending=weightPending;result.weightActive=weightActive
            result.durabilityOrdinaryVerified=durabilityOrdinaryVerified;result.lightDashObserved=lightDashObserved
            let locks = factorLocks ?? 0
            guard locks & ~LiesOfPMultiplier.mask == 0 else { throw BackendStorageError.malformed }
            result.factorLocks = .init(rawValue: locks)
            if let target = ergoTarget {
                guard token != 0, ergo != nil, (-1...Int32(LiesOfPWire.maximumErgo)).contains(target) else {
                    throw BackendStorageError.malformed
                }
                result.supportsErgoLock = true
                result.ergoTarget = target < 0 ? nil : Int(target)
            }
            result.ergo = ergo.map(Int.init)
            result.level = level.map(Int.init)
            result.nextLevelErgo = nextLevel.map(Int.init)
            result.humanity = humanity.map(Int.init)
            result.humanityLevel = humanityLevel.map(Int.init)
            result.attributes = attributes?.map(Int.init)
            result.hasWeapon = weapon
            if selectedRule != nil || selectedCount != nil || selectedCap != nil || selectedStored != nil ||
               selectedNonce != nil || selectedSavePending != nil {
                guard token != 0, result.eventCapabilities.contains(.selectedItem),
                      let selectedRule, let selectedCount, let selectedCap, let selectedStored, let selectedSavePending else {
                    throw BackendStorageError.malformed
                }
                let item = LiesOfPSelectedItem(rule: Int(selectedRule), count: Int(selectedCount), cap: Int(selectedCap),
                                               stored: Int(selectedStored), nonce: selectedNonce, savePending: selectedSavePending)
                guard item.isValid else { throw BackendStorageError.malformed }
                result.selectedItem = item
            }
            if acqHumanityPoints != nil || acqHumanityBand != nil || acqHumanityNonce != nil || acqHumanitySavePending != nil {
                guard token != 0, result.selectedItem == nil, result.eventCapabilities.contains(.humanityIncrease),
                      let acqHumanityPoints, let acqHumanityBand, let acqHumanitySavePending else { throw BackendStorageError.malformed }
                let capture = LiesOfPHumanityCapture(points:Int(acqHumanityPoints),band:Int(acqHumanityBand),
                                                     nonce:acqHumanityNonce,savePending:acqHumanitySavePending)
                guard capture.isValid, result.humanity == nil || result.humanity == capture.points,
                      result.humanityLevel == nil || result.humanityLevel == capture.band else { throw BackendStorageError.malformed }
                result.humanityCapture = capture
            }
            if wheelCount != nil || wheelCap != nil || wheelStored != nil || wheelNonce != nil || wheelSavePending != nil {
                guard token != 0, result.selectedItem == nil, result.humanityCapture == nil, result.eventCapabilities.contains(.wheelGrant),
                      let wheelCount, let wheelCap, let wheelStored, let wheelSavePending else { throw BackendStorageError.malformed }
                let capture = LiesOfPWheelCapture(count:Int(wheelCount),cap:Int(wheelCap),stored:Int(wheelStored),
                                                  nonce:wheelNonce,savePending:wheelSavePending)
                guard capture.isValid else { throw BackendStorageError.malformed }
                result.wheelCapture = capture
            }
            if weapon {
                guard let sharpness, let maxSharpness, sharpness >= 0, maxSharpness > 0, sharpness <= maxSharpness else {
                    throw BackendStorageError.malformed
                }
                result.durability = .init(current: Int(sharpness), maximum: Int(maxSharpness))
            }
            return result
        }
    }
}
