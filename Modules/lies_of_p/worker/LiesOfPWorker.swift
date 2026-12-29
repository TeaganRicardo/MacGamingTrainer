import Foundation

typealias SelectedWorkerAdapter = LiesOfPWorker

final class LiesOfPWorker: WorkerAdapter {
    private let transport: any LiesOfPTransporting
    private let saves: WorkerSave<LiesOfPSaveCodec>
    private let profiles: LiesOfPProfiles
    private let diagnostics = WorkerDiagnosticsReport()
    private var observation = LiesOfPObservation(state: .unchecked)
    private var awaitingPlayer: String? // retain only identity, never stale readings
    private var settings = LiesOfPSettings()
    private var acquisitionDraft: LiesOfPAcquisitionDraft?
    private var errorState: WorkerErrorObservation?

    init(dataDirectory: URL) throws {
        transport = try LiesOfPTransport(dataDirectory: dataDirectory)
        saves = try WorkerSave(dataDirectory: dataDirectory, codec: LiesOfPSaveCodec())
        profiles = LiesOfPProfiles(dataDirectory: dataDirectory)
    }

    static func helper(_ mode: String) -> Int32 { mode == LiesOfPDirect.mode ? LiesOfPDirect.serve() : 64 }

    func configureSessionIdentity(_ identity: BackendProtocolExpectation) { diagnostics.configure(identity: identity) }
    func stateForError() -> WorkerErrorObservation? { errorState }
    func close() { acquisitionDraft = nil; transport.close(); saves.editor.close() }

