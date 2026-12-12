import CoreFoundation
import Foundation

typealias SelectedWorkerAdapter = Hades2Worker

/// The source owns one attachment. Its replies are the same bytes that the resident returns,
/// not new commands or opaque payloads tunneled through the Host.
protocol Hades2ResidentReads: AnyObject {
    var pid: Int { get }
    var tainted: Bool { get set }
    var resultLimit: Int { get }
    var pageTimeout: Duration { get }

    func status(acknowledgedRevision: Int?) throws -> Data
    func catalog(generation: String) throws -> Data
    func page(offset: Int, catalogGeneration: String?) throws -> Data
    func acknowledge() throws
}

final class Hades2Worker: WorkerAdapter {
    typealias Object = [String: Any]
    private var reader: Hades2SnapshotReader?

    init(reader: Hades2SnapshotReader?) {
        self.reader = reader
    }

    func dispatch(_ command: String, params: Object, requestID: String) throws -> WorkerReply {
        switch SelectedWorkerCommand(rawValue: command) {
        case .status:
            guard let reader else {
                throw WorkerFailure("disconnected", "hades2.error.notConnected", diagnostic: "请先连接游戏。")
            }
            return try reader.status()
        case .catalog:
            guard let generation = params["generation"] as? String,
                  let reply = try reader?.catalog(generation) else {
                return WorkerReply([:], target: ["kind": "observation"])
            }
            return reply
        case nil:
            throw WorkerFailure("invalid_request", "hades2.error.invalidCommand", diagnostic: "未知命令。")
        default:
            throw WorkerFailure("operation_failed", "host.backend.error.operationFailed",
                                diagnostic: "The Hades II Swift worker only supports resident reads.")
        }
    }

    func close() { reader = nil }
}

/// This is the read-only projection before durable settings, recovery and Time Warp overlays.
/// A new attachment gets an empty observation; the selected install keeps its text index.
final class Hades2SnapshotReader {
    private typealias Object = [String: Any]
    private let source: any Hades2ResidentReads
    private let text: Hades2InstalledText
    private let localization: Hades2CatalogLocalization
    private var observation = Hades2ResidentObservation()
    private var connectionError: WorkerFailure?

    init(source: any Hades2ResidentReads, text: Hades2InstalledText) {
        self.source = source
        self.text = text
        text.revalidate()
        let module = WorkerConfiguration.manifestURL.deletingLastPathComponent()
        localization = Hades2CatalogLocalization(
            text: text, terminology: module.appendingPathComponent("ui_terminology.json"),
            displayName: WorkerConfiguration.displayName)
    }

    private func snapshot(_ first: Data, catalogGeneration: String?) throws -> Object {
        func decode(_ data: Data) throws -> Object {
            guard let row = try TrainerJSON.request(with: data) as? Object else {
                throw Hades2ResidentObservation.Failure("Expected a resident snapshot object")
            }
            return row
        }
        // An intermediate ACK transfers ownership before requesting the next page.
        // If either call fails, there is no final receipt to release or retry.
        var pending = true
        let result = Result { () throws -> Object in
            let row = try decode(first)
            guard row["__trainerStatusPage"] != nil else { return row }
            let bytes = try Hades2ResidentObservation.readPages(
                first: row, resultLimit: source.resultLimit, deadline: .now.advanced(by: source.pageTimeout),
                acknowledge: {
                    pending = false
                    try release()
                }, readNext: { offset in
                    let data = try self.source.page(offset: offset, catalogGeneration: catalogGeneration)
                    pending = true
                    return try decode(data)
                })
            return try decode(bytes)
        }
        // A malformed catalog is disposable. Status keeps its receipt until validation.
        if catalogGeneration != nil && pending { try release() }
        return try result.get()
    }

    private func release() throws {
        do {
            try source.acknowledge()
        } catch {
            observation.invalidate()
            text.revalidate()
            let failure = WorkerFailure("restart_required", "hades2.error.commandResultConnectionLost",
                                        diagnostic: String(describing: error))
            connectionError = failure
            throw failure
        }
    }

    private func scoped(_ payload: Object) -> WorkerReply {
        var row = payload
        row["pid"] = source.pid
        return WorkerReply(row, target: ["kind": "process", "pid": source.pid])
    }

    func status() throws -> WorkerReply {
        if let connectionError { throw connectionError }
        let raw = try source.status(acknowledgedRevision: observation.revision)
        var state: Object
        do {
            let wire = try snapshot(raw, catalogGeneration: nil)
            guard wire["__trainerActionObservationError"] == nil, wire["__trainerTraitTrayHandoff"] == nil else {
                throw Hades2ResidentObservation.Failure("Expected status, received an action marker")
            }
            let reply = try observation.consume(wire, revalidateText: text.revalidate, localize: localization.localize)
            state = reply.payload
            let action = state["lastAction"] as? Object
            let unknown = state["runtimeOutcomeUnknown"] as? NSNumber
            if unknown === kCFBooleanTrue || action?["outcome"] as? String == "outcome_unknown" {
                throw Hades2ResidentObservation.Failure("Unresolved action receipt")
            }
        } catch {
            if let connectionError { throw connectionError }
            // As in the Python resident session, never release an unverified final receipt.
            source.tainted = true
            throw WorkerFailure("outcome_unknown", "hades2.error.outcomeUnknownGeneric",
                                diagnostic: "游戏调用结果不明，未自动重试；请检查游戏并重启。")
        }
        try release()
        var capabilities = state["capabilities"] as? Object ?? [:]
        capabilities["hotBackup"] = true
        capabilities["hotRestore"] = false
        state["capabilities"] = capabilities
        state["connected"] = true
        state["catalogGeneration"] = observation.generation ?? NSNull() as Any
        state["error"] = nil
        return scoped(state)
    }

    func catalog(_ generation: String) throws -> WorkerReply? {
        if let connectionError { throw connectionError }
        guard !source.tainted, observation.matches(generation) else { return nil }
        let raw = try source.catalog(generation: generation)
        let row: Object
        do {
            row = try snapshot(raw, catalogGeneration: generation)
        } catch is Hades2ResidentObservation.Failure {
            return nil
        } catch CocoaError.propertyListReadCorrupt {
            return nil
        }
        guard observation.acceptsCatalog(row, requested: generation) else { return nil }
        return scoped(try localization.localize(row))
    }
}
