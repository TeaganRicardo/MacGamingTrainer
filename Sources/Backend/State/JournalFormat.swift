#if canImport(CryptoKit)
import CryptoKit
#endif
import Foundation

/// Existing on-disk envelopes. Modules own the version, path, method names and
/// interpretation of receipts. The legacy exclusive format has no request ID.
/// An owned-mailbox journal may also read the version it replaced: those rows
/// have no mailbox key and so prove nothing. The next write uses its own version.
enum JournalFormat: RecoveryCodec, Sendable {
    case singleRequest(version: Int)
    case ownedMailboxRequest(version: Int, migratesRequest: Int? = nil, migratesOwnedRequest: Int? = nil)
    case receipts(version: Int)
    case ownedMailboxReceipts(version: Int, migratesReceipts: Int? = nil)
    /// The terminal result ledger retains unresolved completed effects beside new reservations.
    indirect case availableReceipts(version: Int, previous: JournalFormat, retainAcknowledged: Bool = false)

    var exclusive: Bool {
        switch self {
        case .singleRequest, .ownedMailboxRequest: return true
        case .receipts, .ownedMailboxReceipts, .availableReceipts: return false
        }
    }

    var supportsOwnedMailbox: Bool {
        switch self {
        case .ownedMailboxRequest, .ownedMailboxReceipts, .availableReceipts: return true
        case .singleRequest, .receipts: return false
        }
    }

    var retainsAcknowledgedReceipts: Bool {
        if case .availableReceipts(_, _, let retain) = self { return retain }
        return false
    }

    /// The previous version this format still reads.
    private var migratedVersion: Int? {
        switch self {
        case .ownedMailboxRequest(_, let previous, _), .ownedMailboxReceipts(_, let previous): return previous
        case .singleRequest, .receipts, .availableReceipts: return nil
        }
    }

    /// A previously keyed exclusive format retains its keys, but has no recorded proof context.
    private var migratedOwnedRequest: Int? {
        if case .ownedMailboxRequest(_, _, let previous) = self { return previous }
        return nil
    }

