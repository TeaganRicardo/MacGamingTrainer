import Foundation

typealias SelectedWorkerAdapter = HadesWorker

/// One Swift worker, one selected process and at most one Direct lease.
final class HadesWorker: WorkerAdapter {
    private let saves: WorkerSave<HadesSaveResources>
    private let declaredWorkbench: Bool
    private let catalog: HadesCatalog
    private let packTraits: HadesPackTraitCatalog?
    private let packChoices: (rewards: [String: [HadesCatalog.Row]], chamberObjects: [HadesCatalog.Row])?
    private let profiles: ProfileStore
    private let preferenceStore: VersionedDocumentStore
    private let recovery: RuntimeRecoveryJournal
    private let diagnosticReport = WorkerDiagnosticsReport()
    private let presence: HadesPresence
    private let lockRecovery = HadesLockRecovery()
    private var session: HadesWorkerSession?
    private var last = HadesPresence.Observation()
    private var metricAuthority = MetricPreEntryAuthority<String, String>()
    private var committedShortcuts: Any?
    private struct TraitSelection {
        let hero: String
        let name: String
        let instance: String
    }
    private var traitSelection: TraitSelection?
    private var supersededReceipt: Data?
    private var loadedPreferences: HadesPreferences.Fields?
    private var preferences: HadesPreferences.Fields { loadedPreferences ?? HadesPreferences.defaults }
    private var desiredSpeed: Double { (preferences["gameSpeed"] as! NSNumber).doubleValue }

    init(dataDirectory: URL) throws {
        let module = WorkerConfiguration.manifestURL.deletingLastPathComponent()
        let manifest = try BackendFiles.moduleManifest(at: WorkerConfiguration.manifestURL)
        declaredWorkbench = manifest["packSchemaVersion"] != nil &&
            (manifest["capabilities"] as? [String: Any])?["workbench"] is String
        catalog = try HadesCatalog(directory: module.appendingPathComponent("data"))
        packTraits = declaredWorkbench ? try catalog.packTraits(in: module) : nil
        packChoices = declaredWorkbench ? try catalog.packChoices() : nil
        saves = try WorkerSave(dataDirectory: dataDirectory, codec: HadesSaveResources(catalog: catalog),
                               provider: HadesSaveProvider())
        profiles = HadesPreferences.profiles(in: dataDirectory.appendingPathComponent("profiles"))
        preferenceStore = VersionedDocumentStore(path: dataDirectory.appendingPathComponent("preferences.json"),
                                                  versions: HadesPreferences.versions)
        recovery = RuntimeRecoveryJournal(path: dataDirectory.appendingPathComponent("runtime-request.json"),
                                          codec: HadesRecoveryJournal.format)
        guard let home = ProcessInfo.processInfo.environment["HOME"] else { throw BackendTargetError.invalidManifest }
        presence = try HadesPresence(manifest: WorkerConfiguration.manifestURL, home: URL(fileURLWithPath: home))
        reload()
    }

    private func reload() {
        // Read-only observation uses neutral values for an unreadable document.
        // No partial update may ever be saved from that projection.
        do { loadedPreferences = try HadesPreferences.load(from: preferenceStore) }
        catch {
            FileHandle.standardError.write(Data("Hades preferences unavailable: \(BackendDiagnostic.detail(for: error))\n".utf8))
            loadedPreferences = nil
        }
    }

