import Foundation
import MGTMailboxClient

typealias SelectedWorkerAdapter = HadesWorker

/// One Swift worker, one selected process and at most one Direct lease.
final class HadesWorker: WorkerAdapter {
    private let saves: WorkerSave<HadesSaveResources>
    private let catalog: HadesCatalog
    private let profiles: ProfileStore
    private let preferenceStore: VersionedDocumentStore
    private let recovery: RuntimeRecoveryJournal
    private let presence: HadesPresence
    private let lockRecovery = HadesLockRecovery()
    private var session: HadesWorkerSession?
    private var last = HadesPresence.Observation()
    private var committedShortcuts: Any?
    private var supersededReceipt: Data?
    private var loadedPreferences: HadesPreferences.Fields?
    private var preferences: HadesPreferences.Fields { loadedPreferences ?? HadesPreferences.defaults }
    private var desiredSpeed: Double { (preferences["gameSpeed"] as! NSNumber).doubleValue }

    init(dataDirectory: URL) throws {
        let module = WorkerConfiguration.manifestURL.deletingLastPathComponent()
        catalog = try HadesCatalog(directory: module.appendingPathComponent("data"))
        saves = try WorkerSave(dataDirectory: dataDirectory, codec: HadesSaveResources(catalog: catalog),
                               provider: HadesSaveProvider())
        profiles = HadesPreferences.profiles(in: dataDirectory.appendingPathComponent("profiles"))
        preferenceStore = VersionedDocumentStore(path: dataDirectory.appendingPathComponent("preferences.json"),
                                                  versions: HadesPreferences.versions)
        recovery = RuntimeRecoveryJournal(path: dataDirectory.appendingPathComponent("runtime-request.json"),
                                          codec: JournalFormat.singleRequest(version: 2, supportsOwnedMailbox: true))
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
        let reply = try dispatch(request.command, params: request.moduleParameters(), requestID: request.id)
        switch SelectedWorkerCommand(rawValue: request.command) {
        case .listProfiles, .saveProfile, .deleteProfile, .manageNewerProfile:
            return OfflineProfileMetadataResponse(reply: reply)
        case .loadProfile: return MixedWorkerManagementResponse(reply: reply, layout: .profileLoad)
        case .diagnostics: return MixedWorkerManagementResponse(reply: reply, layout: .nestedDiagnostics)
        default: return reply.wireResponse
        }
    }

