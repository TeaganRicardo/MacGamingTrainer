import Foundation

/// The editor requires byte-exact equality, not a separate recursive codec.
package struct TrainerSaveEditorJSONValue: Equatable, Decodable {
    let wire: BackendValue
    private init(_ wire: BackendValue) { self.wire = wire }

    package static let null = Self(.null)
    package static func int(_ value: Int) -> Self { .init(.integer(Int64(value))) }
    package static func == (lhs: Self, rhs: Self) -> Bool { lhs.wire.sameWireIdentity(as: rhs.wire) }
    package init?(any raw: Any?) {
        guard let value = try? BackendValue(raw ?? NSNull()) else { return nil }
        self.init(value)
    }
    package init(from decoder: Decoder) throws { self.init(try BackendValue(from: decoder)) }

    package var anyObject: Any { wire.foundation(exactIntegers: true) }
    package var scalarText: String? {
        switch wire {
        case .integer(let value): String(value)
        case .unsigned(let value): String(value)
        case .real(let value): TrainerJSONNumericInput.numberText(value)
        case .string(let value): value
        default: nil
        }
    }
    var object: [String: Self]? {
        guard case .object(let fields) = wire else { return nil }
        return fields.mapValues(Self.init)
    }
    package var jsonText: String { TrainerJSONNumericInput.jsonText(from: anyObject, preserveRealKind: true) }
    /// Text that only the same wire value has: its kind, and its exact bytes or bits.
    package var exactKey: String {
        func key(_ value: BackendValue) -> String {
            switch value {
            case .null: "n;"
            case .bool(let flag): flag ? "t;" : "f;"
            case .integer(let number): "i\(number);"
            case .unsigned(let number): "u\(number);"
            case .real(let number): "r\(number.bitPattern);"
            case .decimal(let number): "d\(number);"
            case .wide(let digits): "w" + digits + ";"
            case .string(let text): "s\(text.utf8.count);" + text
            case .array(let items): "a\(items.count);" + items.map(key).joined()
            case .object(let fields):
                "o\(fields.count);" + fields.map { key(.string($0.key)) + key($0.value) }
                    .sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }.joined()
            }
        }
        return key(wire)
    }
    package static func parseJSON(_ text: String) -> Self? {
        guard TrainerJSONNumericInput.jsonObject(from: text) != nil,
              let raw = try? TrainerJSON.object(with: Data(text.utf8)) else { return nil }
        return Self(any: raw)
    }
}

package struct TrainerSaveEditorFileIdentity: Decodable, Equatable {
    package let rootId: String
    package let relativePath: String
    package var id: String { rootId + "/" + relativePath }
    package var dictionary: [String: String] { ["rootId": rootId, "relativePath": relativePath] }
}

package struct TrainerSaveEditorFile: Decodable, Identifiable, Equatable {
    package let rootId: String
    package let relativePath: String
    package let label: String?
    package let profile: String?
    package let variant: String?

    package var id: String { rootId + "/" + relativePath }
    package var identity: [String: String] { ["rootId": rootId, "relativePath": relativePath] }
    package var displayLabel: String {
        if let label, !label.isEmpty { return label }
        if let profile, !profile.isEmpty { return profile + " · " + id }
        return id
    }
}

package struct TrainerSaveEditorSource: Decodable, Equatable {
    package let kind: String
    package let snapshotId: String?
    package let rootId: String
    package let relativePath: String
    package var id: String { rootId + "/" + relativePath }
}

package struct TrainerSaveEditorDomain: Decodable, Identifiable, Equatable, Hashable {
    package let id: String
    package let title: String
}

/// Navigation is an opaque Worker-defined JSON value. Keep its exact wire
/// kinds and UTF-8 identity rather than re-encoding it through Codable/Double.
package struct TrainerSaveEditorNavigation: Equatable, Decodable {
    let value: BackendValue

    package init(from decoder: Decoder) throws { value = try BackendValue(from: decoder) }

    package var parameter: Any { value.foundation(exactIntegers: true) }

    package static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.value.sameWireIdentity(as: rhs.value)
    }
}

package struct TrainerSaveEditorBreadcrumb: Equatable, Decodable {
    package let title: String
    package let navigation: TrainerSaveEditorNavigation?
}

package struct TrainerSaveEditorChoice: Decodable, Equatable {
    package let value: TrainerSaveEditorJSONValue
    package let name: String
    package let descriptions: [String: String]?
    /// Its exact value. A list can come back in another order.
    package var id: String { value.exactKey }
}

package struct TrainerSaveEditorConstraints: Decodable, Equatable {
    package let min: Double?
    package let max: Double?
}

