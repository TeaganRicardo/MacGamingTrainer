import CoreFoundation
import Foundation

typealias SelectedWorkerAdapter = ReferenceWorker

final class ReferenceWorker: WorkerAdapter {
    private var connected = false
    private var gold = SelectedWorkerCommand.Gold.defaultValue
    private var enabled = SelectedWorkerCommand.SampleFeature.defaultValue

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
        if connected { state["gold"] = gold }
        return WorkerReply(state, target: ["kind": "observation"])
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
            guard let value = params[SelectedWorkerCommand.Gold.valueParam] as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID(),
                  !["f", "d"].contains(String(cString: value.objCType)), let amount = value as? Int, bounds.contains(amount) else {
                throw WorkerFailure("invalid_value", "referenceFixture.error.goldRange",
                                    arguments: [String(bounds.lowerBound), String(bounds.upperBound)])
            }
            gold = amount
        case SelectedWorkerCommand.SampleFeature.command:
            enabled = Self.truthy(params[SelectedWorkerCommand.SampleFeature.valueParam]
                                  ?? SelectedWorkerCommand.SampleFeature.defaultValue)
        case .disableAll: enabled = false
        case .listProfiles, .saveProfile, .loadProfile, .deleteProfile:
            let result = try profiles.dispatch(command, params: params, enabled: &enabled)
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

    // Reference's Python adapter applies bool(value), including for nonboolean JSON.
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