    func response(_ request: WorkerInvocation) throws -> any WorkerResponse {
        if request.command.hasPrefix("core.save.") {
            return try saves.service.managementReply(request.command, fields: request.params)
        }
        var params = request.moduleParameters()
        if declaredWorkbench, request.command == "set_boon_rarity" {
            // The page sends the one setting that changed. A quick second click must not undo the first.
            if loadedPreferences == nil { loadedPreferences = try HadesPreferences.load(from: preferenceStore) }
            params = ["target": preferences["boonRarityTarget"]!, "forceLegendary": preferences["boonForceLegendary"]!,
                      "forceDuo": preferences["boonForceDuo"]!].merging(params) { $1 }
        }
        let selection = declaredWorkbench ? selectedTrait(command: request.command, params: params) : nil
        let hub: [String: Any]? = declaredWorkbench ? session?.observation.flatMap { observation in
            ["house", "courtyard"].contains(observation.scene) ? observation.sceneReply().payload : nil
        } : nil
        let received = try dispatch(request.command, params: params, requestID: request.id)
        if let selection { traitSelection = selection }
        let warning = hub.flatMap { before in
            HadesPackReadings.successWarning(request.command, params: params, before: before, receipt: received.payload) { id in
                ["keepsake", "companion"].contains(catalog.traitEntry(id)?["kind"] as? String ?? "")
            }
        }
        let reply = projected(received, command: request.command, params: params, warning: warning)
        switch SelectedWorkerCommand(rawValue: request.command) {
        case .listProfiles, .saveProfile, .deleteProfile, .manageNewerProfile:
            return OfflineProfileMetadataResponse(reply: reply)
        case .loadProfile: return MixedWorkerManagementResponse(reply: reply, layout: .profileLoad)
        case .diagnostics: return MixedWorkerManagementResponse(reply: reply, layout: .diagnostics)
        case .observeStatus where params["diagnostics"] as? Bool == true:
            return MixedWorkerManagementResponse(reply: reply, layout: .diagnostics)
        default: return reply.wireResponse
        }
    }

    private func selectedTrait(command: String, params: [String: Any]) -> TraitSelection? {
        guard ["update_trait", "set_trait_level", "set_trait_rarity", "remove_trait",
               "set_trait_uses", "expire_trait", "refresh_trait"].contains(command),
              let id = params["instanceId"] as? String, let observation = session?.observation,
              let traits = observation.fields["traits"] as? [[String: Any]],
              let selected = traits.first(where: { ($0["instanceId"] as? String)?.utf8.elementsEqual(id.utf8) == true }),
              let name = selected["name"] as? String else { return nil }
        return TraitSelection(hero: observation.heroID, name: name, instance: id)
    }

    /// Current-effect updates can rebuild a physical instance. The newly
    /// observed row is selected only for display, never used to retarget a write.
    private func preferredTrait(in receipt: [String: Any]) -> String? {
        guard let hint = traitSelection else { return nil }
        guard receipt["connected"] as? Bool == true, receipt["heroReady"] as? Bool == true,
              (receipt["target"] as? [String: String])?["heroId"] == hint.hero,
              let traits = receipt["traits"] as? [[String: Any]],
              let selected = traits.first(where: { $0["instanceId"] as? String == hint.instance })
                ?? traits.first(where: { $0["name"] as? String == hint.name }),
              let id = selected["instanceId"] as? String else {
            traitSelection = nil
            return nil
        }
        traitSelection = TraitSelection(hero: hint.hero, name: hint.name, instance: id)
        return id
    }

    /// Both a successful response and a definite failure can contain an
    /// authoritative readback. Never attach shortcut-success feedback to failure.
    private func projected(_ received: WorkerReply, command: String? = nil, params: [String: Any] = [:], warning: String? = nil) -> WorkerReply {
        guard let packChoices, let packTraits, var report = HadesPackReadings.report(received.payload, rewards: packChoices.rewards,
            gainChoices: catalog.gainResourceChoices, chamberObjects: packChoices.chamberObjects) else { return received }
        packTraits.add(to: &report, receipt: received.payload, selectedTraitID: preferredTrait(in: received.payload))
        if let grant = metricGrant(received.payload, command: command) {
            HadesPackReadings.addMetricGrant(grant, to: &report)
        }
        if let command { report["shortcutFeedback"] = HadesPackReadings.shortcutFeedback(command, params: params, receipt: received.payload) }
        if let cleanup = received.payload["localCleanup"] as? String {
            report["shortcutFeedback"] = "unconfirmed"
            report["notice"] = ["text": ["key": cleanup], "tone": "warning"] as [String: Any]
        }
        if let warning { report["notice"] = ["text": ["key": warning], "tone": "warning"] as [String: Any] }
        var fields = received.payload
        fields["workbench"] = report
        return WorkerReply(fields, target: received.target)
    }