    func response(_ request: WorkerInvocation) throws -> any WorkerResponse {
        errorState = nil
        if request.command.hasPrefix("core.save.") {
            acquisitionDraft = nil
            return try saves.service.managementReply(request.command, fields: request.params)
        }
        if request.command.hasPrefix("save_editor_") {
            acquisitionDraft = nil
            guard SelectedWorkerCommand(rawValue: request.command) != nil else {
                throw WorkerFailure.invalid("Unknown Save Editor command.")
            }
            return WorkerReply(try saves.dispatch(request.command, params: request.moduleParameters())).wireResponse
        }
        guard let command = SelectedWorkerCommand(rawValue: request.command) else {
            throw WorkerFailure.invalid("unknown command")
        }
        let params = request.params
        // No draft crosses a new active status/query, unrelated command,
        // connection, profile or scene. Passive status can preserve only the
        // exact still-current already captured owner, without a new read.
        switch command {
        case .queryHumanity, .stageHumanityIncrease, .increaseHumanity, .stageWheelGrant, .grantWheel, .passiveStatus: break
        default: acquisitionDraft = nil
        }
        switch command {
        case .listProfiles, .saveProfile, .loadProfile, .deleteProfile, .manageNewerProfile:
            return try profile(command, request: request)
        case .lockMultiplier, .lockErgo, .setFeature, .setGameSpeed, .setErgoGain, .setDamageMultiplier, .setDefenseMultiplier, .setMovementMultiplier, .setPerfectGuardMultiplier, .setAttackSpeedMultiplier, .setEnemyAnimationMultiplier, .setWeightPenalty, .setAttribute, .setCriticalRate, .setErgo, .querySelectedItem, .setSelectedItemCount, .queryHumanity, .stageHumanityIncrease, .increaseHumanity, .queryWheel, .stageWheelGrant, .grantWheel, .restoreSettings: break
        default:
            guard params.isEmpty else { throw WorkerFailure.invalid("unexpected parameters") }
        }

        var target: BackendTargetScope = observation.connected ? observation.scope : .independent
        var feedback: WorkbenchState.ShortcutFeedback?
        var notice: WorkbenchState.ReceiptNotice?
        switch command {
        case .diagnostics: return diagnose()
        case .status, .passiveStatus:
            let previous = observation.player ?? awaitingPlayer
            observation = try native { try transport.status(passive: command == .passiveStatus) }
            reconcileOwner(previous)
            target = observation.scope
        case .launch:
            guard !observation.connected else { throw WorkerFailure.invalid("already connected") }
            observation = try native {
                try transport.launch()
                return .init(state: .launching)
            }
        case .connect:
            let previous = observation.player ?? awaitingPlayer
            let deadline = request.replyDeadline(timeout: command.timeout)
            observation = try native(refreshConnectionRefusal: true) { try transport.connect(until: deadline) }
            reconcileOwner(previous)
            // A fresh verified mailbox installation resets resident defaults
            // after releasing the prior lease. Only that one-shot proof can
            // eliminate a redundant mutation; active bits alone miss dormant
            // settings. Reapply nondefault intent or any unproven lease.
            let alreadyDefault = observation.freshDefaultLease &&
                settings.nativeProjection(observation.policyCapabilities) == LiesOfPSettings()
                && observation.activeMask == 0 && observation.activeAttributes == 0 && !observation.speedOwned && (observation.ergoGainFactor == nil || observation.ergoGainFactor == 1)
                && (observation.speed == nil || observation.speed == 1)
                && (observation.damageFactor == nil || observation.damageFactor == 1)
                && (observation.defenseFactor == nil || observation.defenseFactor == 1)
                && (observation.movementFactor == nil || observation.movementFactor == 1)
                && (observation.guardFactor == nil || observation.guardFactor == 1)
                && (observation.attackSpeedFactor == nil || observation.attackSpeedFactor == 1)
                && (observation.enemyAnimationFactor == nil || observation.enemyAnimationFactor == 1)
                && observation.criticalRate == nil && !observation.weightArmed
            observation.freshDefaultLease = false
            if observation.connected && !observation.awaitingObservation && !alreadyDefault { try apply(settings, requestID: request.id, authorizeSpeed: true) }
            target = observation.scope
        case .prepare, .restore:
            guard !observation.connected else {
                throw WorkerFailure("game_running", "host.workbench.quitFirst")
            }
            // The transport independently verifies the stopped target and
            // matching installation proof. Never sign during launch or connect.
            observation = try native { try transport.prepare(restore: command == .restore) }
            target = observation.scope
        case .disconnect, .quit:
            awaitingPlayer = nil
            if command == .quit { settings = .init() }
            if observation.connected {
                observation = try native {
                    try transport.disconnect(requestID: request.id)
                    return .init(state: .available, pid: observation.pid)
                }
            } else {
                transport.close()
                target = .independent
                if observation.state == .restartRequired || observation.state == .transportUnavailable {
                    notice = .init(text: .init("liesOfP.error.localCleanupOnly"), tone: .warning)
                }
            }
        case .disconnectLocal, .disableAllLocal, .quitLocal:
            awaitingPlayer = nil
            // The Host selected an explicitly local action. Retire this
            // Worker/lease, never post native Disable All on an unsafe route.
            if command != .disconnectLocal { settings = .init() }
            let previous = observation
            transport.close()
            if previous.state == .restartRequired || previous.state == .transportUnavailable {
                observation = .init(state: previous.state, pid: previous.pid,
                                    earlierRequestID: previous.earlierRequestID)
            } else {
                observation = .init(state: .unchecked, pid: previous.pid)
            }
            target = .independent
            if command == .disableAllLocal { feedback = .unconfirmed }
            notice = .init(text: .init("liesOfP.error.localCleanupOnly"), tone: .warning)
        case .restoreSettings:
            guard !observation.connected, let restored = LiesOfPSettings(fields: params) else {
                throw WorkerFailure.invalid("invalid settings or live session")
            }
            try apply(restored, requestID: request.id)
        case .setFeature:
            guard params.count == 2, case .string(let id)? = params["feature"],
                  case .bool(let enabled)? = params["enabled"],
                  let resource = LiesOfPResource.all.first(where: { $0.id == id }) else {
                throw WorkerFailure.invalid("unknown feature or non-Boolean choice")
            }
            try requireIntent(resource.eventCapability)
            var next = settings
            next[keyPath: resource.setting] = enabled
            try apply(next, requestID: request.id)
            let eligible = resource.canBeActive(in: observation)
            if !observation.connected { feedback = enabled ? .deferred : .disabled }
            else if let active = resource.observedActive(in: observation) {
                if !enabled { feedback = active ? .unconfirmed : .disabled }
                else if active { feedback = .enabled }
                else { feedback = eligible ? .unconfirmed : .deferred }
            } else { feedback = .deferred }
        case .setGameSpeed:
            guard params.count == 1, let speed = params["speed"]?.number, LiesOfPSettings.validSpeed(speed) else {
                throw WorkerFailure("invalid_value", "liesOfP.error.speed")
            }
            try requireIntent(.gameSpeed)
            var next = settings
            next.speed = speed
            try apply(next, requestID: request.id, authorizeSpeed: true)
            if observation.speed == nil { feedback = .deferred }
        case .setErgoGain:
            guard params.count == 1, let factor=params["factor"]?.number,
                  LiesOfPSettings.validErgoGain(factor) else {
                throw WorkerFailure("invalid_value","liesOfP.error.ergoGain")
            }
            try requireIntent(.ergoGain)
            var next=settings
            next.ergoGain=factor
            try apply(next,requestID:request.id)
            if observation.ergoGainFactor == nil { feedback = .deferred }
        case .setDamageMultiplier, .setDefenseMultiplier:
            guard params.count == 1, let factor=params["factor"]?.number,
                  LiesOfPSettings.validSpeed(factor) else {
                throw WorkerFailure("invalid_value","liesOfP.error.factor")
            }
            let outgoing=command == .setDamageMultiplier
            try requireIntent(outgoing ? .damage : .defense)
            var next=settings
            if outgoing { next.damageFactor=factor } else { next.defenseFactor=factor }
            try apply(next,requestID:request.id)
            if (outgoing ? observation.damageFactor : observation.defenseFactor) == nil { feedback = .deferred }
        case .setMovementMultiplier, .setPerfectGuardMultiplier, .setAttackSpeedMultiplier:
            guard params.count == 1, let factor=params["factor"]?.number,
                  LiesOfPSettings.validSpeed(factor) else { throw WorkerFailure("invalid_value","liesOfP.error.factor") }
            var next=settings
            switch command {
            case .setMovementMultiplier: try requireIntent(.movement);next.movementFactor=factor
            case .setPerfectGuardMultiplier: try requireIntent(.perfectGuard);next.guardFactor=factor
            case .setAttackSpeedMultiplier: try requireIntent(.attackSpeed);next.attackSpeedFactor=factor
            default: throw WorkerFailure.invalid("unknown command")
            }
            try apply(next,requestID:request.id)
            let actual: Double? = switch command {
            case .setMovementMultiplier: observation.movementFactor
            case .setPerfectGuardMultiplier: observation.guardFactor
            default: observation.attackSpeedFactor
            }
            if actual == nil { feedback = .deferred }
        case .setCriticalRate:
            guard params.count == 1, let value = params["value"],
                  value == .null || value.liesOfPCount(in: 0...100) != nil else {
                throw WorkerFailure("invalid_value", "liesOfP.error.criticalRate")
            }
            try requireIntent(.criticalRate)
            var next = settings
            next.criticalRate = value.liesOfPCount(in: 0...100)
            try apply(next, requestID: request.id)
            if !observation.eventCapabilities.contains(.criticalRate) { feedback = .deferred }
        case .setEnemyAnimationMultiplier:
            guard params.count == 1, let factor = params["factor"]?.number,
                  LiesOfPSettings.validEnemyAnimationFactor(factor) else {
                throw WorkerFailure("invalid_value", "liesOfP.error.enemyAnimationFactor")
            }
            try requireIntent(.enemyAnimation)
            var next = settings
            next.enemyAnimationFactor = factor
            try apply(next, requestID: request.id)
            if observation.enemyAnimationFactor == nil { feedback = .deferred }
        case .setWeightPenalty:
            guard params.count==2, case .bool(let enabled)?=params["enabled"] else { throw WorkerFailure.invalid("invalid weight choice") }
            let player=try owner(params,available:observation.eventCapabilities.contains(.weightPenalty) || (!enabled && observation.weightArmed))
            observation=try native(recoverDefiniteRefusal:true) { try transport.setWeightPenalty(enabled,binding:player,requestID:request.id) }
            settings.weightPenalty=enabled
            if observation.weightPending { settings.weightPenalty=false;throw weightCleanupFailure() }
            feedback=enabled ? (observation.weightActive == true ? .enabled : .deferred) : .disabled
        case .setAttribute:
            guard params.count == 2, case .string(let id)? = params["attribute"],
                  LiesOfPSettings.attributeIDs.contains(id),
                  params["value"]?.liesOfPCount(in: LiesOfPSettings.attributeRange) != nil else {
                throw WorkerFailure("invalid_value", "liesOfP.error.attribute")
            }
            // A historical client receives a typed refusal for retired live buffs.
            throw WorkerFailure("not_ready", "liesOfP.error.eventUnavailable")
        case .lockMultiplier:
            guard params.count == 2, case .string(let id)? = params["metric"],
                  case .bool(let locked)? = params["locked"],
                  let factor = LiesOfPMultiplier.all.first(where: { $0.id == id }) else {
                throw WorkerFailure.invalid("Invalid multiplier lock")
            }
            try requireIntent(factor.capability)
            var next = settings
            if locked { next.factorLocks.insert(factor.capability) }
            else { next.factorLocks.remove(factor.capability) }
            if next != settings { try apply(next, requestID: request.id) }
            feedback = !locked ? .disabled : observation.player != nil &&
                observation.factorLocks.contains(factor.capability) ? .enabled : .deferred
        case .lockErgo:
            guard params.count == 2, case .bool(let locked)? = params["locked"] else {
                throw WorkerFailure.invalid("Invalid balance lock")
            }
            let player = try owner(params, available: observation.supportsErgoLock && observation.ergo != nil)
            let target = locked ? observation.ergo : nil
            if observation.ergoTarget != target {
                observation = try native(recoverDefiniteRefusal: true) {
                    try transport.lockErgo(target, binding: player, requestID: request.id)
                }
            }
            feedback = locked ? .enabled : .disabled
        case .setErgo:
            guard params.count == 2, let value = params["value"]?.liesOfPCount(in: LiesOfPSettings.ergoRange) else {
                throw WorkerFailure("invalid_value", "liesOfP.error.ergo")
            }
            let player = try owner(params, available: observation.ergo != nil)
            observation = try native(recoverDefiniteRefusal: true) { try transport.setErgo(value, binding: player, requestID: request.id) }
            feedback = .completed
        case .queryHumanity:
            let staged = acquisitionDraft
            acquisitionDraft = nil
            if let editNonce = params["editNonce"] {
                guard params.count == 3, let staged, staged.kind == .humanity, staged.isCurrent(in: observation),
                      editNonce == .string(staged.nonce), params["player"] == .string(staged.player),
                      params["amount"]?.liesOfPCount(in: 1...Int.max) == staged.amount else { throw acquisitionStale() }
                break
            }
            let proposed = params["amount"]
            guard params.count == (proposed == nil ? 1 : 2) else { throw WorkerFailure.invalid("unexpected Humanity query parameters") }
            try requireEvent(.humanityIncrease)
            let player = try owner(params,available:observation.eventCapabilities.contains(.humanityIncrease))
            observation = try native(recoverDefiniteRefusal:true) {
                let fresh=try transport.queryHumanity(binding:player,requestID:request.id)
                guard fresh.binding==player, fresh.eventCapabilities.contains(.humanityIncrease),
                      let sample=fresh.humanityCapture, sample.isValid, sample.nonce != nil, !sample.savePending else {
                    throw WorkerFailure("observation_unavailable", "host.backend.error.observationUnavailable")
                }
                return fresh
            }
            if let proposed, let sample = observation.humanityCapture, let nonce = sample.nonce {
                let maximum = sample.remaining
                guard maximum > 0, let amount = proposed.liesOfPCount(in: 1...maximum) else {
                    errorState = LiesOfPReceipt(state: observation.workbench(settings: settings), target: observation.scope).errorObservation
                    throw WorkerFailure("invalid_value", "liesOfP.error.acquisitionAmount", arguments: [String(maximum)])
                }
                acquisitionDraft = .init(kind: .humanity, player: player, nonce: nonce, amount: amount)
            }
        case .queryWheel:
            guard params.count == 1 else { throw WorkerFailure.invalid("unexpected Wheel query parameters") }
            try requireEvent(.wheelGrant)
            let player = try owner(params,available:observation.eventCapabilities.contains(.wheelGrant))
            observation = try native(recoverDefiniteRefusal:true) {
                let fresh=try transport.queryWheel(binding:player,requestID:request.id)
                guard fresh.binding==player, fresh.eventCapabilities.contains(.wheelGrant),
                      let sample=fresh.wheelCapture, sample.isValid, sample.nonce != nil, !sample.savePending else {
                    throw WorkerFailure("observation_unavailable", "host.backend.error.observationUnavailable")
                }
                return fresh
            }
        case .stageHumanityIncrease, .stageWheelGrant, .increaseHumanity, .grantWheel:
            let isHumanity = command == .stageHumanityIncrease || command == .increaseHumanity
            let stagesOnly = command == .stageHumanityIncrease || command == .stageWheelGrant
            let capability: LiesOfPEventCapabilities = isHumanity ? .humanityIncrease : .wheelGrant
            let nonceKey = isHumanity ? "humanityNonce" : "wheelNonce"
            guard params.count == (stagesOnly ? 3 : 4),
                  case .string(let nonce)? = params[nonceKey], LiesOfPSelectedItem.validNonce(nonce),
                  stagesOnly || params["confirmed"] == .bool(true) else {
                throw WorkerFailure.invalid("invalid acquisition binding or confirmation")
            }
            try requireEvent(capability)
            guard let player=observation.player, case .string(let suppliedPlayer)?=params["player"],
                  suppliedPlayer==player else { throw acquisitionStale() }
            let maximum: Int
            if isHumanity {
                guard let sample = observation.humanityCapture, sample.isValid, sample.nonce==nonce else { throw acquisitionStale() }
                maximum=sample.remaining
            } else {
                guard let sample = observation.wheelCapture, sample.isValid, sample.nonce==nonce else { throw acquisitionStale() }
                maximum=sample.remaining
            }
            guard maximum > 0, let amount=params[stagesOnly ? "value" : "amount"]?.liesOfPCount(in:1...maximum) else {
                throw WorkerFailure("invalid_value","liesOfP.error.acquisitionAmount",arguments:[String(maximum)])
            }
            let draft=LiesOfPAcquisitionDraft(kind:isHumanity ? .humanity : .wheel,player:player,nonce:nonce,amount:amount)
            if stagesOnly {
                acquisitionDraft=draft // explicit draft only, no native packet/profile change
            } else {
                guard acquisitionDraft==draft, draft.isCurrent(in:observation) else { throw acquisitionStale() }
                acquisitionDraft=nil // consume the staged action before dispatch, never replay a failure
                if isHumanity, let captured=observation.humanityCapture {
                    observation=try native(recoverDefiniteRefusal:true) {
                        let fresh=try transport.increaseHumanity(amount,binding:player,nonce:nonce,requestID:request.id)
                        guard fresh.binding==player, fresh.eventCapabilities.contains(capability),
                              let sample=fresh.humanityCapture, sample.confirms(amount,after:captured) else {
                            throw WorkerFailure("outcome_unknown", "host.backend.error.targetOutcomeUnknown").asCompletedUnconfirmed
                        }
                        return fresh
                    }
                    notice = .init(text:.init("liesOfP.feature.acquisition.humanityPending"),tone:.information)
                } else if !isHumanity, let captured=observation.wheelCapture {
                    observation=try native(recoverDefiniteRefusal:true) {
                        let fresh=try transport.grantWheel(amount,binding:player,nonce:nonce,requestID:request.id)
                        guard fresh.binding==player, fresh.eventCapabilities.contains(capability),
                              let sample=fresh.wheelCapture, sample.confirms(amount,after:captured) else {
                            throw WorkerFailure("outcome_unknown", "host.backend.error.targetOutcomeUnknown").asCompletedUnconfirmed
                        }
                        return fresh
                    }
                    notice = .init(text:.init("liesOfP.feature.selectedItem.savePending"),tone:.information)
                } else { throw acquisitionStale() }
            }
        case .querySelectedItem:
            guard params.count == 1 else { throw WorkerFailure.invalid("unexpected selected item query parameters") }
            try requireEvent(.selectedItem)
            let player = try owner(params, available: observation.eventCapabilities.contains(.selectedItem))
            observation = try native(recoverDefiniteRefusal: true) {
                let fresh = try transport.querySelectedItem(binding: player, requestID: request.id)
                guard fresh.binding == player, fresh.eventCapabilities.contains(.selectedItem),
                      let item = fresh.selectedItem, item.isValid, item.nonce != nil, !item.savePending else {
                    throw WorkerFailure("observation_unavailable", "host.backend.error.observationUnavailable")
                }
                return fresh
            }
            feedback = .completed
        case .setSelectedItemCount:
            guard params.count == 3, case .string(let nonce)? = params["selectedNonce"],
                  LiesOfPSelectedItem.validNonce(nonce) else { throw WorkerFailure.invalid("invalid selected item binding") }
            try requireEvent(.selectedItem)
            let player = try owner(params, available: observation.eventCapabilities.contains(.selectedItem))
            guard let captured = observation.selectedItem, captured.isValid, captured.nonce == nonce else {
                throw WorkerFailure("stale_action", "liesOfP.error.selectedItemRefresh")
            }
            guard let value = params["value"]?.liesOfPCount(in: 1...captured.cap) else {
                throw WorkerFailure("invalid_value", "liesOfP.error.selectedItemCount", arguments: [String(captured.cap)])
            }
            observation = try native(recoverDefiniteRefusal: true) {
                let fresh = try transport.setSelectedItemCount(value, binding: player, nonce: nonce, requestID: request.id)
                guard fresh.binding == player, fresh.eventCapabilities.contains(.selectedItem),
                      let item = fresh.selectedItem, item.confirms(value, after: captured) else {
                    throw WorkerFailure("outcome_unknown", "host.backend.error.targetOutcomeUnknown").asCompletedUnconfirmed
                }
                return fresh
            }
            notice = .init(text: .init("liesOfP.feature.selectedItem.savePending"), tone: .information)
        case .disableAll:
            settings = .init() // explicit safety intent survives refusal/lease close
            if observation.state == .restartRequired || observation.state == .transportUnavailable {
                transport.close()
                target = .independent
                feedback = .unconfirmed
                notice = .init(text: .init("liesOfP.error.localCleanupOnly"), tone: .warning)
                break
            }
            if observation.connected { observation=try native(recoverDefiniteRefusal:true) { try transport.disableAll(requestID:request.id) } }
            if observation.weightPending { throw weightCleanupFailure() }
            let released = observation.activeMask == 0 && observation.activeAttributes == 0 && !observation.speedOwned && (observation.ergoGainFactor == nil || observation.ergoGainFactor == 1)
            let neutral = [observation.damageFactor,observation.defenseFactor,observation.movementFactor,observation.guardFactor,observation.attackSpeedFactor,observation.enemyAnimationFactor].allSatisfy { $0 == nil || $0 == 1 }
            feedback = !observation.connected ? .deferred : released && neutral && observation.criticalRate == nil && !observation.weightArmed && observation.weightActive != true ? .disabled : .unconfirmed
        default: throw WorkerFailure.invalid("unknown command")
        }
        retireCompletedObservation()
        if acquisitionDraft?.isCurrent(in: observation) != true { acquisitionDraft = nil }
        var report = observation.workbench(settings: settings, acquisitionDraft: acquisitionDraft)
        report.notice = notice
        return LiesOfPReceipt(state: report, target: target, feedback: feedback)
    }

