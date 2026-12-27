import Foundation

#if canImport(Darwin)
/// One verified process lifetime and its one admitted mailbox. Observation
/// caching and the durable journal therefore have exactly the same owner.
final class LiesOfPReceiptChannel {
    let lifetime: ProcessLifetime
    private let mailbox: CommandMailbox
    private let journal: RuntimeRecoveryJournal
    private let version: String
    private var lastConfirmed: LiesOfPObservation?
    private var closed = false
    private(set) var balanceMayBeLocked = false
    private(set) var speedMayBeOwned = false
    private(set) var weightMayBeOwned = false

    private static let unavailable = WorkerFailure("not_ready", "liesOfP.error.notReady")
    private static let unknown = WorkerFailure("outcome_unknown", "host.backend.error.targetOutcomeUnknown")
    private static let restart = unknown.aboutEarlierAction

    init(lifetime: ProcessLifetime, mailbox: CommandMailbox, journal: RuntimeRecoveryJournal, version: String) {
        self.lifetime = lifetime
        self.mailbox = mailbox
        self.journal = journal
        self.version = version
    }

    var isUsable: Bool { !closed && !mailbox.tainted && !mailbox.receiptPending }

    /// No packet or fresh observation is implied by this call. A stale target
    /// cannot acquire the snapshot, even if the operating system reused its PID.
    func passive(for owner: ProcessLifetime, current: () throws -> Bool) throws -> LiesOfPObservation? {
        guard lifetime.same(owner), isUsable, try current() else {
            lastConfirmed = nil
            return nil
        }
        return lastConfirmed
    }

    func close() throws {
        closed = true
        lastConfirmed = nil
        try mailbox.close()
    }

