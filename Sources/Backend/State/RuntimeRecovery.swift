import Foundation

/// The persisted identity is the Python worker's UTC ps token, not a wall-clock
/// string in the machine's current locale. Old zone-less dates are incomparable.
struct ProcessLifetime: Equatable {
    let pid: Int32
    let identity: String?

    static let prefix = "ps-utc-v1:"

    private var start: String? {
        guard let value = identity?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty, value.unicodeScalars.allSatisfy({ $0 == " " || !$0.properties.isWhitespace &&
                  ![.control, .format, .privateUse, .unassigned].contains($0.properties.generalCategory)
              }) else { return nil }
        if value.hasPrefix(Self.prefix) {
            let date = value.dropFirst(Self.prefix.count).split(separator: " ").joined(separator: " ")
            return date.isEmpty ? nil : Self.prefix + date
        }
        return value.contains(" ") ? nil : value
    }

    func same(_ previous: Self) -> Bool {
        guard let start else { return false }
        return pid == previous.pid && start == previous.start
    }

    func replaces(_ previous: Self) -> Bool {
        guard pid > 0, previous.pid > 0, let start else { return false }
        return pid != previous.pid || previous.start.map { start != $0 } == true
    }
}

enum RecoveryFailure: Error, Equatable {
    case lifetime, unknown, confirmed
}

enum RecoveryOutcome: String {
    case unknown, confirmed
}

enum RuntimeLifecycle {
    case detached, waiting, ready, fenced

    /// Only unresolved evidence requires a restart. A confirmed receipt can
    /// still block readiness without turning a disconnect into a warning.
    static func project(bound: Bool, verifiedReady: Bool, busy: Bool, evidence: RecoveryOutcome?) -> Self {
        if evidence == .unknown { return .fenced }
        guard bound else { return .detached }
        return verifiedReady && !busy && evidence == nil ? .ready : .waiting
    }
}

struct RecoveryRequest {
    let dispatchID = UUID()
    let lifetime: ProcessLifetime
    let identifier: String
}

struct RecoveryDocument {
    struct Entry {
        let id: String
        let method: String
        let requestID: String?
        var outcome: RecoveryOutcome
        var receipt: [String: Any]?

        var payload: [String: Any] {
            ["method": method, "requestId": requestID as Any, "outcome": outcome.rawValue, "receipt": receipt as Any]
        }
    }
    let lifetime: ProcessLifetime
    var requests: [Entry]
}

protocol RecoveryCodec {
    var exclusive: Bool { get }
    func decode(_ document: [String: Any]) throws -> RecoveryDocument
    func encode(_ document: RecoveryDocument) -> [String: Any]
}

/// A durable receipt is never a replay queue. A request is unknown before
/// dispatch; losing the worker or its reply cannot implicitly clear that fact.
final class RuntimeRecoveryJournal {
    let path: URL
    let codec: any RecoveryCodec
    // The legacy marker has no dispatch ID. Pin the published file so a
    // byte-identical replacement cannot reuse its inode, and keep the bytes
    // to detect an in-place edit. Only one reservation can be live.
    private var exclusiveOwner: (id: UUID, file: FileHandle, bytes: Data)?

    init(path: URL, codec: any RecoveryCodec) {
        self.path = path
        self.codec = codec
    }

    func read() throws -> RecoveryDocument? {
        guard let data = try BackendFiles.read(path) else { return nil }
        return try codec.decode(BackendFiles.json(data))
    }

    private func locked<T>(_ body: () throws -> T) throws -> T {
        try BackendFiles.withLock(at: path.appendingPathExtension("lock"), body)
    }

    private func write(_ document: RecoveryDocument, owner: UUID? = nil, exclusive: Bool = false) throws {
        if document.requests.isEmpty {
            try FileManager.default.removeItem(at: path)
            BackendFiles.syncDirectory(path.deletingLastPathComponent())
            exclusiveOwner = nil
            return
        }
        let data = try JSONSerialization.data(withJSONObject: codec.encode(document), options: [.sortedKeys])
        do { try BackendFiles.write(data, to: path, exclusive: exclusive) }
        catch let error as NSError where exclusive && error.domain == NSPOSIXErrorDomain && error.code == EEXIST {
            throw RecoveryFailure.unknown
        }
        if codec.exclusive, let owner {
            exclusiveOwner = (owner, try FileHandle(forReadingFrom: path), data)
        }
    }

    private func check(_ document: RecoveryDocument?, _ lifetime: ProcessLifetime, _ allowConfirmed: Bool) throws {
        guard let document else { return }
        guard lifetime.same(document.lifetime) else { throw RecoveryFailure.lifetime }
        if document.requests.contains(where: { $0.outcome == .unknown }) { throw RecoveryFailure.unknown }
        guard allowConfirmed else { throw RecoveryFailure.confirmed }
    }