    func makeLifecycleObserver(emit: @escaping (UUID, UInt64, BackendLifecycleSignal) -> Void) -> (any WorkerLifecycleObserver)? {
        transport.makeLifecycleObserver(emit: emit)
    }

    // Command-specific validation and feedback have used the actual
    // terminal receipt. Only now replace its stale frame before storing or
    // projecting current gameplay state; the action is never replayed.
    private func retireCompletedObservation() {
        guard observation.retiredByLifecycle else { return }
        awaitingPlayer = observation.player ?? awaitingPlayer
        observation = observation.currentProjection
        acquisitionDraft = nil
    }

    // Missing readings are not evidence of a changed character. Keep only
    // its last identity until an actual fresh owner (or menu) is observed.
    private func reconcileOwner(_ previous: String?) {
        if observation.awaitingObservation {
            awaitingPlayer = previous
        } else {
            if previous != nil, previous != observation.player { settings.retireUnlockedFactors() }
            awaitingPlayer = nil
        }
    }

    private func owner(_ params: BackendFields, available: Bool) throws -> String {
        if observation.state == .restartRequired { throw earlierAction() }
        guard available, let player = observation.player else {
            throw WorkerFailure("not_ready", "liesOfP.error.notReady")
        }
        guard case .string(let binding)? = params["player"], binding.utf8.elementsEqual(player.utf8) else {
            throw WorkerFailure("stale_action", "liesOfP.error.changed")
        }
        return player
    }

