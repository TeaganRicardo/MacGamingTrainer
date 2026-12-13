import Foundation

typealias SelectedWorkerAdapter = HadesWorker

/// Diagnostic worker. Shipping sessions still use the Python adapter.
final class HadesWorker: WorkerAdapter {
    private let saves: WorkerSave<HadesSaveResources>
    private let catalog: HadesCatalog
    private let profiles: ProfileStore
    private let preferenceStore: VersionedDocumentStore
    private let recovery: RuntimeRecoveryJournal
    private let presence: HadesPresence
    private var last = HadesPresence.Observation()
    private var supersededReceipt: Data?
    private var loadedPreferences: HadesPreferences.Fields?
    private var preferences: HadesPreferences.Fields { loadedPreferences ?? HadesPreferences.defaults }

    init(dataDirectory: URL) throws {
        let module = WorkerConfiguration.manifestURL.deletingLastPathComponent()
        catalog = try HadesCatalog(directory: module.appendingPathComponent("backend"))
        saves = try WorkerSave(dataDirectory: dataDirectory, codec: HadesSaveResources(catalog: catalog),
                               provider: HadesSaveProvider())
        profiles = HadesPreferences.profiles(in: dataDirectory.appendingPathComponent("profiles"))
        preferenceStore = VersionedDocumentStore(path: dataDirectory.appendingPathComponent("preferences.json"),
                                                  versions: HadesPreferences.versions)
        recovery = RuntimeRecoveryJournal(path: dataDirectory.appendingPathComponent("runtime-request.json"),
                                          codec: JournalFormat.singleRequest(version: 2))
        guard let home = ProcessInfo.processInfo.environment["HOME"] else { throw BackendTargetError.invalidManifest }
        presence = try HadesPresence(manifest: WorkerConfiguration.manifestURL, home: URL(fileURLWithPath: home))
        reload()
    }

    private func reload() {
        // Read-only observation uses neutral values for an unreadable document.
        // No partial update may ever be saved from that projection.
        do { loadedPreferences = try HadesPreferences.load(from: preferenceStore) }
        catch {
            FileHandle.standardError.write(Data("Hades preferences unavailable: \(error)\n".utf8))
            loadedPreferences = nil
        }
    }

    func dispatch(_ command: String, params: [String: Any], requestID: String) throws -> WorkerReply {
        if command.hasPrefix("core.save.") || command.hasPrefix("save_editor_") {
            return WorkerReply(try saves.hades(command, params: params))
        }
        guard let action = SelectedWorkerCommand(rawValue: command) else {
            throw WorkerFailure.invalid("Unknown Hades command")
        }
        switch action {
        case .catalog: return WorkerReply(try catalog.reply(params))
        case .reloadPreferences, .status, .disconnect:
            // This worker owns no live session. Disconnect refreshes presence without asserting a speed reset.
            if action == .reloadPreferences { reload() }
            last = try presence.observe()
            return last.reply(preferences: preferences, recovery: describeRecovery())
        case .observeStatus, .diagnostics:
            let diagnose = action == .diagnostics || params["diagnostics"] as? Bool == true
            let current = try presence.observe(diagnostics: diagnose)
            if action == .diagnostics { last = current }
            let journal = describeRecovery(observing: action == .observeStatus ? current.lifetime : nil)
            let reply = current.reply(preferences: preferences, recovery: journal)
            guard diagnose else { return reply }
            return current.diagnostics(reply, desiredSpeed: (preferences["gameSpeed"] as! NSNumber).doubleValue,
                                       supportedBuild: presence.supportedBuild, saves: saves.service,
                                       preferences: preferenceStore, profiles: profiles)
        case .setFeature, .setBoonRarity, .setFishingChance, .setChaosGateChance:
            if loadedPreferences == nil { loadedPreferences = try HadesPreferences.load(from: preferenceStore) }
            return try commitDetached(HadesPreferences.edit(preferences, action: action, params: params))
        case .disableAll:
            // Reset the in-memory intent even if storage refuses the write.
            if loadedPreferences != nil { loadedPreferences = HadesPreferences.defaults }
            return try commitDetached(HadesPreferences.defaults)
        case .listProfiles, .saveProfile, .loadProfile, .deleteProfile, .manageNewerProfile:
            return try profileCommand(action, params)
        case .lockVital, .lockResource, .lockRerolls, .setValue, .setResource, .gainResource,
             .spawnReward, .generateFishing, .generateChaosGate, .generateChamberObject,
             .applyWorldExit, .cancelWorldExit, .applyWorldOccurrence, .cancelWorldOccurrence,
             .addTrait, .updateTrait, .removeTrait, .setTraitUses, .expireTrait, .refreshTrait, .addChaosPair, .openSellTraits:
            // A detected game is not a session. Detached actions never enter the desired settings.
            throw WorkerFailure("not_connected", "hades.error.notConnected")
        case .connect:
            try checkDetachedConnect()
            fallthrough
        default:
            throw WorkerFailure("operation_failed", "host.backend.error.operationFailed",
                                diagnostic: "Hades Swift worker does not implement \(command) yet.")
        }
    }

    // Match pre-session refusals only. A diagnostic probe cannot retire a previous
    // owner's journal, claim a live session, or publish a new observation on error.
    private func checkDetachedConnect() throws {
        let current = try presence.observe()
        if current.ambiguous { throw WorkerFailure("ambiguous_target", "hades.error.ambiguousTarget") }
        guard let owner = current.lifetime else {
            throw WorkerFailure("game_not_running", "hades.error.notRunning")
        }
        loadedPreferences = try HadesPreferences.load(from: preferenceStore)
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
        // Python retires the superseded journal here. This diagnostic worker
        // has no session to own that write; exclude only that exact record.
        supersededReceipt = snapshot
        // Reuse the selected Intel slice. Release metadata is advisory, and
        // matching the file does not imply a session is ready.
        guard let build = current.build, build.mismatch == nil else {
            throw WorkerFailure("incompatible", "hades.error.unsupportedBuild")
        }
    }

    private func commitDetached(_ features: HadesPreferences.Fields, shortcuts: Any? = nil) throws -> WorkerReply {
        let current = try presence.observe()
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
                return WorkerReply(["profiles": try profiles.save(name, payload: features, shortcuts: params["shortcuts"])])
            case .loadProfile:
                let record = try profiles.load(name)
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

    func stateForError() -> WorkerReply? {
        last.reply(preferences: preferences, recovery: describeRecovery(), error: true)
    }

    func close() { saves.editor.close() }
}