    /// Only the Worker can grant a native acquisition. Core owns its draft
    /// and consumes it after a fresh receipt; this never sends an edit.
    private func metricGrant(_ receipt: [String: Any], command: String?) -> MetricPreEntry? {
        guard let command, let action = SelectedWorkerCommand(rawValue: command),
              ![.observeStatus, .localDisconnect, .localDisableAll, .localQuit, .disconnect,
                .reloadPreferences, .disableAll, .finishSession, .loadProfile].contains(action),
              receipt["localCleanup"] == nil else {
            metricAuthority.retire()
            return nil
        }
        guard loadedPreferences != nil else { metricAuthority.retire(); return nil }
        guard let acquisition = last.metricAcquisition,
              (receipt["pid"] as? NSNumber)?.int32Value == last.lifetime?.pid,
              (receipt["recovery"] as? [String: Any]).map({ $0["outcome"] as? String == "unconfirmed" }) ?? true else {
            metricAuthority.retire()
            return nil
        }
        if receipt["connected"] as? Bool == true {
            guard let session, session.matches(last), session.lockPersistenceFailure == nil,
                  let generation = receipt["metricGeneration"] as? String, !generation.isEmpty,
                  let observation = session.observation, observation.fields["metricGeneration"] as? String == generation else {
                metricAuthority.retire()
                return nil
            }
            let owner = observation.metricOwner
            // A ready Hero without its precise native scope is a refusal,
            // not a positive acquisition of a later Hero.
            guard owner != nil || receipt["status"] as? String == "waiting" else {
                metricAuthority.retire()
                return nil
            }
            return metricAuthority.observe(acquisition: acquisition, lifetime: last.lifetime,
                lease: session.metricLease.uuidString + ":" + generation, owner: owner,
                context: observation.fields["metricContext"] as? String)
        }
        guard session == nil else { metricAuthority.retire(); return nil }
        return metricAuthority.observe(acquisition: acquisition, lifetime: last.lifetime, lease: nil, owner: nil)
    }

    func dispatch(_ command: String, params: [String: Any], requestID: String) throws -> WorkerReply {
        if command.hasPrefix("core.save.") || command.hasPrefix("save_editor_") {
            return WorkerReply(try saves.hades(command, params: params))
        }
        guard let action = SelectedWorkerCommand(rawValue: command) else {
            throw WorkerFailure.invalid("Unknown Hades command")
        }
        if [.localDisconnect, .localDisableAll, .localQuit, .disconnect, .reloadPreferences,
            .disableAll, .finishSession, .loadProfile].contains(action) { metricAuthority.retire() }
        if [.localDisconnect, .localDisableAll, .localQuit].contains(action) {
            guard params.isEmpty else { throw WorkerFailure.invalid("Unexpected local cleanup parameters") }
            return try localCleanup(reset: action != .localDisconnect)
        }
        if blockingRecovery() != nil {
            if action == .disableAll || action == .finishSession { return try localCleanup(reset: true) }
            if action == .disconnect { return try localCleanup(reset: false) }
        }
        if let session, action.supportsOfflineIntent && action != .finishSession {
            if blockingRecovery() == nil { return try change(session, action: action, params: params, id: requestID) }
            // A blocked route cannot own another live write. Independent durable
            // intent remains editable; retire locally before the detached path.
            try disconnect(allowSpeedReset: false)
        }
        switch action {
        case .finishSession:
            // The replacement process must not inherit a reset meant for the old one.
            if let session, !session.matches(try presence.observe()) {
                return try localCleanup(reset: true)
            }
            do {
                _ = try dispatch("disable_all", params: [:], requestID: requestID)
            } catch let resetFailure {
                // Release the captured lease even when persisting the reset failed.
                try disconnect(disableEffects: true)
                throw resetFailure
            }
            return try dispatch("disconnect", params: [:], requestID: requestID)
        case .catalog: return WorkerReply(try catalog.reply(params))
        case .launch:
            try presence.steamLaunch.open()
            return try observe(.status)
        case .disconnect, .reloadPreferences:
            // Host ownership reacquisition reloads detached intent. Never
            // carry a previous owner's lease or ready Hero across this boundary.
            try disconnect(disableEffects: action == .disconnect)
            if action == .reloadPreferences { reload() }
            return try observe(.status)
        case .connect, .status, .diagnostics, .observeStatus:
            return try observe(action, diagnostics: action == .diagnostics ||
                (action == .observeStatus && params["diagnostics"] as? Bool == true))
        case .setFeature, .setBoonRarity, .setFishingChance, .setChaosGateChance:
            if loadedPreferences == nil { loadedPreferences = try HadesPreferences.load(from: preferenceStore) }
            return try commitDetached(HadesPreferences.edit(preferences, action: action, params: params))
        case .disableAll:
            // Reset the in-memory intent even if storage refuses the write.
            if loadedPreferences != nil { loadedPreferences = HadesPreferences.defaults }
            return try commitDetached(HadesPreferences.defaults, reset: true)
        case .listProfiles, .saveProfile, .loadProfile, .deleteProfile, .manageNewerProfile:
            return try profileCommand(action, params)
        case .setTraitLevel, .setTraitRarity:
            guard let session else { throw WorkerFailure("not_connected", "hades.error.notConnected") }
            let traits = session.observation?.fields["traits"] as? [[String: Any]] ?? []
            let request = try HadesPackReadings.traitComponentRequest(params, traits: traits, levelEdit: action == .setTraitLevel)
            return try change(session, action: .updateTrait, params: request, id: requestID)
        case .toggleWorldExit:
            let operation = try HadesPackReadings.exitRequest(params)
            return try dispatch(operation.command, params: operation.params, requestID: requestID)
        case .toggleWorldOccurrence:
            let operation = HadesPackReadings.occurrenceRequest(params)
            return try dispatch(operation.command, params: operation.params, requestID: requestID)
        case .lockVital, .lockResource, .lockRerolls, .setValue, .setResource, .gainResource,
             .spawnReward, .generateFishing, .generateChaosGate, .generateChamberObject,
             .applyWorldExit, .cancelWorldExit, .applyWorldOccurrence, .cancelWorldOccurrence,
             .addTrait, .updateTrait, .removeTrait, .setTraitUses, .expireTrait, .refreshTrait, .addChaosPair, .openSellTraits:
            guard let session else { throw WorkerFailure("not_connected", "hades.error.notConnected") }
            return try change(session, action: action, params: params, id: requestID)
        default:
            throw WorkerFailure("operation_failed", "host.backend.error.operationFailed",
                                diagnostic: "Hades Swift worker does not implement \(command) yet.")
        }
    }