    /// Only fresh identification, never a detach or a successful status read,
    /// can retire the unknown journal of a previous process lifetime.
    func prepare(_ lifetime: ProcessLifetime, allowConfirmed: Bool = false) throws {
        try locked {
            guard var document = try read() else { return }
            if lifetime.replaces(document.lifetime) {
                document.requests.removeAll()
                try write(document)
            } else {
                try check(document, lifetime, allowConfirmed)
            }
        }
    }

    func begin(
        _ lifetime: ProcessLifetime, method: String, requestID: String? = nil, allowConfirmed: Bool = false
    ) throws -> RecoveryRequest {
        try locked {
            let previous = codec.exclusive ? nil : try read()
            try check(previous, lifetime, allowConfirmed)
            var document = previous ?? RecoveryDocument(lifetime: lifetime, requests: [])
            let id = codec.exclusive ? method : UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
            document.requests.append(.init(id: id, method: method, requestID: requestID, outcome: .unknown))
            let request = RecoveryRequest(lifetime: document.lifetime, identifier: id)
            try write(document, owner: request.dispatchID, exclusive: codec.exclusive)
            return request
        }
    }

    private func ownedRow(_ request: RecoveryRequest) throws -> (RecoveryDocument, Int)? {
        guard let data = try BackendFiles.read(path) else { return nil }
        if codec.exclusive {
            var pinned = stat(), current = stat()
            guard let owner = exclusiveOwner, owner.id == request.dispatchID, owner.bytes == data,
                  fstat(owner.file.fileDescriptor, &pinned) == 0, lstat(path.path, &current) == 0,
                  pinned.st_dev == current.st_dev, pinned.st_ino == current.st_ino else { return nil }
        }
        let document = try codec.decode(BackendFiles.json(data))
        guard document.lifetime == request.lifetime,
              let index = document.requests.firstIndex(where: { $0.id == request.identifier }) else { return nil }
        return (document, index)
    }

    func current(_ request: RecoveryRequest, lifetime: ProcessLifetime) throws -> Bool {
        try locked {
            guard lifetime.same(request.lifetime) else { return false }
            return try ownedRow(request) != nil
        }
    }

    @discardableResult
    func finish(
        _ request: RecoveryRequest, outcome: RecoveryOutcome? = nil, receipt: [String: Any]? = nil
    ) throws -> Bool {
        try locked {
            guard let (original, index) = try ownedRow(request) else { return false }
            var document = original
            if let outcome {
                document.requests[index].outcome = outcome
                document.requests[index].receipt = receipt
            } else {
                document.requests.remove(at: index)
            }
            try write(document, owner: request.dispatchID)
            return true
        }
    }

    func requireClear(_ lifetime: ProcessLifetime) throws {
        try check(read(), lifetime, false)
    }

    func retireConfirmed(_ lifetime: ProcessLifetime) throws {
        try locked {
            guard var document = try read() else { return }
            try check(document, lifetime, true)
            document.requests.removeAll()
            try write(document)
        }
    }

    /// An active reservation is also encoded as unknown. Exclude only the
    /// row owned by this dispatch, never another marker with the same method.
    private func evidence(observing: ProcessLifetime?, excluding request: RecoveryRequest? = nil) throws
        -> (lifetime: ProcessLifetime, row: RecoveryDocument.Entry?)? {
        let document: RecoveryDocument
        let active: Int?
        if let request, let owned = try ownedRow(request) {
            (document, active) = owned
        } else {
            guard let stored = try read() else { return nil }
            (document, active) = (stored, nil)
        }
        guard observing?.replaces(document.lifetime) != true else { return nil }
        let rows = document.requests
        let unknown = rows.indices.first { $0 != active && rows[$0].outcome == .unknown }
        let index = unknown ?? rows.indices.last(where: { $0 != active })
        return (document.lifetime, index.map { rows[$0] })
    }

    func lifecycle(bound: ProcessLifetime?, verifiedReady: Bool, inFlight: RecoveryRequest?,
                   observing: ProcessLifetime? = nil) throws -> RuntimeLifecycle {
        // Only a detached observer may report a replacement. A bound session
        // must still match the journal, exactly as for requireClear.
        let active = inFlight.flatMap { bound?.same($0.lifetime) == true ? $0 : nil }
        let record = try evidence(observing: bound == nil ? observing : nil, excluding: active)
        if let bound, let record, !bound.same(record.lifetime) { throw RecoveryFailure.lifetime }
        // A present document still blocks readiness if its codec returned no rows.
        // Match requireClear's classification without inventing a receipt in describe.
        let outcome = record.map { $0.row?.outcome ?? .confirmed }
        return .project(bound: bound != nil, verifiedReady: verifiedReady, busy: inFlight != nil,
                        evidence: outcome)
    }

    func describe(observing: ProcessLifetime? = nil) throws -> [String: Any]? {
        guard let record = try evidence(observing: observing), let row = record.row else { return nil }
        var result = row.payload
        result["pid"] = record.lifetime.pid
        return result
    }
}