    func exchange(_ operation: LiesOfPWire.Operation, settings: LiesOfPSettings = .init(),
                  value: Int = 0, binding: String? = nil, selectedNonce: String? = nil,
                  acquisitionNonce: String? = nil, confirmed: Bool = false, requestID: String? = nil,
                  timeout: TimeInterval = 2, current: () throws -> Bool) throws -> LiesOfPObservation {
        let admittedBinding = operation == .apply && settings.needsPlayerBinding ? lastConfirmed?.binding : binding
        if operation == .lockErgo {
            guard let current = lastConfirmed, current.supportsErgoLock, current.binding == binding,
                  let balance = current.ergo, value == 0 || balance + 1 == value else {
                throw WorkerFailure("stale_action", "liesOfP.error.changed")
            }
        }
        let capturedItem = lastConfirmed?.selectedItem
        let capturedHumanity = lastConfirmed?.humanityCapture
        let capturedWheel = lastConfirmed?.wheelCapture
        if operation == .queryHumanity || operation == .increaseHumanity || operation == .queryWheel || operation == .grantWheel {
            let humanity = operation == .queryHumanity || operation == .increaseHumanity
            guard lastConfirmed?.binding != nil, lastConfirmed?.binding == binding,
                  lastConfirmed?.eventCapabilities.contains(humanity ? .humanityIncrease : .wheelGrant) == true else {
                throw WorkerFailure("stale_action", "liesOfP.error.changed")
            }
            if operation == .increaseHumanity {
                guard let capturedHumanity, capturedHumanity.isValid, let nonce = capturedHumanity.nonce,
                      acquisitionNonce == nonce, confirmed, value >= 1, value <= capturedHumanity.remaining else {
                    throw WorkerFailure("stale_action", "liesOfP.error.acquisitionRefresh")
                }
            }
            if operation == .grantWheel {
                guard let capturedWheel, capturedWheel.isValid, let nonce = capturedWheel.nonce,
                      acquisitionNonce == nonce, confirmed, value >= 1, value <= capturedWheel.remaining else {
                    throw WorkerFailure("stale_action", "liesOfP.error.acquisitionRefresh")
                }
            }
        }
        if operation == .querySelectedItem || operation == .setSelectedItemCount {
            guard lastConfirmed?.binding != nil, lastConfirmed?.binding == binding,
                  lastConfirmed?.eventCapabilities.contains(.selectedItem) == true else {
                throw WorkerFailure("stale_action", "liesOfP.error.changed")
            }
            if operation == .setSelectedItemCount {
                guard let capturedItem, capturedItem.isValid, let nonce = capturedItem.nonce,
                      selectedNonce == nonce, (1...capturedItem.cap).contains(value) else {
                    throw WorkerFailure("stale_action", "liesOfP.error.selectedItemRefresh")
                }
            }
        }
        let packet = try LiesOfPWire.encode(operation, settings: settings, value: value, binding: admittedBinding,
                                              selectedNonce: selectedNonce, acquisitionNonce: acquisitionNonce, confirmed: confirmed)
        let reservation: RecoveryRequest?
        do {
            guard !closed, try current() else { throw WorkerFailure("target_changed", "liesOfP.error.changed") }
            if operation == .read || operation == .querySelectedItem || operation == .queryHumanity || operation == .queryWheel {
                do { try journal.requireClear(lifetime) } catch { throw Self.restart }
                reservation = nil
            } else {
                // begin checks and records under the same journal lock. A
                // competing reservation cannot pass a stale preliminary read.
                do { reservation = try journal.begin(lifetime, method: String(describing: operation), requestID: requestID) }
                catch is RecoveryFailure { throw Self.restart }
            }
        } catch {
            lastConfirmed = nil
            throw error
        }
        func complete() throws {
            if let reservation, try !journal.finish(reservation) { throw RecoveryFailure.lifetime }
        }
        func uncertain() -> WorkerFailure {
            lastConfirmed = nil
            mailbox.poison()
            return Self.unknown
        }

        let priorSpeedOwnership = speedMayBeOwned, priorWeightOwnership=weightMayBeOwned
        if operation == .weight && value==1 { weightMayBeOwned=true }
        if operation == .apply && settings.speed != 1 { speedMayBeOwned = true }
        if operation == .lockErgo && value > 0 { balanceMayBeLocked = true }
        let receipt: MailboxCommandReply
        do {
            receipt = try mailbox.execute(timeout: timeout, classifyError: { status, detail in
                switch status {
                case -41: return .refusal(WorkerFailure.invalid(detail))
                case -42: return .refusal(WorkerFailure("stale_action", "liesOfP.error.changed"))
                case -44: return .refusal(Self.unavailable) // native all-four preflight, no recover attempted
                case -45: return .refusal(WorkerFailure("not_ready", "liesOfP.error.eventUnavailable"))
                default: return .unknown(detail)
                }
            }, packet: { _ in packet })
        } catch {
            lastConfirmed = nil
            let refusal: WorkerFailure
            switch error {
            case let failure as WorkerFailure where !failure.outcomeUnknown: refusal = failure
            case MailboxFailure.notStarted, MailboxFailure.notSent, MailboxFailure.rejected,
                 MailboxFailure.invalidRequest: refusal = Self.unavailable
            case MailboxFailure.restartRequired, MailboxFailure.unacknowledged: refusal = Self.restart
            default:
                throw uncertain()
            }
            // This call proved it never evaluated the request, or gave an
            // acknowledged definite refusal. Only its own reservation may go.
            do { try complete() }
            catch { throw uncertain() }
            speedMayBeOwned = priorSpeedOwnership
            weightMayBeOwned=priorWeightOwnership
            throw refusal
        }

        do {
            let report = try JSONDecoder().decode(LiesOfPWire.Report.self, from: Data(receipt.text.utf8))
            let result = try report.observation(pid: lifetime.pid, version: version)
            if let admittedBinding, result.binding != admittedBinding { throw BackendStorageError.malformed }
            if operation == .apply || operation == .disableAll {
                let observed = LiesOfPResource.all.reduce(UInt32(0)) { bits, resource in
                    resource.canBeActive(in:result) ? bits | resource.bit : bits
                }
                let expected = result.binding == nil ? 0 : settings.mask & observed
                let expectsOwnedSpeed = result.binding != nil && settings.speed != 1
                let expectedGain: Double? = result.binding != nil && result.eventCapabilities.contains(.ergoGain)
                    ? Double(Float(settings.ergoGain)) : nil
                let expectedDamage: Double? = result.binding != nil && result.eventCapabilities.contains(.damage) ? Double(Float(settings.damageFactor)) : nil
                let expectedDefense: Double? = result.binding != nil && result.eventCapabilities.contains(.defense) ? Double(Float(settings.defenseFactor)) : nil
                let expectedMovement: Double? = result.binding != nil && result.eventCapabilities.contains(.movement) ? Double(Float(settings.movementFactor)) : nil
                let expectedGuard: Double? = result.binding != nil && result.eventCapabilities.contains(.perfectGuard) ? Double(Float(settings.guardFactor)) : nil
                let expectedAttackSpeed: Double? = result.binding != nil && result.eventCapabilities.contains(.attackSpeed) ? Double(Float(settings.attackSpeedFactor)) : nil
                let expectedEnemyAnimation: Double? = result.binding != nil && result.eventCapabilities.contains(.enemyAnimation) ? Double(Float(settings.enemyAnimationFactor)) : nil
                guard result.activeMask == expected, result.factorLocks == settings.factorLocks,
                      settings.mask & ~result.policyCapabilities.rawValue == 0,
                      settings.speed == 1 || result.eventCapabilities.contains(.gameSpeed),
                      result.speedOwned == expectsOwnedSpeed,
                      !expectsOwnedSpeed || result.speed == Double(Float(settings.speed)),
                      settings.ergoGain == 1 || result.policyCapabilities.contains(.ergoGain),
                      result.ergoGainFactor == expectedGain,
                      settings.damageFactor == 1 || result.policyCapabilities.contains(.damage),
                      settings.defenseFactor == 1 || result.policyCapabilities.contains(.defense),
                      result.damageFactor == expectedDamage, result.defenseFactor == expectedDefense,
                      settings.movementFactor == 1 || result.policyCapabilities.contains(.movement),
                      settings.guardFactor == 1 || result.policyCapabilities.contains(.perfectGuard),
                      settings.attackSpeedFactor == 1 || result.policyCapabilities.contains(.attackSpeed),
                      result.movementFactor == expectedMovement, result.guardFactor == expectedGuard, result.attackSpeedFactor == expectedAttackSpeed,
                      settings.criticalRate == nil || result.policyCapabilities.contains(.criticalRate),
                      result.criticalRate == (result.binding == nil ? nil : settings.criticalRate),
                      settings.enemyAnimationFactor == 1 || result.policyCapabilities.contains(.enemyAnimation), result.enemyAnimationFactor == expectedEnemyAnimation else {
                    throw BackendStorageError.malformed
                }
            }
            if operation == .querySelectedItem {
                guard let item = result.selectedItem, item.isValid, item.nonce != nil, !item.savePending else {
                    throw BackendStorageError.malformed
                }
            } else if operation == .setSelectedItemCount {
                guard let item = result.selectedItem, let capturedItem,
                      item.confirms(value, after: capturedItem) else { throw BackendStorageError.malformed }
            } else if result.selectedItem != nil {
                // A status, setting or other command cannot issue an edit nonce
                // or report an implicit inventory mutation.
                throw BackendStorageError.malformed
            }
            if operation == .queryHumanity {
                guard let sample = result.humanityCapture, sample.isValid, sample.nonce != nil, !sample.savePending else {
                    throw BackendStorageError.malformed
                }
            } else if operation == .increaseHumanity {
                guard let sample = result.humanityCapture, let capturedHumanity,
                      sample.confirms(value, after: capturedHumanity) else { throw BackendStorageError.malformed }
            } else if result.humanityCapture != nil { throw BackendStorageError.malformed }
            if operation == .queryWheel {
                guard let sample = result.wheelCapture, sample.isValid, sample.nonce != nil, !sample.savePending else {
                    throw BackendStorageError.malformed
                }
            } else if operation == .grantWheel {
                guard let sample = result.wheelCapture, let capturedWheel,
                      sample.confirms(value, after: capturedWheel) else { throw BackendStorageError.malformed }
            } else if result.wheelCapture != nil { throw BackendStorageError.malformed }
            if operation == .weight {
                guard value==1 ? (result.weightArmed && !result.weightPending && result.weightActive != nil) : (!result.weightArmed && result.weightActive != true) else { throw BackendStorageError.malformed }
            }
            if operation == .disableAll, result.weightArmed || result.weightActive == true { throw BackendStorageError.malformed }
            if operation == .lockErgo {
                guard result.supportsErgoLock, result.ergoTarget == (value == 0 ? nil : value - 1),
                      value == 0 || result.ergo == value - 1 else { throw BackendStorageError.malformed }
            }
            if operation == .disableAll, result.ergoTarget != nil { throw BackendStorageError.malformed }
            if operation == .ergo, lastConfirmed?.ergoTarget != nil, result.ergoTarget != value {
                throw BackendStorageError.malformed
            }
            if operation == .ergo, result.ergo != value { throw BackendStorageError.malformed }
            // A receipt that arrived from the former owner cannot authorize a
            // report for a replacement target.
            guard try current() else { throw RecoveryFailure.lifetime }
            try mailbox.acknowledge(receipt.ticket)
            try complete()
            lastConfirmed = result
            balanceMayBeLocked = result.ergoTarget != nil
            speedMayBeOwned = result.speedOwned
            weightMayBeOwned = result.weightArmed || result.weightPending || result.weightActive == true
            return result
        } catch {
            // The packet was evaluated. Decode, owner, ACK or journal failures
            // now leave the reservation unknown, never a pre-send refusal.
            throw uncertain()
        }
    }
}
#endif
