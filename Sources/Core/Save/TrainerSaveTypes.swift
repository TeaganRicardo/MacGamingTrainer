import Foundation

/// Project only the fields needed for presentation. Future fields remain in
/// the validated receipt; a bad optional row value doesn't invalidate others.
private enum SaveObservationRow {
    case wire(BackendFields)
    case legacy([String: Any])

    private func scalar<T>(_ key: String, _ decode: (BackendValue) -> T?) -> T? {
        switch self {
        case .wire(let fields): return fields[key].flatMap(decode)
        case .legacy(let fields): return fields[key] as? T
        }
    }

    func string(_ key: String) -> String? {
        scalar(key) { if case .string(let value) = $0 { return value }; return nil }
    }

    func strings(_ key: String) -> [String]? {
        scalar(key) {
            guard case .array(let array) = $0 else { return nil }
            let strings = array.compactMap { field -> String? in
                if case .string(let value) = field { return value }
                return nil
            }
            return strings.count == array.count ? strings : nil
        }
    }

    func integer(_ key: String) -> Int? {
        scalar(key) { value in
            switch value {
            case .integer(let n): return Int(exactly: n)
            case .unsigned(let n): return Int(exactly: n)
            // Keep the old presentation-only cast for legacy numeric kinds.
            case .real, .decimal, .bool: return Self.legacyNumber(value).flatMap { $0 as? Int }
            default: return nil
            }
        }
    }

    func bool(_ key: String) -> Bool? {
        scalar(key) { value in
            switch value {
            case .bool(let flag): return flag
            case .integer, .unsigned, .real, .decimal: return Self.legacyNumber(value).flatMap { $0 as? Bool }
            default: return nil
            }
        }
    }

    // Some historical display rows used a numeric flag or an integral float.
    // Mirror the old scalar cast without rebuilding a Foundation dictionary.
    private static func legacyNumber(_ value: BackendValue) -> NSNumber? {
        switch value {
        case .bool(let n): return NSNumber(value: n)
        case .integer(let n): return NSNumber(value: n)
        case .unsigned(let n): return NSNumber(value: n)
        case .real(let n): return NSNumber(value: n)
        case .decimal(let n): return NSDecimalNumber(decimal: n)
        default: return nil
        }
    }

    func objectRows(_ key: String) -> [String: Self] {
        switch self {
        case .wire(let fields):
            guard case .object(let rows) = fields[key] else { return [:] }
            return rows.compactMapValues { if case .object(let row) = $0 { return .wire(row) }; return nil }
        case .legacy(let fields):
            guard let rows = fields[key] as? [String: Any] else { return [:] }
            return rows.compactMapValues { ($0 as? [String: Any]).map(Self.legacy) }
        }
    }
}

struct TrainerSaveSnapshotPresentation: Equatable {
    let name: String
    let details: [String]

    fileprivate init?(_ row: SaveObservationRow) {
        guard let name = row.string("name"), !name.isEmpty else { return nil }
        self.name = name
        self.details = row.strings("details") ?? []
    }
}

package struct TrainerSaveSnapshot: Identifiable, Equatable {
    package let id: String
    let name: String
    let createdAt: String
    let fileCount: Int
    let origin: String
    let protected: Bool
    let retentionEligible: Bool
    let storageBytes: Int?
    let nameDetails: [String]
    let automaticName: Bool
    let localizedPresentation: [String: TrainerSaveSnapshotPresentation]
    let hot: Bool
    let path: String
    let valid: Bool
    let newerSchemaVersion: String?
    let error: String

    init?(row: [String: Any]) { self.init(.legacy(row)) }

    init?(wire: BackendFields) { self.init(.wire(wire)) }

    private init?(_ row: SaveObservationRow) {
        guard let id = row.string("id"),
              let name = row.string("name") else { return nil }
        self.id = id
        self.name = name
        self.createdAt = row.string("createdAt") ?? ""
        self.fileCount = row.integer("fileCount") ?? 0
        self.origin = row.string("origin") ?? "unclassified"
        self.protected = row.bool("protected") ?? true
        self.retentionEligible = row.bool("retentionEligible") ?? false
        self.storageBytes = row.integer("storageBytes")
        self.nameDetails = row.strings("nameDetails") ?? []
        self.automaticName = row.bool("automaticName") ?? false
        self.localizedPresentation = row.objectRows("localizedPresentation")
            .compactMapValues(TrainerSaveSnapshotPresentation.init)
        self.hot = row.bool("hot") ?? false
        self.path = row.string("path") ?? ""
        self.valid = row.bool("valid") ?? false
        self.newerSchemaVersion = row.string("newerSchemaVersion")
        self.error = row.string("error") ?? ""
    }

    func displayName(for languageCode: String) -> String {
        guard automaticName,
              let localized = localizedPresentation[languageCode] else {
            return name
        }
        return localized.name
    }

    func displayDetails(for languageCode: String) -> [String] {
        localizedPresentation[languageCode]?.details ?? nameDetails
    }
}

