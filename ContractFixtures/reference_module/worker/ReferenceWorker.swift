import Foundation

typealias SelectedWorkerAdapter = ReferenceWorker

final class ReferenceWorker: WorkerAdapter {
    private var connected = false
    private var gold = SelectedWorkerCommand.Gold.defaultValue
    private var enabled = SelectedWorkerCommand.SampleFeature.defaultValue

    private var sampleScale = SelectedWorkerCommand.SampleScale.defaultValue
    private var sampleChance = SelectedWorkerCommand.SampleChance.defaultValue
    private let saves: WorkerSave<ReferenceSaveCodec>
    private let profiles: ReferenceProfiles

    init(dataDirectory: URL) throws {
        #if os(Linux)
        // Only this synthetic module owns an explicitly stopped offline target.
        saves = try WorkerSave(dataDirectory: dataDirectory, codec: ReferenceSaveCodec(), running: { false })
        #else
        saves = try WorkerSave(dataDirectory: dataDirectory, codec: ReferenceSaveCodec())
        #endif
        profiles = ReferenceProfiles(dataDirectory: dataDirectory)
    }

    private func observation(_ extra: [String: Any] = [:]) -> WorkerReply {
        var state = extra
        state["connected"] = connected
        state["enabled"] = enabled
        state["sampleScale"] = sampleScale
        state["sampleChance"] = sampleChance
        state["sampleOutput"] = 80 * sampleScale
        if connected { state["gold"] = gold }
        return WorkerReply(state, target: ["kind": "observation"])
    }

    private struct Observation: Codable {
        let connected: Bool
        let enabled: Bool
        let gold: Int?
    }

    func response(_ request: BackendRequest<BackendFields>) throws -> any WorkerResponse {
        if request.command.hasPrefix("core.save.") {
            return try saves.service.managementReply(request.command, fields: request.params)
        }
        let reply = try dispatch(request.command, params: request.params.mapValues(\.foundation), requestID: request.id)
        guard request.command == SelectedWorkerCommand.Gold.command.rawValue,
              let connected = reply.payload["connected"] as? Bool, let enabled = reply.payload["enabled"] as? Bool,
              let gold = reply.payload["gold"] as? Int else { return reply }
        return TypedWorkerReply(body: Observation(connected: connected, enabled: enabled, gold: gold),
                                target: .observation)
    }

    func dispatch(_ command: String, params: [String: Any], requestID: String) throws -> WorkerReply {
        if command.hasPrefix("core.save.") || command.hasPrefix("save_editor_") {
            return WorkerReply(try saves.dispatch(command, params: params))
        }
        switch SelectedWorkerCommand(rawValue: command) {
        case .status: break
        case .connect: connected = true
        case .disconnect: connected = false
        case SelectedWorkerCommand.Gold.command:
            guard connected else {
                throw WorkerFailure("not_connected", "referenceFixture.error.notConnected")
            }
            let bounds = SelectedWorkerCommand.Gold.bounds
            guard let value = params[SelectedWorkerCommand.Gold.valueParam],
                  case .integer(let amount) = try BackendValue(value), bounds.contains(Int(amount)) else {
                throw WorkerFailure("invalid_value", "referenceFixture.error.goldRange",
                                    arguments: [String(bounds.lowerBound), String(bounds.upperBound)])
            }
            gold = Int(amount)
        case .setSampleScale, .setSampleChance:
            let isScale = command == SelectedWorkerCommand.SampleScale.command.rawValue
            let bounds = isScale ? SelectedWorkerCommand.SampleScale.bounds : SelectedWorkerCommand.SampleChance.bounds
            guard let value = ReferenceProfiles.number(params["value"]), bounds.contains(value) else {
                throw WorkerFailure("invalid_value", "referenceFixture.error.percentInvalid")
            }
            if isScale { sampleScale = value } else { sampleChance = value }
        case SelectedWorkerCommand.SampleFeature.command:
            enabled = Self.truthy(params[SelectedWorkerCommand.SampleFeature.valueParam]
                                  ?? SelectedWorkerCommand.SampleFeature.defaultValue)
        case .disableAll: enabled = false
        case .listProfiles, .saveProfile, .loadProfile, .deleteProfile:
            let result = try profiles.dispatch(command, params: params, enabled: &enabled, scale: &sampleScale, chance: &sampleChance)
            return command == "load_profile" ? observation(result) : WorkerReply(result)
        case .diagnostics:
            func check(_ id: String, _ key: String, _ detail: String) -> [String: Any] {
                ["id": id, "name": "referenceFixture.diagnostics.\(key).name", "ok": true,
                 "detail": "referenceFixture.diagnostics.\(key).detail", "detailArguments": [detail]]
            }
            let checks = [check("backend_session", "session", WorkerConfiguration.displayName),
                          check("profile_store", "profileStore", String(try profiles.count()))]
            return observation(["diagnostics": ["checks": checks, "state": observation().payload]])
        case .fail:
            throw WorkerFailure("reference_failure", "referenceFixture.error.failed",
                                diagnostic: "reference fixture diagnostic detail", arguments: ["Fixture Game", "42"])
        case nil: throw WorkerFailure.invalid("unknown reference-fixture command")
        default:
            throw WorkerFailure("operation_failed", "host.backend.error.operationFailed",
                                diagnostic: "Unknown Reference command.")
        }
        return observation()
    }

    // Preserve the Reference control's established truthiness for nonboolean JSON.
    private static func truthy(_ value: Any?) -> Bool {
        switch value {
        case let number as NSNumber: return number.doubleValue != 0
        case let text as String: return !text.isEmpty
        case let array as [Any]: return !array.isEmpty
        case let object as [String: Any]: return !object.isEmpty
        default: return false
        }
    }

    func close() {
        saves.editor.close()
        connected = false
    }
}