    func dispatch(_ command: String, params: [String: Any], requestID: String) throws -> WorkerReply {
        if command.hasPrefix("core.save.") || command.hasPrefix("save_editor_") {
            return WorkerReply(try saves.hades(command, params: params))
        }
        guard let action = SelectedWorkerCommand(rawValue: command) else {
            throw WorkerFailure.invalid("Unknown Hades command")
        }
        if let session, action.supportsOfflineIntent {
            return try change(session, action: action, params: params, id: requestID)
        }
        switch action {
        case .catalog: return WorkerReply(try catalog.reply(params))
        case .launch:
            guard let url = presence.launchURL else { throw BackendTargetError.invalidManifest }
            try HadesWorkerRuntime.launch(url)
            return try observe(.status)
        case .disconnect, .reloadPreferences:
            // Host ownership reacquisition reloads detached intent. Never
            // carry a previous owner's lease or ready Hero across this boundary.
            try disconnect()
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
        guard lease.matches(last), describeRecovery() == nil else {
            throw WorkerFailure("restart_required", "hades.error.restartRequired")
        }
        // This must precede profile persistence as well as live dispatch.
        if action != .disableAll, let failure = lease.lockPersistenceFailure { throw failure }
        var shortcuts: Any?
        var desired: HadesPreferences.Fields?
        if action == .loadProfile {
            let profile = try readProfile(params["name"])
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

    private func readProfile(_ name: Any?) throws -> [String: Any] {
        do { return try profiles.load(name) }
        catch ProfileFailure.invalidName { throw WorkerFailure("profile_invalid", "hades.error.profileInvalid") }
        catch where HadesPreferences.newerSchema(error) {
            throw WorkerFailure("profile_unsupported_schema", "hades.error.profileNewerFormat")
        } catch { throw WorkerFailure("profile_read_failed", "hades.error.profileReadFailed") }
    }

    private func disconnect() throws {
        let lease = session
        session = nil
        try lease?.close()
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
                if let session, !session.matches(current) || describeRecovery() != nil {
                    try disconnect()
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
                let journal = describeRecovery(observing: passive ? current.lifetime : nil)
                reply = current.reply(preferences: preferences, recovery: journal)
            }
        } catch let failure as WorkerFailure where action == .connect && session?.lockPersistenceFailure != nil &&
            (failure.code == "preferences_failed" || failure.code == "preferences_unsupported_schema") {
            // A failed settings reread must not close the diagnostic session.
            throw failure
        } catch {
            // Keep any receipt. Losing a peer or its acknowledgement must not
            // re-enter discovery, bootstrap another lease or retry a command.
            if !passive { try? disconnect() }
            throw error
        }
        if action == .connect {
            try session?.finishLockRecoveryAfterConnect(preferences: preferences, store: preferenceStore, deadline: recoveryDeadline)
        }
        guard diagnostics else { return reply }
        return current.diagnostics(reply, desiredSpeed: desiredSpeed,
                                   supportedBuild: presence.supportedBuild, saves: saves.service,
                                   preferences: preferenceStore, profiles: profiles,
                                   observation: passive ? nil : session?.observation)
    }

    private func admit(_ current: HadesPresence.Observation) throws -> BackendTarget {
        if current.ambiguous { throw WorkerFailure("ambiguous_target", "hades.error.ambiguousTarget") }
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
            let confirmed = owner.same(pending.lifetime) && pending.requests.first?.outcome == .confirmed
            throw WorkerFailure("restart_required", confirmed ? "hades.error.commandResultConnectionLost"
                                                             : "hades.error.restartRequired")
        }
        // Only binding a verified session can retire a superseded receipt.
        // A failed preflight may exclude only the exact record it read.
        supersededReceipt = snapshot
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
        let reply = last.reply(preferences: features, recovery: describeRecovery())
        guard let shortcuts else { return reply }
        var state = reply.payload
        state["shortcuts"] = shortcuts
        return WorkerReply(state, target: reply.target)
    }

    private func profileCommand(_ action: SelectedWorkerCommand, _ params: [String: Any]) throws -> WorkerReply {
        let name = params["name"]
        do {
            switch action {
            case .listProfiles: return WorkerReply(["profiles": try profiles.list()])
            case .saveProfile:
                // Snapshot the durable settings, not the last observation or its neutral fallback.
                let features = try HadesPreferences.load(from: preferenceStore)
                try HadesPreferences.preserveLegacySettings(in: preferenceStore.path.deletingLastPathComponent(),
                                                            code: "profile_write_failed")
                return WorkerReply(["profiles": try profiles.save(name, payload: features, shortcuts: params["shortcuts"])])
            case .loadProfile:
                let record = try readProfile(name)
                return try commitDetached(record["features"] as! HadesPreferences.Fields, shortcuts: record["shortcuts"])
            case .deleteProfile: return WorkerReply(["profiles": try profiles.delete(name)])
            case .manageNewerProfile:
                return WorkerReply(try profiles.manageNewer(action: params["action"] as? String ?? "",
                                                           identifier: params["profileId"] as? String ?? "", name: name))
            default: preconditionFailure("Not a profile request")
            }
        } catch let failure as WorkerFailure {
            throw failure
        } catch ProfileFailure.invalidName {
            throw WorkerFailure("profile_invalid", "hades.error.profileInvalid")
        } catch ProfileFailure.invalidShortcuts {
            throw WorkerFailure("invalid_value", "hades.error.invalidValue")
        } catch where HadesPreferences.newerSchema(error) {
            throw WorkerFailure("profile_unsupported_schema", "hades.error.profileNewerFormat")
        } catch ProfileFailure.notFound where action != .deleteProfile {
            throw WorkerFailure("profile_read_failed", "hades.error.profileReadFailed")
        } catch BackendStorageError.malformed {
            throw WorkerFailure("profile_read_failed", "hades.error.profileReadFailed")
        } catch {
            let writing = action == .saveProfile || action == .deleteProfile ||
                (action == .manageNewerProfile && params["action"] as? String != "export")
            throw WorkerFailure(writing ? "profile_write_failed" : "profile_read_failed",
                                writing ? "hades.error.profileWriteFailed" : "hades.error.profileReadFailed",
                                diagnostic: String(describing: error))
        }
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
        let reply = failureState()
        guard let shortcuts = committedShortcuts else { return reply }
        committedShortcuts = nil
        var state = reply.payload
        state["shortcuts"] = shortcuts
        return WorkerReply(state, target: reply.target)
    }

    private func failureState() -> WorkerReply {
        let record = describeRecovery()
        if let session {
            if record == nil, let reply = try? session.reply(last, desiredSpeed: desiredSpeed,
                                                              deadline: .now.advanced(by: .seconds(1))) {
                return reply
            }
            try? disconnect()
        }
        return last.reply(preferences: preferences, recovery: record, error: true)
    }

    /// Settle a lost worker's single-submission room/world request from the
    /// game's retained receipt on a fresh worker before binding. Warm-attaches
    /// only and never resends commands.
    func recoverOutcome(requestID: String) throws -> Bool {
        guard session == nil else { return false }
        let deadline = ContinuousClock.now.advanced(by: .seconds(BackendOutcomeRecovery.workerDeadline))
        let current = try presence.observe()
        guard !current.ambiguous, let target = current.verifiedTarget,
              let uuid = current.build?.uuid, let game = UUID(uuidString: uuid),
              let row = try recovery.ownedMailboxRow(target.lifetime, requestID: requestID),
              let key = row.ownedMailbox,
              HadesWorkerSession.recoverableRoomWorldMethods.contains(row.method) else {
            return false
        }
        let mailbox = try HadesWorkerRuntime.direct(target, game: game)
        defer { try? mailbox.close() }
        do {
            guard try mailbox.ping(mailbox.socketPath, owner: target.lifetime, deadline: deadline) else {
                return false
            }
        } catch {
            return false
        }
        guard mailbox.receiptPending else { return false }
        let tupleKey = (generationHigh: key.generationHigh, generationLow: key.generationLow, sequence: key.sequence)
        let receipt: (outcome: UInt32, status: Int32, bytes: Data)
        do { receipt = try mailbox.readRetained(tupleKey) }
        catch MailboxFailure.receiptMismatch { return false }
        guard receipt.outcome == MGT_MAILBOX_SUCCESS.rawValue, receipt.status == 0,
              let proven = HadesColdConnect.provenRetainedReceipt(receipt.bytes, method: row.method,
                                                                  requestID: requestID, pid: target.lifetime.pid,
                                                                  sequence: key.sequence) else {
            try? mailbox.resolveRetained(tupleKey, accept: false)
            return false
        }
        guard try recovery.settleOwnedMailbox(target.lifetime, key: key, receipt: proven, release: {
            try self.acceptRetained(mailbox, tupleKey, owner: target.lifetime, until: deadline)
        }) else {
            try? mailbox.resolveRetained(tupleKey, accept: false)
            return false
        }
        return true
    }

    private func acceptRetained(_ mailbox: any HadesDirectMailbox,
                                _ key: (generationHigh: UInt64, generationLow: UInt64, sequence: UInt64),
                                owner: ProcessLifetime, until deadline: ContinuousClock.Instant) throws {
        while true {
            do {
                try mailbox.resolveRetained(key, accept: true)
                return
            } catch MailboxFailure.rejected(let status, let detail) where status == MGT_RDV_WAITING {
                guard ProcessLifetime.identify(owner.pid)?.same(owner) == true else {
                    throw MailboxFailure.notSent(ESRCH)
                }
                guard ContinuousClock.now < deadline else { throw MailboxFailure.rejected(status, detail) }
                Thread.sleep(forTimeInterval: 0.2)
            }
        }
    }

    static func helper(_ mode: String) -> Int32 { mode == HadesDirect.mode ? HadesDirect.serve() : 64 }

    func close() {
        try? disconnect()
        saves.editor.close()
    }
}
