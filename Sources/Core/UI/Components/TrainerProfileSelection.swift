import Foundation

package struct TrainerProfileEntry: Identifiable, Equatable, Decodable {
    package let id: String
    package let name: String
    package let updatedAt: String
    package let newerSchemaVersion: String?
    package let newerPayloadVersion: String?
    package let revision: String?

    private enum CodingKeys: String, CodingKey {
        case id, name, updatedAt, newerSchemaVersion, newerPayloadVersion, revision
    }

    package init(id: String, name: String, updatedAt: String,
                 newerSchemaVersion: String? = nil, newerPayloadVersion: String? = nil, revision: String? = nil) {
        self.id = id
        self.name = name
        self.updatedAt = updatedAt
        self.newerSchemaVersion = newerSchemaVersion
        self.newerPayloadVersion = newerPayloadVersion
        self.revision = revision
    }

    package init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let decodedName = try container.decode(String.self, forKey: .name)
        let decodedID = try container.decodeIfPresent(String.self, forKey: .id)
        self.name = decodedName
        if let decodedID, !decodedID.isEmpty {
            self.id = decodedID
        } else {
            self.id = decodedName
        }
        self.updatedAt = try container.decodeIfPresent(String.self, forKey: .updatedAt) ?? ""
        newerSchemaVersion = try container.decodeIfPresent(String.self, forKey: .newerSchemaVersion)
        newerPayloadVersion = try container.decodeIfPresent(String.self, forKey: .newerPayloadVersion)
        revision = try container.decodeIfPresent(String.self, forKey: .revision)
    }

    package init(wire: BackendProfileEntry) {
        self.init(id: wire.id.isEmpty ? wire.name : wire.id, name: wire.name, updatedAt: wire.updatedAt,
                  newerSchemaVersion: wire.newerSchemaVersion, newerPayloadVersion: wire.newerPayloadVersion,
                  revision: wire.revision)
    }

    // Old inventories may use the name itself as the ID. Neither a picker tag
    // nor a pending action may fold two different UTF-8 spellings together.
    var pickerID: Data { Data(id.utf8) }

    package static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id.utf8.elementsEqual(rhs.id.utf8) && lhs.name.utf8.elementsEqual(rhs.name.utf8)
            && lhs.updatedAt == rhs.updatedAt && lhs.newerSchemaVersion == rhs.newerSchemaVersion
            && lhs.newerPayloadVersion == rhs.newerPayloadVersion && lhs.revision == rhs.revision
    }

    /// The name, and when it was saved on the player's own clock. Workers report UTC.
    package func title(in language: TrainerPresentationLanguage, timeZone: TimeZone = .current) -> String {
        guard !updatedAt.isEmpty else { return name }
        guard let saved = try? Date(updatedAt, strategy: .iso8601) else { return "\(name) · \(updatedAt)" }
        var style = Date.FormatStyle(date: .abbreviated, time: .shortened, locale: Locale(identifier: language.rawValue))
        style.timeZone = timeZone
        return "\(name) · \(saved.formatted(style))"
    }
    var isNewer: Bool { newerSchemaVersion != nil || newerPayloadVersion != nil }
    var conditionalRevision: String? { revision.flatMap { BackendProfileRevision.isRevision($0) ? $0 : nil } }
}

/// Explicitly advertised even when the inventory is empty. Missing on older Workers.
package struct TrainerProfileInventory {
    let entries: [TrainerProfileEntry]
    let revisionProtection: Bool
}

package enum TrainerNewerProfileAction: String {
    case export, copy, delete

    package func parameters(id: String, name: String?, expectedRevision: String? = nil) -> [String: Any] {
        var values: [String: Any] = ["action": rawValue, "profileId": id]
        if let name { values["name"] = name }
        if let expectedRevision { values["expectedProfileRevision"] = expectedRevision }
        if self != .export { values["profileRevisionProtection"] = true }
        return values
    }
}

/// The draft is independent of the selected stored profile. A save's own
/// acknowledgement and refreshed inventory must agree before selecting its name.
struct TrainerProfileSelection {
    struct SaveRequest: Equatable {
        let id = UUID()
        let name: String
    }

    private(set) var draftID = UUID()
    var draftName = "" {
        didSet {
            if !draftName.utf8.elementsEqual(oldValue.utf8) { draftID = UUID() }
        }
    }
    var selectedID = Data()
    private(set) var pendingSave: SaveRequest?
    private(set) var savedNameToSelect: String?

    var trimmedName: String { BackendProfileName.trimmed(draftName) }
    var saving: Bool { pendingSave != nil }

    mutating func beginSave(for draft: UUID) -> SaveRequest? {
        guard draft == draftID, !saving, !trimmedName.isEmpty else { return nil }
        let request = SaveRequest(name: trimmedName)
        pendingSave = request
        savedNameToSelect = nil
        return request
    }

    mutating func completeSave(_ request: SaveRequest, succeeded: Bool) {
        guard pendingSave == request else { return }
        pendingSave = nil
        savedNameToSelect = succeeded ? request.name : nil
    }

    mutating func invalidateSave() {
        pendingSave = nil
        savedNameToSelect = nil
    }

    /// The profile that the typed name would overwrite. The Worker itself refuses to replace a newer one.
    static func replacedEntry(named name: String, in entries: [TrainerProfileEntry]) -> TrainerProfileEntry? {
        entries.first { !$0.isNewer && $0.name.utf8.elementsEqual(name.utf8) }
    }

    func replacedEntry(in entries: [TrainerProfileEntry]) -> TrainerProfileEntry? {
        Self.replacedEntry(named: trimmedName, in: entries)
    }

    func selectedEntry(in entries: [TrainerProfileEntry]) -> TrainerProfileEntry? {
        entries.first { $0.id.utf8.elementsEqual(selectedID) }
    }

    mutating func reconcile(_ entries: [TrainerProfileEntry]) {
        // Swift String equality merges canonically equivalent names. The
        // backend stores their UTF-8 spellings as distinct existing profiles.
        if let savedNameToSelect,
           let saved = entries.first(where: { $0.name.utf8.elementsEqual(savedNameToSelect.utf8) }) {
            selectedID = saved.pickerID
            self.savedNameToSelect = nil
        }
        if selectedEntry(in: entries) == nil { selectedID = entries.first?.pickerID ?? Data() }
    }
}
