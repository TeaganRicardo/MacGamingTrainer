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
    private var preferences = HadesPreferences.defaults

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
        do { preferences = try HadesPreferences.load(from: preferenceStore) }
        catch {
            FileHandle.standardError.write(Data("Hades preferences unavailable: \(error)\n".utf8))
            preferences = HadesPreferences.defaults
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
        case .reloadPreferences, .status:
            if action == .reloadPreferences { reload() }
            last = try presence.observe()
            return last.reply(preferences: preferences, recovery: describeRecovery())
        case .observeStatus where params["diagnostics"] as? Bool != true:
            let current = try presence.observe()
            return current.reply(preferences: preferences, recovery: describeRecovery(observing: current.lifetime))
        case .listProfiles, .saveProfile, .loadProfile, .deleteProfile, .manageNewerProfile:
            return try profileCommand(action, params)
        default:
            throw WorkerFailure("operation_failed", "host.backend.error.operationFailed",
                                diagnostic: "Hades Swift worker does not implement \(command) yet.")
        }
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
                let features = record["features"] as! [String: Any]
                let current = try presence.observe()
                try HadesPreferences.save(features, to: preferenceStore)
                preferences = features
                last = current
                let reply = last.reply(preferences: preferences, recovery: describeRecovery())
                var state = reply.payload
                state["shortcuts"] = record["shortcuts"]
                return WorkerReply(state, target: reply.target)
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
        do { return try recovery.describe(observing: lifetime) }
        catch { return ["outcome": "unavailable", "presentation": "hades.error.recoveryFailed"] }
    }

    func stateForError() -> WorkerReply? {
        last.reply(preferences: preferences, recovery: describeRecovery(), error: true)
    }

    func close() { saves.editor.close() }
}