    private func change(_ lease: HadesWorkerSession, action: SelectedWorkerCommand, params: [String: Any],
                        id: String) throws -> WorkerReply {
        let deadline = ContinuousClock.now.advanced(by: .seconds(action.timeout - 5))
        guard lease.matches(last), blockingRecovery() == nil else {
            if action == .disableAll { return try localCleanup(reset: true) }
            if let owner = last.lifetime {
                do { try recovery.requireClear(owner) }
                catch RecoveryFailure.unknown {
                    throw HadesColdConnect.earlierUnknown.aboutEarlierAction(requestID: try? recovery.unresolvedRequestID(for: owner))
                }
                catch {}
            }
            throw WorkerFailure("restart_required", "host.backend.error.sessionRestartRequired")
        }
        // This must precede profile persistence as well as live dispatch.
        if action != .disableAll, let failure = lease.lockPersistenceFailure { throw failure }
        var shortcuts: Any?
        var desired: HadesPreferences.Fields?
        if action == .loadProfile {
            let profile = try ProfileCommands.translate(action: .load, params: params, errors: Self.profileErrors) {
                try profiles.load(params["name"])
            }
            guard let features = profile["features"] as? HadesPreferences.Fields else {
                throw WorkerFailure("profile_read_failed", "hades.error.profileReadFailed")
            }
            // A committed profile also owns its shortcuts on a partial live failure.
            try HadesPreferences.save(features, to: preferenceStore)
            loadedPreferences = features
            desired = features
            shortcuts = profile["shortcuts"]
            committedShortcuts = shortcuts
        } else if action == .disableAll {
            desired = HadesPreferences.defaults
        } else if action.supportsOfflineIntent {
            desired = try HadesPreferences.edit(preferences, action: action, params: params)
        }
        let clock: HadesWorkerSession.ClockSample?
        do {
            clock = try lease.change(action, params: params, requestID: id, catalog: catalog,
                                     store: preferenceStore, desired: desired, deadline: deadline)
        } catch {
            reload()
            throw error
        }
        reload()
        let reply = try lease.reply(last, desiredSpeed: desiredSpeed, clock: clock, deadline: deadline)
        committedShortcuts = nil
        guard let shortcuts else { return reply }
        var state = reply.payload
        state["shortcuts"] = shortcuts
        return WorkerReply(state, target: reply.target)
    }