    private func acquisitionStale() -> WorkerFailure {
        acquisitionDraft=nil
        observation.humanityCapture=nil;observation.wheelCapture=nil
        let failure=WorkerFailure("stale_action","liesOfP.error.acquisitionRefresh")
        errorState=LiesOfPReceipt(state:observation.workbench(settings:settings),target:observation.scope).errorObservation
        return failure
    }

    private func weightCleanupFailure() -> WorkerFailure {
        retireCompletedObservation()
        let failure=WorkerFailure("cleanup_pending","liesOfP.error.weightCleanupPending")
        var report=observation.workbench(settings:settings)
        report.notice = .init(text: .init(failure.presentation,arguments:failure.presentationArguments),tone:.warning)
        errorState=LiesOfPReceipt(state:report,target:observation.scope).errorObservation
        return failure
    }

    /// Detached controls record preferences; a connected lease must actually support them.
    private func requireIntent(_ capability: LiesOfPEventCapabilities) throws {
        if observation.connected { try requireEvent(capability) }
    }

    private func requireEvent(_ capability: LiesOfPEventCapabilities) throws {
        if observation.state == .restartRequired { throw earlierAction() }
        guard observation.policyCapabilities.contains(capability) else {
            throw WorkerFailure("not_ready", "liesOfP.error.eventUnavailable")
        }
    }