    func decode(_ document: [String: Any]) throws -> RecoveryDocument {
        guard let pid = BackendFiles.integer(document["pid"]).flatMap(Int32.init(exactly:)), pid > 0,
              document["identity"] is String || document["identity"] is NSNull else {
            throw BackendStorageError.malformed
        }
        let lifetime = ProcessLifetime(pid: pid, identity: document["identity"] as? String)
        let version = try BackendFiles.schemaVersion(document)
        if case .availableReceipts(let current, let previous, _) = self, version != current {
            return try previous.decode(document)
        }
        let rows: [RecoveryDocument.Entry]
        switch self {
        case .singleRequest(let current), .ownedMailboxRequest(let current, _, _):
            let legacy = document["schemaVersion"] == nil
            guard legacy || version == current || version == migratedVersion || version == migratedOwnedRequest else {
                throw BackendStorageError.unsupportedVersion(version)
            }
            let withMailbox = !legacy && supportsOwnedMailbox && (version == current || version == migratedOwnedRequest) && document["ownedMailbox"] != nil
            var keys: Set<String> = ["pid", "identity", "method"]
            if !legacy { keys.formUnion(["schemaVersion", "outcome", "receipt"]) }
            if withMailbox { keys.formUnion(["requestId", "ownedMailbox"]) }
            guard Set(document.keys) == keys, let method = document["method"] as? String, !method.isEmpty else {
                throw BackendStorageError.malformed
            }
            if legacy {
                rows = [.init(id: method, method: method, requestID: nil, outcome: .unknown)]
            } else {
                let receipt = document["receipt"] as? [String: Any]
                guard receipt != nil || document["receipt"] is NSNull,
                      let outcome = (document["outcome"] as? String).flatMap(RecoveryOutcome.init), !outcome.historical else {
                    throw BackendStorageError.malformed
                }
                var requestID = receipt?["requestId"] as? String
                var ownedMailbox: OwnedMailboxReceiptKey?
                if withMailbox {
                    requestID = document["requestId"] as? String
                    ownedMailbox = document["ownedMailbox"].flatMap {
                        OwnedMailboxReceiptKey(storedGeneration: $0, requestID: requestID,
                                               allowsProofContext: version == current && migratedOwnedRequest != nil)
                    }
                    guard ownedMailbox != nil else { throw BackendStorageError.malformed }
                }
                rows = [.init(id: method, method: method, requestID: requestID,
                              outcome: outcome, receipt: receipt, ownedMailbox: ownedMailbox)]
            }
        case .receipts(let current), .ownedMailboxReceipts(let current, _), .availableReceipts(let current, _, _):
            guard version == current || version == migratedVersion else {
                throw BackendStorageError.unsupportedVersion(version)
            }
            guard Set(document.keys) == ["schemaVersion", "pid", "identity", "requests"],
                  let requests = document["requests"] as? [[String: Any]], !requests.isEmpty else {
                throw BackendStorageError.malformed
            }
            var ids = Set<String>()
            let allowsProofContext: Bool
            if case .availableReceipts = self { allowsProofContext = true }
            else { allowsProofContext = false }
            rows = try requests.map { row in
                var fields: Set<String> = ["id", "method", "requestId", "outcome", "receipt"]
                let withMailbox = supportsOwnedMailbox && version == current && row["ownedMailbox"] != nil
                if withMailbox { fields.insert("ownedMailbox") }
                guard let outcome = (row["outcome"] as? String).flatMap(RecoveryOutcome.init) else {
                    throw BackendStorageError.malformed
                }
                if retainsAcknowledgedReceipts && withMailbox && (outcome == .confirmed || outcome.historical) {
                    fields.insert("proofDigest")
                    var proof = row
                    guard let expected = proof.removeValue(forKey: "proofDigest") as? String,
                          try Self.proofDigest(proof, lifetime: lifetime) == expected else {
                        throw BackendStorageError.malformed
                    }
                }
                guard Set(row.keys) == fields,
                      let id = row["id"] as? String, !id.isEmpty, ids.insert(id).inserted,
                      let method = row["method"] as? String, !method.isEmpty,
                      row["requestId"] is String || row["requestId"] is NSNull,
                      row["receipt"] is [String: Any] || row["receipt"] is NSNull else {
                    throw BackendStorageError.malformed
                }
                let requestID = row["requestId"] as? String
                let ownedMailbox: OwnedMailboxReceiptKey?
                if withMailbox {
                    guard let stored = row["ownedMailbox"],
                          let key = OwnedMailboxReceiptKey(storedGeneration: stored,
                                                         requestID: requestID,
                                                         allowsProofContext: allowsProofContext) else {
                        throw BackendStorageError.malformed
                    }
                    ownedMailbox = key
                } else { ownedMailbox = nil }
                let receipt = row["receipt"] as? [String: Any]
                guard !outcome.historical || (retainsAcknowledgedReceipts && withMailbox &&
                    lifetime.nativeReceiptStartToken != nil &&
                    (outcome == .settled ? receipt?.isEmpty == false : receipt == nil)) else {
                    throw BackendStorageError.malformed
                }
                return .init(id: id, method: method, requestID: requestID,
                             outcome: outcome, receipt: receipt, ownedMailbox: ownedMailbox)
            }
        }
        guard rows.filter({ $0.outcome.historical }).count <= 1 else { throw BackendStorageError.malformed }
        return RecoveryDocument(lifetime: lifetime, requests: rows)
    }

    /// Once the ticket is ACKed there is no longer a native copy to compare
    /// with. Detect storage corruption of the exact key, lifetime or proof
    /// as one unit. This checksum is not a signature or an admission token.
    private static func proofDigest(_ row: [String: Any], lifetime: ProcessLifetime) throws -> String {
        let body: [String: Any] = ["pid": lifetime.pid, "identity": lifetime.identity as Any, "request": row]
        let bytes = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        return Data(SHA256.hash(data: bytes)).base64EncodedString()
    }

    func encode(_ document: RecoveryDocument) throws -> [String: Any] {
        var raw: [String: Any] = ["pid": document.lifetime.pid, "identity": document.lifetime.identity as Any]
        switch self {
        case .singleRequest(let version), .ownedMailboxRequest(let version, _, _):
            let row = document.requests[0]
            let ownedMailbox = supportsOwnedMailbox ? row.ownedMailbox : nil
            raw["method"] = row.method
            if row.outcome != .unknown || row.receipt != nil || ownedMailbox != nil {
                raw["schemaVersion"] = version
                raw["outcome"] = row.outcome.rawValue
                raw["receipt"] = row.receipt as Any
                if let owned = ownedMailbox {
                    raw["requestId"] = row.requestID as Any
                    raw["ownedMailbox"] = owned.storedGeneration
                }
            }
        case .receipts(let version), .ownedMailboxReceipts(let version, _), .availableReceipts(let version, _, _):
            raw["schemaVersion"] = version
            raw["requests"] = try document.requests.map { row in
                var value = row.payload
                value["id"] = row.id
                if supportsOwnedMailbox { value["ownedMailbox"] = row.ownedMailbox?.storedGeneration }
                if retainsAcknowledgedReceipts && row.ownedMailbox != nil && (row.outcome == .confirmed || row.outcome.historical) {
                    value["proofDigest"] = try Self.proofDigest(value, lifetime: document.lifetime)
                }
                return value
            }
        }
        return raw
    }
}
