import Foundation

/// Existing on-disk envelopes. Modules own the version, path, method names and
/// interpretation of receipts. The legacy exclusive format has no request ID.
/// An owned-mailbox journal may also read the `receipts` envelope of the
/// version it replaced: those rows have no mailbox key and so prove nothing.
enum JournalFormat: RecoveryCodec {
    case singleRequest(version: Int)
    case receipts(version: Int)
    case ownedMailboxReceipts(version: Int, migratesReceipts: Int? = nil)

    var exclusive: Bool {
        if case .singleRequest = self { return true }
        return false
    }

    var supportsOwnedMailbox: Bool {
        if case .ownedMailboxReceipts = self { return true }
        return false
    }

    /// The previous `receipts` version this format reads; the next write uses its own.
    private var migratedVersion: Int? {
        if case .ownedMailboxReceipts(_, let previous) = self { return previous }
        return nil
    }

    func decode(_ document: [String: Any]) throws -> RecoveryDocument {
        guard let pid = BackendFiles.integer(document["pid"]).flatMap(Int32.init(exactly:)), pid > 0,
              document["identity"] is String || document["identity"] is NSNull else {
            throw BackendStorageError.malformed
        }
        let lifetime = ProcessLifetime(pid: pid, identity: document["identity"] as? String)
        let version = try BackendFiles.schemaVersion(document)
        let rows: [RecoveryDocument.Entry]
        switch self {
        case .singleRequest(let current):
            let legacy = document["schemaVersion"] == nil
            guard legacy || version == current else { throw BackendStorageError.unsupportedVersion(version) }
            let keys: Set<String> = legacy ? ["pid", "identity", "method"]
                : ["pid", "identity", "method", "schemaVersion", "outcome", "receipt"]
            guard Set(document.keys) == keys, let method = document["method"] as? String, !method.isEmpty else {
                throw BackendStorageError.malformed
            }
            if legacy {
                rows = [.init(id: method, method: method, requestID: nil, outcome: .unknown)]
            } else {
                let receipt = document["receipt"] as? [String: Any]
                guard receipt != nil || document["receipt"] is NSNull,
                      let outcome = (document["outcome"] as? String).flatMap(RecoveryOutcome.init) else {
                    throw BackendStorageError.malformed
                }
                rows = [.init(id: method, method: method, requestID: receipt?["requestId"] as? String,
                              outcome: outcome, receipt: receipt)]
            }
        case .receipts(let current), .ownedMailboxReceipts(let current, _):
            guard version == current || version == migratedVersion else {
                throw BackendStorageError.unsupportedVersion(version)
            }
            guard Set(document.keys) == ["schemaVersion", "pid", "identity", "requests"],
                  let requests = document["requests"] as? [[String: Any]], !requests.isEmpty else {
                throw BackendStorageError.malformed
            }
            var ids = Set<String>()
            rows = try requests.map { row in
                let fields: Set<String> = ["id", "method", "requestId", "outcome", "receipt"]
                let withMailbox = supportsOwnedMailbox && version == current && row["ownedMailbox"] != nil
                guard Set(row.keys) == (withMailbox ? fields.union(["ownedMailbox"]) : fields),
                      let id = row["id"] as? String, !id.isEmpty, ids.insert(id).inserted,
                      let method = row["method"] as? String, !method.isEmpty,
                      row["requestId"] is String || row["requestId"] is NSNull,
                      row["receipt"] is [String: Any] || row["receipt"] is NSNull,
                      let outcome = (row["outcome"] as? String).flatMap(RecoveryOutcome.init) else {
                    throw BackendStorageError.malformed
                }
                let requestID = row["requestId"] as? String
                let ownedMailbox: OwnedMailboxReceiptKey?
                if withMailbox {
                    guard let stored = row["ownedMailbox"],
                          let key = OwnedMailboxReceiptKey(storedGeneration: stored,
                                                         requestID: requestID) else {
                        throw BackendStorageError.malformed
                    }
                    ownedMailbox = key
                } else { ownedMailbox = nil }
                return .init(id: id, method: method, requestID: requestID,
                             outcome: outcome, receipt: row["receipt"] as? [String: Any], ownedMailbox: ownedMailbox)
            }
        }
        return RecoveryDocument(lifetime: lifetime, requests: rows)
    }

    func encode(_ document: RecoveryDocument) -> [String: Any] {
        var raw: [String: Any] = ["pid": document.lifetime.pid, "identity": document.lifetime.identity as Any]
        switch self {
        case .singleRequest(let version):
            let row = document.requests[0]
            raw["method"] = row.method
            if row.outcome != .unknown || row.receipt != nil {
                raw["schemaVersion"] = version
                raw["outcome"] = row.outcome.rawValue
                raw["receipt"] = row.receipt as Any
            }
        case .receipts(let version), .ownedMailboxReceipts(let version, _):
            raw["schemaVersion"] = version
            raw["requests"] = document.requests.map { row in
                var value = row.payload
                value["id"] = row.id
                if supportsOwnedMailbox { value["ownedMailbox"] = row.ownedMailbox?.storedGeneration }
                return value
            }
        }
        return raw
    }
}