    private static let profileErrors = ProfileCommandErrorMap(
        invalidName: { _, _ in WorkerFailure("profile_invalid", "hades.error.profileInvalid") },
        invalidShortcuts: WorkerFailure("invalid_value", "hades.error.invalidValue"),
        notFound: { action, _ in
            action == .delete
                ? WorkerFailure("profile_write_failed", "hades.error.profileWriteFailed")
                : WorkerFailure("profile_read_failed", "hades.error.profileReadFailed")
        },
        unsupportedSchema: { version, oversized in
            guard oversized || version.map({ $0 > HadesPreferences.versions.upperBound }) == true else { return nil }
            return WorkerFailure("profile_unsupported_schema", "hades.error.profileNewerFormat")
        },
        malformed: WorkerFailure("profile_read_failed", "hades.error.profileReadFailed"),
        invalidPayload: WorkerFailure("profile_read_failed", "hades.error.profileReadFailed"),
        fallback: { error, writing in
            WorkerFailure(writing ? "profile_write_failed" : "profile_read_failed",
                          writing ? "hades.error.profileWriteFailed" : "hades.error.profileReadFailed",
                          diagnostic: String(describing: error))
        }
    )

    private func localCleanup(reset: Bool) throws -> WorkerReply {
        var persistenceFailure: Error?
        if reset {
            loadedPreferences = HadesPreferences.defaults
            do { try HadesPreferences.save(HadesPreferences.defaults, to: preferenceStore) }
            catch { persistenceFailure = error }
        }
        // Release only the local lease, even when persistence failed.
        try disconnect(allowSpeedReset: false)
        if let persistenceFailure { throw persistenceFailure }
        last = try presence.observe()
        var payload = last.reply(preferences: preferences, recovery: describeRecovery(observing: last.lifetime)).payload
        if last.lifetime != nil || last.ambiguous {
            payload["localCleanup"] = reset ? "host.backend.error.intentClearedEffectsUnconfirmed"
                                               : "host.backend.error.effectsUnconfirmed"
        }
        return WorkerReply(payload)
    }

    private func disconnect(disableEffects: Bool = false, allowSpeedReset: Bool = true) throws {
        metricAuthority.retire()
        let lease = session
        session = nil
        if disableEffects { try lease?.disconnect() }
        else { try lease?.close(allowSpeedReset: allowSpeedReset) }
    }

    private func observe(_ action: SelectedWorkerCommand, diagnostics: Bool = false) throws -> WorkerReply {
        // Status and Connect on the active lease get 22 s. Opening a new
        // lease (including a warm Ping and rejoin) shares one 90 s deadline.
        let start = ContinuousClock.now
        let statusDeadline = start.advanced(by: .seconds(SelectedWorkerCommand.status.timeout - 8))
        var recoveryDeadline = statusDeadline
        let passive = action == .observeStatus
        let current: HadesPresence.Observation
        let reply: WorkerReply
        do {
            current = try presence.observe(diagnostics: diagnostics)
            let target = action == .connect ? try admit(current) : nil
            if !passive {
                last = current
                if let session, !session.matches(current) || blockingRecovery() != nil {
                    try disconnect(allowSpeedReset: false)
                }
            }
            if !passive, let session {
                let clock = try session.refresh(preferences: preferences, deadline: statusDeadline)
                reply = try session.reply(current, desiredSpeed: desiredSpeed, clock: clock, deadline: statusDeadline)
            } else if let target {
                guard let uuid = current.build?.uuid, let game = UUID(uuidString: uuid) else {
                    throw WorkerFailure("incompatible", "hades.error.unsupportedBuild")
                }
                let deadline = start.advanced(by: .seconds(90))
                let mailbox = try HadesWorkerRuntime.direct(target, game: game)
                recoveryDeadline = deadline
                let lease = HadesWorkerSession(target, mailbox: mailbox, journal: recovery, lockRecovery: lockRecovery)
                session = lease
                let clock = try lease.start(preferences: preferences, deadline: deadline)
                reply = try lease.reply(current, desiredSpeed: desiredSpeed, clock: clock, deadline: deadline)
            } else {
                let journal = describeRecovery(observing: current.lifetime)
                reply = current.reply(preferences: preferences, recovery: journal)
            }
        } catch let failure as WorkerFailure where action == .connect && session?.lockPersistenceFailure != nil &&
            (failure.code == "preferences_failed" || failure.code == "preferences_unsupported_schema") {
            // A failed settings reread must not close the diagnostic session.
            throw failure
        } catch {
            // Keep any receipt. Losing a peer or its acknowledgement must not
            // re-enter discovery, bootstrap another lease or retry a command.
            // A definite readiness refusal is different: the existing lease
            // may still own an observed clock which requires its normal reset.
            if !passive {
                let rejected = (error as? WorkerFailure).map { $0.code == "runtime_not_ready" && !$0.outcomeUnknown } == true
                try? disconnect(allowSpeedReset: rejected)
            }
            throw error
        }
        if action == .connect {
            try session?.finishLockRecoveryAfterConnect(preferences: preferences, store: preferenceStore, deadline: recoveryDeadline)
        }
        guard diagnostics else { return reply }
        return current.diagnostics(reply, desiredSpeed: desiredSpeed,
                                   diagnosticReport: diagnosticReport, saves: saves.service,
                                   preferences: preferenceStore, profiles: profiles,
                                   observation: passive ? nil : session?.observation)
    }

