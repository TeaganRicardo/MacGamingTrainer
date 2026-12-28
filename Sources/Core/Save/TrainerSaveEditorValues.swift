import CoreFoundation
import Foundation

package enum TrainerSaveEditorJSONValue: Equatable, Decodable {
    case null
    case bool(Bool)
    case int(Int)
    case uint(UInt64)
    case double(Double)
    case string(String)
    case array([TrainerSaveEditorJSONValue])
    case object([String: TrainerSaveEditorJSONValue])

    package static func == (lhs: Self, rhs: Self) -> Bool {
        switch (lhs, rhs) {
        case (.null, .null): return true
        case (.bool(let l), .bool(let r)): return l == r
        case (.int(let l), .int(let r)): return l == r
        case (.uint(let l), .uint(let r)): return l == r
        case (.double(let l), .double(let r)): return l.bitPattern == r.bitPattern
        case (.string(let l), .string(let r)): return l.utf8.elementsEqual(r.utf8)
        case (.array(let l), .array(let r)): return l == r
        case (.object(let l), .object(let r)):
            let right = Dictionary(uniqueKeysWithValues: r.map { (Data($0.key.utf8), $0.value) })
            return l.count == r.count && l.allSatisfy { key, value in right[Data(key.utf8)] == value }
        default: return false
        }
    }

    package init?(any raw: Any?) {
        guard let raw else {
            self = .null
            return
        }
        if raw is NSNull {
            self = .null
            return
        }
        if let text = raw as? String {
            self = .string(text)
            return
        }
        if let number = raw as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                self = .bool(number.boolValue)
                return
            }
            let type = String(cString: number.objCType)
            if type != "f", type != "d", let integer = Int(exactly: number) {
                self = .int(integer)
                return
            }
            if type != "f", type != "d", let integer = UInt64(exactly: number) {
                self = .uint(integer)
                return
            }
            let scalar = number.doubleValue
            guard scalar.isFinite else { return nil }
            self = .double(scalar)
            return
        }
        if let items = raw as? [Any] {
            var decoded: [TrainerSaveEditorJSONValue] = []
            decoded.reserveCapacity(items.count)
            for item in items {
                guard let value = TrainerSaveEditorJSONValue(any: item) else { return nil }
                decoded.append(value)
            }
            self = .array(decoded)
            return
        }
        if let fields = raw as? [String: Any] {
            var decoded: [String: TrainerSaveEditorJSONValue] = [:]
            decoded.reserveCapacity(fields.count)
            for (key, item) in fields {
                guard let value = TrainerSaveEditorJSONValue(any: item) else { return nil }
                decoded[key] = value
            }
            self = .object(decoded)
            return
        }
        return nil
    }

    package init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
            return
        }
        if let boolValue = try? container.decode(Bool.self) {
            self = .bool(boolValue)
            return
        }
        if let intValue = try? container.decode(Int.self) {
            self = .int(intValue)
            return
        }
        if let unsigned = try? container.decode(UInt64.self) {
            self = .uint(unsigned)
            return
        }
        if let doubleValue = try? container.decode(Double.self) {
            guard doubleValue.isFinite else {
                throw DecodingError.dataCorruptedError(in: container, debugDescription: "Non-finite number")
            }
            self = .double(doubleValue)
            return
        }
        if let stringValue = try? container.decode(String.self) {
            self = .string(stringValue)
            return
        }
        if let arrayValue = try? container.decode([TrainerSaveEditorJSONValue].self) {
            self = .array(arrayValue)
            return
        }
        if let objectValue = try? container.decode([String: TrainerSaveEditorJSONValue].self) {
            self = .object(objectValue)
            return
        }
        throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unsupported JSON value")
    }

    package var anyObject: Any {
        switch self {
        case .null:
            return NSNull()
        case .bool(let value):
            return value
        case .int(let value):
            return value
        case .uint(let value):
            return value
        case .double(let value):
            return value
        case .string(let value):
            return value
        case .array(let items):
            return items.map(\.anyObject)
        case .object(let fields):
            return fields.mapValues(\.anyObject)
        }
    }

    package var scalarText: String? {
        switch self {
        case .int(let value):
            return String(value)
        case .uint(let value):
            return String(value)
        case .double(let value):
            return TrainerJSONNumericInput.numberText(value)
        case .string(let value):
            return value
        default:
            return nil
        }
    }

    package var jsonText: String {
        TrainerJSONNumericInput.jsonText(from: anyObject, preserveRealKind: true)
    }

    package static func parseJSON(_ text: String) -> TrainerSaveEditorJSONValue? {
        guard TrainerJSONNumericInput.jsonObject(from: text) != nil,
              let raw = try? TrainerJSON.object(with: Data(text.utf8)) else { return nil }
        return TrainerSaveEditorJSONValue(any: raw)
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
package struct TrainerSaveEditorNavigation: Equatable {
    let value: BackendValue

    package init?(raw: Any) {
        guard !(raw is NSNull), let value = try? BackendValue(raw) else { return nil }
        self.value = value
    }

    package var parameter: Any { value.foundation(exactIntegers: true) }

    package static func == (lhs: Self, rhs: Self) -> Bool {
        equal(lhs.value, rhs.value)
    }

    private static func equal(_ lhs: BackendValue, _ rhs: BackendValue) -> Bool {
        switch (lhs, rhs) {
        case (.string(let l), .string(let r)): return l.utf8.elementsEqual(r.utf8)
        case (.real(let l), .real(let r)): return l.bitPattern == r.bitPattern
        case (.array(let l), .array(let r)): return l.count == r.count && zip(l, r).allSatisfy { equal($0.0, $0.1) }
        case (.object(let l), .object(let r)):
            let right = Dictionary(uniqueKeysWithValues: r.map { (Data($0.key.utf8), $0.value) })
            return l.count == r.count && l.allSatisfy { key, value in
                right[Data(key.utf8)].map { equal(value, $0) } == true
            }
        default: return lhs == rhs
        }
    }
}

package struct TrainerSaveEditorBreadcrumb: Equatable {
    package let title: String
    package let navigation: TrainerSaveEditorNavigation?
}

package struct TrainerSaveEditorChoice: Decodable, Equatable {
    package var value: TrainerSaveEditorJSONValue
    package let name: String
    package let descriptions: [String: String]?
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
    package private(set) var value: TrainerSaveEditorJSONValue?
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
            switch value {
            case let .int(number): return percentField.display(Double(number))
            case let .uint(number): return percentField.display(Double(number))
            case let .double(number): return percentField.display(number)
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
        for case .string(let text)? in [staged, value] { return text }
        return ""
    }
    package private(set) var choices: [TrainerSaveEditorChoice]
    package let constraints: TrainerSaveEditorConstraints?
    package let warning: String?
    package struct Content: Decodable, Equatable {
        package let speaker: String
        package let text: String
    }
    package let content: [Content]?
    package struct AppendDefaults: Decodable, Equatable {
        package var key: TrainerSaveEditorJSONValue
        package var value: TrainerSaveEditorJSONValue
    }
    package private(set) var appendDefaults: AppendDefaults?
    package struct RowAction: Decodable, Equatable {
        package let title: String
        package let operation: String
        package var value: TrainerSaveEditorJSONValue?
    }
    package private(set) var rowAction: RowAction?
    package let hasDetail: Bool?
    package private(set) var navigation: TrainerSaveEditorNavigation? = nil
    package var byteID: Data { Data(id.utf8) }

    private enum CodingKeys: String, CodingKey {
        case id, baselineGeneration, domain, name, englishName, group, groupId, owner, ownerId
        case valueType, value, displayValue, editable, operations, relativePercentBasis, choices, constraints, warning, content, appendDefaults, rowAction, hasDetail
    }

    mutating func attachWireFields(_ raw: [String: Any]) {
        navigation = raw["navigation"].flatMap(TrainerSaveEditorNavigation.init(raw:))
        // The existing optional row contract uses a null value as absence
        // (typed text is withheld from queries and supplied only by Detail).
        // Restore wire precision without turning that absence into a value.
        if let rawValue = raw["value"] {
            if rawValue is NSNull { value = nil }
            else if let exact = TrainerSaveEditorJSONValue(any: rawValue) { value = exact }
        }
        if let defaults = raw["appendDefaults"] as? [String: Any],
           let key = defaults["key"].flatMap(TrainerSaveEditorJSONValue.init(any:)),
           let value = defaults["value"].flatMap(TrainerSaveEditorJSONValue.init(any:)) {
            appendDefaults = .init(key: key, value: value)
        }
        if let action = raw["rowAction"] as? [String: Any], let exact = action["value"].flatMap(TrainerSaveEditorJSONValue.init(any:)) {
            rowAction?.value = exact
        }
        if let rawChoices = raw["choices"] as? [[String: Any]], rawChoices.count == choices.count {
            for i in choices.indices {
                if let exact = rawChoices[i]["value"].flatMap(TrainerSaveEditorJSONValue.init(any:)) { choices[i].value = exact }
            }
        }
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
    }

    package struct Action: Decodable, Identifiable, Equatable {
        package let id: String
        package let name: String
        package let before: String
        package let after: String
        package let operation: String
        package let valueType: String
        package var value: TrainerSaveEditorJSONValue?
        package let effects: [Effect]
        package var byteID: Data { Data(id.utf8) }
    }

    package let baselineGeneration: String
    package private(set) var actions: [Action]
    package let count: Int
    package let effectCount: Int
    package let validationError: ValidationError?

    package static let empty = Self(baselineGeneration: "", actions: [], count: 0, effectCount: 0, validationError: nil)

    mutating func attachWireFields(_ raw: [String: Any]) {
        guard let rows = raw["actions"] as? [[String: Any]], rows.count == actions.count else { return }
        for i in actions.indices {
            // A removed/unset action has no optional after-value.
            if let rawValue = rows[i]["value"] {
                if rawValue is NSNull { actions[i].value = nil }
                else if let exact = TrainerSaveEditorJSONValue(any: rawValue) { actions[i].value = exact }
            }
        }
    }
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
