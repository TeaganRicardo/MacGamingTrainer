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

    private struct SessionObservation: Codable {
        let connected: Bool
        let enabled: Bool
        let sampleScale: Double
        let sampleChance: Double
        let sampleOutput: Double
        let gold: Int?
    }

    private var sessionObservation: SessionObservation {
        SessionObservation(connected: connected, enabled: enabled, sampleScale: sampleScale,
                           sampleChance: sampleChance, sampleOutput: 80 * sampleScale, gold: connected ? gold : nil)
    }

    private struct DiagnosticsReply: Codable {
        let diagnostics: BackendDiagnosticReport<SessionObservation>

        private enum Keys: String, CodingKey { case diagnostics }
        init(diagnostics: BackendDiagnosticReport<SessionObservation>) { self.diagnostics = diagnostics }
        init(from decoder: Decoder) throws {
            diagnostics = try decoder.container(keyedBy: Keys.self).decode(
                BackendDiagnosticReport<SessionObservation>.self, forKey: .diagnostics)
        }

        func encode(to encoder: Encoder) throws {
            try diagnostics.state.encode(to: encoder)
            var fields = encoder.container(keyedBy: Keys.self)
            try fields.encode(diagnostics, forKey: .diagnostics)
        }
    }

    private struct LoadedProfileReply: Codable {
        let profiles: [BackendProfileEntry]
        let shortcuts: BackendFields?
        let observation: SessionObservation

        private enum Keys: String, CodingKey { case profiles, shortcuts }
        init(profiles: [BackendProfileEntry], shortcuts: BackendFields?, observation: SessionObservation) {
            self.profiles = profiles
            self.shortcuts = shortcuts
            self.observation = observation
        }

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: Keys.self)
            profiles = try fields.decode([BackendProfileEntry].self, forKey: .profiles)
            shortcuts = try fields.decodeIfPresent(BackendFields.self, forKey: .shortcuts)
            observation = try SessionObservation(from: decoder)
        }

        func encode(to encoder: Encoder) throws {
            try observation.encode(to: encoder)
            var fields = encoder.container(keyedBy: Keys.self)
            try fields.encode(profiles, forKey: .profiles)
            try fields.encodeIfPresent(shortcuts, forKey: .shortcuts)
        }
    }

    private struct ProfileResponse: WorkerResponse {
        let result: ReferenceProfiles.Result
        let observation: SessionObservation?

        func encode(id: String, identity: BackendProtocolExpectation) throws -> Data {
            let profiles = try result.typedRows()
            if let observation {
                let body = LoadedProfileReply(profiles: profiles, shortcuts: try result.shortcuts?.mapValues(BackendValue.init),
                                              observation: observation)
                return try TypedWorkerReply(body: body, target: .observation).encode(id: id, identity: identity)
            }
            let body = BackendProfileInventory(profiles: profiles)
            return try TypedWorkerReply(body: body, target: .independent).encode(id: id, identity: identity)
        }
    }

    private func profileResult(_ command: String, _ params: [String: Any]) throws -> ReferenceProfiles.Result {
        try profiles.dispatch(command, params: params, enabled: &enabled, scale: &sampleScale, chance: &sampleChance)
    }

    private func diagnosticReport() throws -> BackendDiagnosticReport<SessionObservation> {
        func check(_ id: String, _ key: String, _ detail: String) -> BackendDiagnosticCheck {
            BackendDiagnosticCheck(id: id, name: "referenceFixture.diagnostics.\(key).name", nameArguments: nil, ok: true,
                                   detail: "referenceFixture.diagnostics.\(key).detail", detailArguments: [detail], status: nil)
        }
        return BackendDiagnosticReport(checks: [check("backend_session", "session", WorkerConfiguration.displayName),
                                                check("profile_store", "profileStore", String(try profiles.count()))],
                                       state: sessionObservation)
    }

    func response(_ request: BackendRequest<BackendFields>) throws -> any WorkerResponse {
        if request.command.hasPrefix("core.save.") {
            return try saves.service.managementReply(request.command, fields: request.params)
        }
        let command = SelectedWorkerCommand(rawValue: request.command)
        switch command {
        case .listProfiles, .saveProfile, .loadProfile, .deleteProfile:
            let result = try profileResult(request.command, request.params.mapValues(\.foundation))
            return ProfileResponse(result: result, observation: command == .loadProfile ? sessionObservation : nil)
        case .diagnostics:
            return TypedWorkerReply(body: DiagnosticsReply(diagnostics: try diagnosticReport()), target: .observation)
        default: break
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
            let result = try profileResult(command, params).fields
            return command == "load_profile" ? observation(result) : WorkerReply(result)
        case .diagnostics:
            let report = try diagnosticReport()
            let checks: [[String: Any]] = report.checks.map {
                ["id": $0.id, "name": $0.name, "ok": $0.ok, "detail": $0.detail, "detailArguments": $0.detailArguments ?? []]
            }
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