    private func admit(_ current: HadesPresence.Observation) throws -> BackendTarget {
        if current.ambiguous { throw BackendTargetError.ambiguous.workerFailure }
        guard let owner = current.lifetime else {
            throw WorkerFailure("game_not_running", "hades.error.notRunning")
        }
        if let failure = lockRecovery.failure(for: owner) {
            guard let saved = try HadesPreferences.existing(from: preferenceStore) else { throw failure }
            loadedPreferences = saved
        } else {
            loadedPreferences = try HadesPreferences.load(from: preferenceStore)
        }
        let snapshot: Data?
        let pending: RecoveryDocument?
        do {
            // Decode the same bytes we may later exclude. A second read here
            // could capture a different request arriving after admission.
            snapshot = try BackendFiles.read(recovery.path)
            pending = try snapshot.map { try recovery.codec.decode(BackendFiles.json($0)) }
        } catch {
            throw WorkerFailure("recovery_failed", "hades.error.recoveryFailed", diagnostic: String(describing: error))
        }
        if let pending, !owner.replaces(pending.lifetime) {
            supersededReceipt = nil
            if pending.requests.contains(where: { $0.outcome == .unknown }) {
                throw HadesColdConnect.earlierUnknown.aboutEarlierAction(requestID: try? recovery.unresolvedRequestID(for: owner))
            }
            guard owner.same(pending.lifetime), pending.requests.allSatisfy({ $0.outcome == .unconfirmed }) else {
                throw WorkerFailure("restart_required", owner.same(pending.lifetime) ? "hades.error.commandResultConnectionLost"
                                                                                     : "host.backend.error.sessionRestartRequired")
            }
        } else {
            // Only a truly replaced verified target can hide a superseded receipt.
            supersededReceipt = snapshot
        }
        // Reuse the selected Intel slice. Release metadata is advisory, and
        // matching the file does not imply a session is ready.
        guard let target = current.verifiedTarget else {
            throw WorkerFailure("incompatible", "hades.error.unsupportedBuild")
        }
        return target
    }

    private func commitDetached(_ features: HadesPreferences.Fields, shortcuts: Any? = nil, reset: Bool = false) throws -> WorkerReply {
        let current = try presence.observe()
        if !reset, let owner = current.lifetime, let failure = lockRecovery.failure(for: owner) { throw failure }
        try HadesPreferences.save(features, to: preferenceStore)
        loadedPreferences = features
        last = current
        let reply = last.reply(preferences: features, recovery: describeRecovery(observing: current.lifetime))
        guard let shortcuts else { return reply }
        var state = reply.payload
        state["shortcuts"] = shortcuts
        return WorkerReply(state, target: reply.target)
    }