    private func apply(_ next: LiesOfPSettings, requestID: String, authorizeSpeed: Bool = false) throws {
        if observation.connected {
            var admitted = next.nativeProjection(observation.policyCapabilities)
            // Non-speed updates carry no coefficient intent. In
            // particular, a native clamp or externally changed coefficient
            // must not be replaced by an older desired setting.
            if !authorizeSpeed { admitted.speed = 1 }
            observation = try native(recoverDefiniteRefusal: true) {
                try transport.apply(admitted, requestID: requestID, preserveSpeed: !authorizeSpeed)
            }
        }
        settings = next
    }

    private func earlierAction() -> WorkerFailure {
        WorkerFailure("outcome_unknown", "host.status.restartRequired")
            .aboutEarlierAction(requestID: observation.earlierRequestID)
    }

    /// Only a definite business refusal may ask once for a fresh read.
    /// An unstarted or authenticated-unconfirmed result invalidates the
    /// binding and waits for another observation. Never retry the mutation.
    private func native(recoverDefiniteRefusal: Bool = false, refreshConnectionRefusal: Bool = false, _ work: () throws -> LiesOfPObservation) throws -> LiesOfPObservation {
        do { return try work() }
        catch {
            acquisitionDraft=nil
            let failure = (error as? WorkerFailure) ?? (error as? BackendTargetError)?.workerFailure
                ?? WorkerFailure("operation_failed", "liesOfP.error.connectionFailed", diagnostic: BackendDiagnostic.detail(for: error))
            let previous = observation
            var confirmed: LiesOfPObservation?
            var needsRestart = failure.outcomeUnknown && !failure.completedUnconfirmed
            var routeUnavailable = ["observation_unavailable", "restart_required"].contains(failure.code)
            func passiveFailureState() -> LiesOfPObservation? {
                guard let fresh = try? transport.status(passive: true),
                      previous.pid == nil || fresh.pid == previous.pid else { return nil }
                // A cached ordinary player reading cannot settle a failed
                // action. Only an invalidated lease, or explicit route state,
                // can be admitted without a fresh observation.
                if fresh.awaitingObservation || fresh.state == .restartRequired ||
                   fresh.state == .transportUnavailable ||
                   (refreshConnectionRefusal && fresh.state == .available) {
                    return fresh
                }
                return nil
            }
            if failure.code == "runtime_not_ready" || failure.completedUnconfirmed ||
                routeUnavailable || failure.outcomeUnknown {
                confirmed = passiveFailureState()
            } else if recoverDefiniteRefusal, previous.connected, let pid = previous.pid,
                      !failure.earlierAction, !failure.terminal,
                      ["stale_action", "invalid_request", "invalid_value", "not_ready"].contains(failure.code) {
                do {
                    let fresh = try transport.status(passive: false)
                    if fresh.pid == pid {
                        if fresh.connected || fresh.state == .restartRequired ||
                            fresh.state == .transportUnavailable { confirmed = fresh }
                    }
                } catch let readFailure as WorkerFailure {
                    // A new observation fault is not a second failed write.
                    // A proved no-start keeps its still-admitted lease.
                    needsRestart = readFailure.earlierAction && readFailure.outcomeUnknown
                    routeUnavailable = ["observation_unavailable", "restart_required"].contains(readFailure.code)
                    if readFailure.code == "runtime_not_ready" || readFailure.code == "not_ready" ||
                       routeUnavailable || needsRestart {
                        confirmed = passiveFailureState()
                    }
                } catch { /* No verified observation; retire this lease below. */ }
            }
            if refreshConnectionRefusal, !previous.connected, !failure.outcomeUnknown,
               !failure.earlierAction, !failure.terminal,
               ["attach_denied", "incompatible"].contains(failure.code) {
                do {
                    let fresh = try transport.status(passive: true)
                    if fresh.state == .signatureRequired || fresh.state == .incompatible ||
                        fresh.state == .restartRequired || fresh.state == .transportUnavailable { confirmed = fresh }
                } catch { /* Never manufacture a reason from a stale observation. */ }
            }
            if let confirmed {
                observation = confirmed
                // A recovery read can be the first sight of a changed
                // character. Apply the same ownership rule as status.
                if confirmed.connected { reconcileOwner(previous.player ?? awaitingPlayer) }
            } else {
                awaitingPlayer = nil
                transport.close()
                observation = .init(state: needsRestart ? .restartRequired : routeUnavailable ? .transportUnavailable : .unchecked,
                                    pid: previous.pid, earlierRequestID: previous.earlierRequestID)
            }
            var report = observation.workbench(settings: settings)
            report.notice = .init(text: .init(failure.presentation, arguments: failure.presentationArguments), tone: .warning)
            errorState = LiesOfPReceipt(state: report, target: previous.scope).errorObservation
            throw failure
        }
    }