struct TrainerPendingRestore: Equatable {
    let snapshotID: String?
    let preserveCurrent: Bool?
    let stagedAt: String
    let indeterminate: Bool
    let canRetryWhileRunning: Bool
    /// A later version queued it; only that version can apply or cancel it.
    let newerSchemaVersion: String?
    /// The record itself could not be read, so nothing else is known about it.
    let unreadable: Bool
    /// The restore is still queued, but its backup cannot be read or verified.
    let backupUnavailable: Bool
    // A missing backup can be replaced by another choice. An unknown claim or
    // an unreadable queue must be resolved before choosing another restore.
    var blocksRestore: Bool { indeterminate || unreadable || newerSchemaVersion != nil }
    var needsAttention: Bool { blocksRestore || backupUnavailable }

    init?(row: [String: Any]) { self.init(.legacy(row)) }

    init?(wire: BackendFields) { self.init(.wire(wire)) }

    private init?(_ row: SaveObservationRow) {
        let indeterminate = row.bool("indeterminate") ?? false
        self.indeterminate = indeterminate
        self.canRetryWhileRunning = !indeterminate && (row.bool("canRetryWhileRunning") == true)
        self.snapshotID = row.string("snapshotId")
        self.preserveCurrent = row.bool("preserveCurrent")
        self.stagedAt = row.string("stagedAt") ?? ""
        self.newerSchemaVersion = row.string("newerSchemaVersion")
        self.unreadable = row.bool("unreadable") ?? false
        self.backupUnavailable = row.bool("unavailable") ?? false
        guard indeterminate || unreadable || newerSchemaVersion != nil || (snapshotID != nil && preserveCurrent != nil) else { return nil }
    }
}

struct TrainerSaveRetention: Equatable {
    let maxCount: Int
    let maxBytes: Int
    let overBudget: Bool
    let warning: String
    let policyValid: Bool
    var writtenByNewerVersion: Bool { warning == "policy_newer" }

    init?(row: [String: Any]) { self.init(.legacy(row)) }

    init?(wire: BackendFields) { self.init(.wire(wire)) }

    private init?(_ row: SaveObservationRow) {
        guard let count = row.integer("maxCount"), let bytes = row.integer("maxBytes"),
              count > 0, bytes > 0 else { return nil }
        maxCount = count
        maxBytes = bytes
        overBudget = row.bool("overBudget") ?? false
        warning = row.string("warning") ?? ""
        policyValid = row.bool("policyValid") ?? false
    }
}

struct TrainerSaveLeftover: Identifiable, Equatable {
    let name: String
    let kind: String
    let path: String
    let storageBytes: Int?
    var id: String { name }

    init?(wire: BackendFields) {
        let row = SaveObservationRow.wire(wire)
        guard let name = row.string("name"), !name.isEmpty, let kind = row.string("kind") else { return nil }
        self.name = name
        self.kind = kind
        path = row.string("path") ?? ""
        storageBytes = row.integer("storageBytes")
    }
}

struct TrainerSaveStorageUsage: Equatable {
    let snapshotCount: Int
    let snapshotBytes: Int
    let automaticCount: Int
    let automaticBytes: Int
    let protectedCount: Int
    let protectedBytes: Int
    let recoveryCount: Int
    let recoveryBytes: Int
    let interruptedCount: Int
    let interruptedBytes: Int
    let unknownSizes: Int

    init(row: [String: Any]) { self.init(.legacy(row)) }

    init(wire: BackendFields) { self.init(.wire(wire)) }

    private init(_ row: SaveObservationRow) {
        snapshotCount = row.integer("snapshotCount") ?? 0
        snapshotBytes = row.integer("snapshotBytes") ?? 0
        automaticCount = row.integer("automaticCount") ?? 0
        automaticBytes = row.integer("automaticBytes") ?? 0
        protectedCount = row.integer("protectedCount") ?? 0
        protectedBytes = row.integer("protectedBytes") ?? 0
        recoveryCount = row.integer("recoveryCount") ?? 0
        recoveryBytes = row.integer("recoveryBytes") ?? 0
        interruptedCount = row.integer("interruptedCount") ?? 0
        interruptedBytes = row.integer("interruptedBytes") ?? 0
        unknownSizes = (row.integer("unknownSnapshotSizes") ?? 0) + (row.integer("unknownRecoverySizes") ?? 0)
            + (row.integer("unknownInterruptedSizes") ?? 0)
    }
}