package struct TrainerSaveEditorRow: Decodable, Identifiable, Equatable {
    package let id: String
    package let baselineGeneration: String
    package let domain: String
    package let name: String
    package let englishName: String
    package let group: String
    package let groupId: String
    package let owner: String
    package let ownerId: String
    package let valueType: String
    package let value: TrainerSaveEditorJSONValue?
    package let displayValue: String
    package let editable: Bool
    package let operations: [String]
    package let relativePercentBasis: String?
    package var percentField: TrainerPercentField? {
        guard let basis = relativePercentBasis, valueType == "number",
              let min = constraints?.min, let max = constraints?.max,
              let low = Decimal(string: String(min), locale: Locale(identifier: "en_US_POSIX")),
              let high = Decimal(string: String(max), locale: Locale(identifier: "en_US_POSIX")) else { return nil }
        return .init(.relativeScale, encodedAs: .factor, basis: basis, percent: (low * 100)...(high * 100))
    }
    package func editorText(_ value: TrainerSaveEditorJSONValue?) -> String? {
        if let percentField {
            switch value?.wire {
            case let .integer(number)?: return percentField.display(Double(number))
            case let .unsigned(number)?: return percentField.display(Double(number))
            case let .real(number)?: return percentField.display(number)
            default: break
            }
        }
        return value?.scalarText
    }
    /// Text that belongs to the Worker: Core edits it and returns it unread.
    package var typedText: Bool { valueType == TrainerSaveEditorContract.typedText }
    /// What the text sheet opens with, from the staged value if there is one.
    package func sheetText(_ staged: TrainerSaveEditorJSONValue?) -> String {
        guard typedText else { return (staged ?? value ?? .null).jsonText }
        for case .string(let text)? in [staged?.wire, value?.wire] { return text }
        return ""
    }
    package let choices: [TrainerSaveEditorChoice]
    package let constraints: TrainerSaveEditorConstraints?
    package let warning: String?
    package struct Content: Decodable, Equatable {
        package let speaker: String
        package let text: String
    }
    package let content: [Content]?
    package struct AppendDefaults: Decodable, Equatable {
        package let key: TrainerSaveEditorJSONValue
        package let value: TrainerSaveEditorJSONValue
    }
    package let appendDefaults: AppendDefaults?
    package struct RowAction: Decodable, Equatable {
        package let title: String
        package let operation: String
        package let value: TrainerSaveEditorJSONValue?

        private enum CodingKeys: String, CodingKey { case title, operation, value }
        package init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            title = try fields.decode(String.self, forKey: .title)
            operation = try fields.decode(String.self, forKey: .operation)
            // Unlike a hidden row reading, a row action's explicit null is
            // a real parameter and must not become an omitted parameter.
            value = fields.contains(.value) ? try fields.decode(TrainerSaveEditorJSONValue.self, forKey: .value) : nil
        }
    }
    package let rowAction: RowAction?
    package let hasDetail: Bool?
    package let navigation: TrainerSaveEditorNavigation?
    package var byteID: Data { Data(id.utf8) }

    /// The page and its groups are keyed by opaque Worker bytes, not Swift
    /// String's canonical-equivalence relation.
    func samePageRow(as other: Self) -> Bool {
        self == other && id.utf8.elementsEqual(other.id.utf8)
            && domain.utf8.elementsEqual(other.domain.utf8)
            && baselineGeneration.utf8.elementsEqual(other.baselineGeneration.utf8)
            && ownerId.utf8.elementsEqual(other.ownerId.utf8)
            && groupId.utf8.elementsEqual(other.groupId.utf8)
    }
}

package struct TrainerSaveEditorReview: Decodable, Equatable {
    package struct ValidationError: Decodable, Equatable {
        package let presentation: String
        package let arguments: [String]
    }

    package struct Effect: Decodable, Identifiable, Equatable {
        package let id: String
        package let name: String
        package let before: String
        package let after: String
        package var byteID: Data { Data(id.utf8) }

        package static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.byteID == rhs.byteID && lhs.name == rhs.name
                && lhs.before == rhs.before && lhs.after == rhs.after
        }
    }

    package struct Action: Decodable, Identifiable, Equatable {
        package let id: String
        package let name: String
        package let before: String
        package let after: String
        package let operation: String
        package let valueType: String
        package let value: TrainerSaveEditorJSONValue?
        package let effects: [Effect]
        package var byteID: Data { Data(id.utf8) }
    }

    package let baselineGeneration: String
    package let actions: [Action]
    package let count: Int
    package let effectCount: Int
    package let validationError: ValidationError?

    package static let empty = Self(baselineGeneration: "", actions: [], count: 0, effectCount: 0, validationError: nil)
}

package struct TrainerSaveEditorReceipt: Decodable, Equatable {
    package struct DisplayChange: Decodable, Identifiable, Equatable {
        package let id, name, displayValue: String
    }

    package let workspaceId: String
    package let baselineGeneration: String
    package let applied: Bool
    package let verified: Bool
    package let displayChanges: [DisplayChange]?
    package let installedSHA256: String
    package let hot: Bool?
    package let runtimeReloaded: Bool?
    package let previousSnapshotId: String?
    package let target: TrainerSaveEditorFileIdentity
    package let maintenanceWarning: String?
    package let namingWarning: String?
    package let continuousDraftEntryIds: [String]?
}

package struct TrainerSaveEditorRetiredDraft: Identifiable, Equatable {
    package let entryID: String
    package let name: String
    package let text: String
    package var id: Data { Data(entryID.utf8) }
    package static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id && lhs.name == rhs.name && lhs.text.utf8.elementsEqual(rhs.text.utf8)
    }
}