    private func profileCommand(_ action: SelectedWorkerCommand, _ params: [String: Any]) throws -> WorkerReply {
        let mapped: ProfileCommandAction
        switch action {
        case .listProfiles: mapped = .list
        case .saveProfile: mapped = .save
        case .loadProfile: mapped = .load
        case .deleteProfile: mapped = .delete
        case .manageNewerProfile: mapped = .manageNewer
        default: preconditionFailure("Not a profile request")
        }
        var loaded: [String: Any]?
        let payload = try ProfileCommands.run(
            action: mapped,
            params: params,
            store: profiles,
            errors: Self.profileErrors,
            savePayload: {
                // Snapshot the durable settings, not the last observation or its neutral fallback.
                let features = try HadesPreferences.load(from: preferenceStore)
                try HadesPreferences.preserveLegacySettings(in: preferenceStore.path.deletingLastPathComponent(),
                                                            code: "profile_write_failed")
                return features
            },
            loadResult: { record in
                loaded = record
                return [:]
            }
        )
        if let record = loaded {
            return try commitDetached(record["features"] as! HadesPreferences.Fields, shortcuts: record["shortcuts"])
        }
        return WorkerReply(payload)
    }

    private func blockingRecovery() -> [String: Any]? {
        guard let record = describeRecovery(), record["outcome"] as? String != "unconfirmed" else { return nil }
        return record
    }

    private func describeRecovery(observing lifetime: ProcessLifetime? = nil) -> [String: Any]? {
        do {
            if let supersededReceipt {
                // A PID change can supersede even an unidentifiable legacy owner.
                // Never hide a different receipt, including for the same owner.
                if try BackendFiles.read(recovery.path) == supersededReceipt { return nil }
                self.supersededReceipt = nil
            }
            return try recovery.describe(observing: lifetime)
        } catch { return ["outcome": "unavailable", "presentation": "hades.error.recoveryFailed"] }
    }

    func stateForError() -> WorkerErrorObservation? { moduleErrorState()?.errorObservation }

    private func moduleErrorState() -> WorkerReply? {
        metricAuthority.retire()
        let reply = failureState()
        guard let shortcuts = committedShortcuts else { return projected(reply) }
        committedShortcuts = nil
        var state = reply.payload
        state["shortcuts"] = shortcuts
        return projected(WorkerReply(state, target: reply.target))
    }

    private func failureState() -> WorkerReply {
        let record = describeRecovery()
        if let session {
            if blockingRecovery() == nil, let reply = try? session.reply(last, desiredSpeed: desiredSpeed,
                                                              deadline: .now.advanced(by: .seconds(1))) {
                return reply
            }
            try? disconnect(allowSpeedReset: false)
        }
        return last.reply(preferences: preferences, recovery: record, error: true)
    }

    /// Settle a lost worker's room or world request from the game's retained
    /// receipt. Warm attach only.
    func recoverOutcome(requestID: String) throws -> Bool {
        metricAuthority.retire()
        guard session == nil else { return false }
        let current = try presence.observe()
        guard !current.ambiguous, let target = current.verifiedTarget,
              let game = (current.build?.uuid).flatMap(UUID.init(uuidString:)) else { return false }
        return try recovery.recoverOutcome(target.lifetime, requestID: requestID, acquire: { _ in
            try HadesWorkerRuntime.direct(target, game: game).recoveryLease()
        }, mayReleaseUnconfirmed: { row, receipt in
            guard receipt.status == 0 else { return false }
            // Require the exact resident envelope, never an arbitrary Lua
            // diagnostic or another command's response.
            return (try? HadesColdConnect.Observation(receipt.bytes, id: requestID,
                read: .command(row.method), pid: target.lifetime.pid)) != nil
        }, prove: { row, receipt in
            HadesColdConnect.provenRetainedReceipt(receipt.bytes, method: row.method, requestID: requestID,
                                                   pid: target.lifetime.pid)
        })
    }

    static func helper(_ mode: String) -> Int32 { mode == HadesDirect.mode ? HadesDirect.serve() : 64 }

    func configureSessionIdentity(_ identity: BackendProtocolExpectation) {
        diagnosticReport.configure(identity: identity)
    }

    func close() {
        try? disconnect()
        saves.editor.close()
    }
}
