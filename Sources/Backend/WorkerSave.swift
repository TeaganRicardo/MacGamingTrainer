import Foundation

/// Conversion stays on the encoding side of the router's dispatch fence:
/// if a write committed before encoding fails, its receipt is outcome_unknown.
struct SaveManagementWorkerReply: WorkerResponse {
    let result: SaveManagementResult

    func encode(id: String, identity: BackendProtocolExpectation) throws -> Data {
        var reply = BackendSaveReply()
        if let observation = result.observation {
            reply.snapshots = try observation.snapshots.map { try $0.mapValues(BackendValue.init) }
            reply.retention = try observation.retention.mapValues(BackendValue.init)
            reply.storageUsage = observation.storageUsage.mapValues { .integer(Int64($0)) }
            reply.pendingRestore = try observation.pendingRestore
                .map { .object(try $0.mapValues(BackendValue.init)) } ?? .null
            reply.pendingRestoreSnapshotIds = observation.pendingRestoreSnapshotIds
            reply.recoveryPaths = observation.recoveryPaths
            reply.leftovers = try observation.leftovers.map { try $0.mapValues(BackendValue.init) }
            reply.namingWarning = observation.namingWarning
        } else {
            reply.stateRefreshFailed = true
        }
        reply.folder = result.folder
        reply.operation = try result.operation?.mapValues(BackendValue.init)
        return try TypedWorkerReply(body: reply, target: .independent).encode(id: id, identity: identity)
    }
}

extension SaveFailure {
    var workerFailure: WorkerFailure {
        WorkerFailure(code, presentation, diagnostic: description,
                      arguments: recoveryPath.map { [$0] } ?? [], recoveryPath: recoveryPath)
    }
}

extension CoreSaveService {
    /// Normal Host requests keep their typed tokens through command validation.
    func managementReply(_ command: String, fields: BackendFields) throws -> SaveManagementWorkerReply {
        do {
            return SaveManagementWorkerReply(result: try manageResult(TrainerSaveRequest(command: command, fields: fields)))
        } catch let failure as SaveFailure {
            throw failure.workerFailure
        }
    }

    /// Legacy direct in-process callers do not pass through WorkerResponse.
    func managementResult(_ command: String, fields: BackendFields) throws -> SaveObject {
        try managementReply(command, fields: fields).result.legacyObject
    }

    convenience init(dataDirectory: URL, provider: any SaveProvider = DefaultSaveProvider(),
                     running: (() throws -> Bool)? = nil) throws {
        let manifest = try BackendFiles.moduleManifest(at: WorkerConfiguration.manifestURL)
        guard let config = manifest["saveManagement"] as? SaveObject,
              let target = manifest["targetApplication"] as? SaveObject,
              let home = ProcessInfo.processInfo.environment["HOME"] else {
            throw WorkerFailure("save_unsupported", "host.save.error.unsupported")
        }
        let probe = try BackendTargetProbe(targetApplication: target)
        let spec = try JSONDecoder().decode(SaveManagement.self, from: JSONSerialization.data(withJSONObject: config))
        try self.init(gameID: WorkerConfiguration.identity.gameID, spec: spec, dataDirectory: dataDirectory,
                      home: URL(fileURLWithPath: home, isDirectory: true), provider: provider, running: running ?? probe.isRunning)
    }
}

struct WorkerSave<Codec: SaveEditorCodec> {
    let service: CoreSaveService
    let editor: CoreSaveEditor<Codec>

    init(dataDirectory: URL, codec: Codec, provider: any SaveProvider = DefaultSaveProvider(),
         running: (() throws -> Bool)? = nil) throws {
        service = try CoreSaveService(dataDirectory: dataDirectory, provider: provider, running: running)
        editor = CoreSaveEditor(service: service, codec: codec)
    }

    func dispatch(_ command: String, params: SaveObject,
                  inspect: ((Codec, Codec.Document, String, Int) throws -> SaveObject)? = nil,
                  detail: ((Codec.Document, String, () throws -> Codec.Document) throws -> SaveObject)? = nil) throws -> SaveObject {
        do {
            if command.hasPrefix("core.save.") {
                return try service.managementResult(command, fields: params.mapValues(BackendValue.init))
            }
            return try editor.dispatch(command, params: params, inspect: inspect, detail: detail)
        } catch let error as SaveFailure {
            throw error.workerFailure
        }
    }
}

private extension TrainerSaveRequest {
    init(command: String, fields: BackendFields) throws {
        func field(_ key: Parameters.CodingKeys) -> BackendValue? { fields[key.rawValue] }

        func id() throws -> String {
            guard case .string(let value) = field(.snapshotId), !value.isEmpty else {
                throw SaveFailure.request("Missing snapshot ID.")
            }
            return value
        }
        func empty() throws {
            guard fields.isEmpty else { throw SaveFailure.request("Unexpected save parameters.") }
        }
        func observation() throws -> String? {
            guard let token = field(.observationId) else { return nil }
            guard case .string(let value) = token, Self.validObservationID(value) else {
                throw SaveFailure.request("Invalid restore queue observation.")
            }
            return value
        }
        func integer(_ field: BackendValue?) -> Int? {
            switch field {
            case let .integer(n): return Int(exactly: n)
            case let .unsigned(n): return Int(exactly: n)
            default: return nil
            }
        }

        guard let kind = Command(rawValue: command) else { throw SaveFailure.request("Unknown save command.") }
        switch kind {
        case .list:
            try empty()
            self = .list
        case .backup:
            switch field(.name) {
            case nil, .null: self = .backup(name: nil)
            case .string(let name): self = .backup(name: name)
            default: throw SaveFailure.request("Invalid snapshot name.")
            }
        case .rename:
            guard case .string(let name) = field(.name) else { throw SaveFailure.request("Invalid snapshot display name.") }
            let clean = try SaveSnapshot.displayName(name)
            self = .rename(id: try id(), name: clean)
        case .retention:
            guard let count = integer(field(.maxCount)), let bytes = integer(field(.maxBytes)) else {
                throw SaveFailure.request("Invalid automatic backup limits.")
            }
            self = .retention(maxCount: count, maxBytes: bytes)
        case .protect:
            guard case .bool(let value) = field(.protected) else { throw SaveFailure.request("Invalid protection.") }
            self = .protect(id: try id(), protected: value)
        case .delete:
            self = .delete(id: try id())
        case .deleteLeftover:
            guard case .string(let name) = field(.name), !name.isEmpty else { throw SaveFailure.request("Missing leftover name.") }
            self = .deleteLeftover(name: name)
        case .openFolder:
            switch field(.snapshotId) {
            case nil, .null: self = .openFolder(id: nil)
            default: self = .openFolder(id: try id())
            }
        case .restore:
            guard case .bool(let preserve) = field(.preserveCurrent) ?? .bool(true) else {
                throw SaveFailure.request("Invalid preserveCurrent.")
            }
            self = .restore(id: try id(), preserveCurrent: preserve)
        case .cancelStaged:
            let token = try observation()
            guard fields.count == (token == nil ? 0 : 1) else { throw SaveFailure.request("Unexpected cancel parameters.") }
            self = .cancelStaged(observationID: token)
        case .applyStaged:
            self = .applyStaged(id: fields.isEmpty ? nil : try id(), observationID: try observation())
        }
    }
}
