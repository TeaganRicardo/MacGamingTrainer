import CoreFoundation
import Foundation

/// The provider chooses the family from the selected Save member. A custom
/// preset never exposes options fields even if the JSON contains both.
struct DeadCellsSettings {
    enum Family { case options, custom }
    struct Fields: Decodable {
        let assist, options, custom: [Field]
    }
    struct Field: Decodable {
        enum Kind: String, Decodable { case boolean, integer, number }
        let name: String
        let kind: Kind
        let minimum, maximum: Double

        func matches(_ value: NSNumber) -> Bool {
            let boolean = CFGetTypeID(value) == CFBooleanGetTypeID()
            switch kind {
            case .boolean: return boolean
            case .integer: return !boolean && !BackendFiles.isFloat(value)
            case .number: return !boolean
            }
        }

        func validate(_ value: NSNumber) throws {
            guard matches(value) else { throw DeadCellsSaveError("\(name) requires a \(kind.rawValue).") }
            guard kind == .boolean || (minimum...maximum).contains(value.doubleValue) else {
                let lower = minimum.rounded() == minimum ? String(Int(minimum)) : String(minimum)
                throw DeadCellsSaveError("\(name) must be between \(lower) and \(Int(maximum)).")
            }
        }
    }
    struct Entry {
        let id: String
        let path: [String]
        let value: NSNumber
        let field: Field
        fileprivate let index: Int
    }

    private let fields: Fields
    private let family: Family
    private let storage: LosslessJSONScalars
    let entries: [Entry]
    var bytes: Data { storage.encoded() }

    init(_ data: Data, family: Family, fields: Fields) throws {
        let json: LosslessJSONScalars
        do { json = try LosslessJSONScalars(data, requireUniqueFields: true) }
        catch LosslessJSONScalars.Failure.duplicate { throw DeadCellsSaveError("Dead Cells settings contain duplicate fields.") }
        catch LosslessJSONScalars.Failure.nonFinite { throw DeadCellsSaveError("Dead Cells settings contain a non-finite number.") }
        catch { throw DeadCellsSaveError("Invalid Dead Cells settings JSON.") }
        guard let root = json.root as? [String: Any] else {
            throw DeadCellsSaveError("Dead Cells settings must contain an object.")
        }
        var found = [Entry]()
        func add(_ prefix: String, _ specs: [Field], section: String? = nil) {
            let record: [String: Any]?
            if let section { record = root[section] as? [String: Any] }
            else { record = root }
            for field in specs {
                guard let index = record?[field.name] as? Int, let value = json[index], field.matches(value) else { continue }
                found.append(Entry(id: "\(prefix).\(field.name)", path: (section.map { [$0] } ?? []) + [field.name],
                                   value: value, field: field, index: index))
            }
        }
        switch family {
        case .options:
            add("assist", fields.assist, section: "savedAssistMode")
            add("assistCurrent", fields.assist, section: "assistMode")
            add("options", fields.options)
        case .custom:
            add("custom", fields.custom)
        }
        guard !found.isEmpty else { throw DeadCellsSaveError("No recognized fields in this Dead Cells settings document.") }
        self.fields = fields
        self.family = family
        storage = json
        entries = found
    }

    func applying(_ edits: [(String, NSNumber)]) throws -> Self {
        guard !edits.isEmpty else { return self }
        var changed = storage
        for (id, value) in edits {
            guard let entry = entries.first(where: { $0.id == id }) else {
                throw DeadCellsSaveError("Unknown Dead Cells settings field: \(id).")
            }
            try entry.field.validate(value)
            changed.replace(entry.index, with: value)
        }
        let candidate = try Self(changed.encoded(), family: family, fields: fields)
        for (id, value) in edits where candidate.entries.first(where: { $0.id == id })?.value != value {
            throw DeadCellsSaveError("Dead Cells settings field did not round-trip: \(id).")
        }
        return candidate
    }
}