    private func profile(_ command: SelectedWorkerCommand, request: WorkerInvocation) throws -> any WorkerResponse {
        let action: ProfileCommandAction = switch command {
        case .saveProfile: .save
        case .loadProfile: .load
        case .deleteProfile: .delete
        case .manageNewerProfile: .manageNewer
        default: .list
        }
        let (result, loaded) = try profiles.run(action, params: request.moduleParameters(), current: settings)
        guard let loaded else { return WorkerReply(result).wireResponse }
        let target: BackendTargetScope = observation.connected ? observation.scope : .independent
        let rows = try result["profiles"].map(BackendValue.init)
        let shortcuts = try result["shortcuts"].map(BackendValue.init)
        try apply(loaded, requestID: request.id, authorizeSpeed: true)
        retireCompletedObservation()
        return LiesOfPReceipt(state: observation.workbench(settings: settings), target: target,
                              profiles: rows, shortcuts: shortcuts)
    }

    private func diagnose() -> any WorkerResponse {
        let target = (try? transport.status(passive: true)) ?? .init(state: .unchecked)
        let usable = [.connected, .available, .notRunning].contains(target.state)
        var checks: [[String: Any]] = [
            ["id": "game", "name": "liesOfP.diagnostics.game", "ok": usable, "detail": target.detail.key]
        ]
        for (name, count) in [("profiles", try? profiles.count()), ("saves", try? saves.service.resolve().count)] {
            let key = "liesOfP.diagnostics." + name
            checks.append(["id": name, "name": key, "ok": count != nil,
                           "detail": count == nil ? "liesOfP.diagnostics.unreadable" : key + ".count",
                           "detailArguments": count.map { [String($0)] } ?? []])
        }
        var state: [String: Any] = ["runtime": target.state.rawValue, "preparation": target.preparation.rawValue, "buildWarnings": target.buildWarnings, "eventCapabilities": target.eventCapabilities.rawValue, "settings": settings.fields.mapValues(\.foundation), "durabilityOrdinaryVerified": target.durabilityOrdinaryVerified]
        // The last admitted native dodge may not be playing. Do not make
        // a selection or a missing observation into a positive readback.
        if let observed = target.lightDashObserved { state["lightDashObserved"] = observed }
        return WorkerReply(["diagnostics": diagnostics.make(checks: checks, state: state)], scope: target.scope).wireResponse
    }
}
