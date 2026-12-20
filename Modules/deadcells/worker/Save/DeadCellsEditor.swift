#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
import Foundation

struct DeadCellsEditor: SaveEditorCodec {
    private typealias Provider = DeadCellsSaveProvider

    private struct Labels: Decodable {
        struct Name: Decodable {
            let en, zh: String
            func text(_ language: String) -> String { language == "zh-CN" ? zh : en }
        }
        let domains: [String]
        let names: [String: Name]
    }

    struct Document {
        enum Source {
            case slot(DeadCellsSlot)
            case settings(DeadCellsSettings)
        }
        let source: Source
        var changes = [(String, NSNumber)]()
    }

    private let labels: Labels
    private let fields: DeadCellsSettings.Fields
    private let layouts: DeadCellsHXS.EnumLayouts
    private var kind: Provider.Kind?
    private(set) var defaultTarget = false

    init(directory: URL) throws {
        func data(_ name: String) throws -> Data { try Data(contentsOf: directory.appendingPathComponent(name)) }
        labels = try JSONDecoder().decode(Labels.self, from: data("labels.json"))
        fields = try JSONDecoder().decode(DeadCellsSettings.Fields.self, from: data("settings_fields.json"))
        layouts = try DeadCellsHXS.EnumLayouts(data: data("binary/enum_layouts.json"))
    }

    func sources(_ files: [SaveFile]) -> [SaveObject] {
        files.filter { Provider.kind($0.key) != nil }.map(\.key.identity)
    }

    private static func invalidSource(_ reason: String) -> SaveFailure {
        SaveFailure("invalid_value", "deadcells.error.invalidValue", reason)
    }

    func sourceSelectionFailure(_ key: SaveKey?, file: SaveFile?, in spec: SaveManagement) -> SaveFailure? {
        guard let key else { return Self.invalidSource("Select one Dead Cells save or settings document.") }
        guard Provider.kind(key) != nil,
              let root = spec.roots.first(where: { $0.id == key.rootID }),
              root.include.contains(where: { fnmatch($0, key.relativePath, FNM_PATHNAME) == 0 }) else { return nil }
        return Self.invalidSource("The selected Dead Cells save is no longer available.")
    }

    func defaultSource(_ files: [SaveFile]) -> SaveKey? {
        let keys = files.map(\.key).filter { Provider.kind($0) != nil }
        for preferred in [Provider.Kind.slot, .options] {
            let matches = keys.filter { Provider.kind($0) == preferred }
            if matches.count == 1 { return matches[0] }
        }
        return keys.count == 1 ? keys[0] : nil
    }

    func selected(for source: SaveKey, snapshotID: String?) throws -> Self {
        guard let family = Provider.kind(source) else { throw SaveFailure.editor("Unsupported Dead Cells member.") }
        var bound = self
        bound.kind = family
        bound.defaultTarget = snapshotID == nil
        return bound
    }

    func acceptsTarget(_ key: SaveKey) -> Bool { Provider.kind(key) == kind }

    func decode(_ bytes: Data) throws -> Document {
        do {
            switch kind {
            case .slot:
                return Document(source: .slot(try DeadCellsSlot(bytes, layouts: layouts)))
            case .options, .custom:
                let data = try DeadCellsSettings(bytes, family: kind == .options ? .options : .custom, fields: fields)
                return Document(source: .settings(data))
            case nil: throw SaveFailure.editor("Select a Dead Cells member.")
            }
        } catch let failure as DeadCellsSaveError { throw Self.invalidSource(failure.description) }
    }

    func encode(_ document: Document) throws -> Data {
        do {
            switch document.source {
            case .slot(let slot): return try slot.applying(document.changes).bytes
            case .settings(let settings): return try settings.applying(document.changes).bytes
            }
        } catch let failure as DeadCellsSaveError { throw SaveFailure.value(failure.description) }
    }

    func edit(_ draft: inout Document, entryID: String, operation: String, value: Any?) throws {
        guard operation == "set", var value = value as? NSNumber else {
            throw SaveFailure.value("Expected a Dead Cells setting or slot scalar.")
        }
        if case .settings(let settings) = draft.source,
           let field = settings.entries.first(where: { $0.id == entryID })?.field, field.kind == .number,
           field.matches(value) {
            value = NSNumber(value: value.doubleValue)
        }
        draft.changes.append((entryID, value))
    }

    func domains(_ document: Document, language: String) -> [SaveObject] {
        let identifiers: [String]
        switch document.source {
        case .slot(let slot): identifiers = slot.entries.map(\.id)
        case .settings(let settings): identifiers = settings.entries.map(\.id)
        }
        let active = Set(identifiers.map { String($0.prefix { $0 != "." }) })
        return labels.domains.filter(active.contains).map {
            ["id": $0, "title": labels.names[$0]!.text(language), "icon": "gearshape"]
        }
    }

    func rows(_ document: Document, language: String) -> [SaveObject] {
        rows(document, language: language, selected: nil)
    }

    func stagedRows(_ document: Document, entryIDs: [String], generation: String, language: String) -> [SaveObject] {
        rows(document, language: language, selected: Set(entryIDs))
    }

    func receiptChanges(_ edits: [SaveEdit], in installed: Document, language: String) -> [[String: String]] {
        guard kind == .options else { return [] }
        let selected = rows(installed, language: language, selected: Set(edits.map(\.id)))
        return edits.compactMap { edit in
            guard let row = selected.first(where: { $0["id"] as? String == edit.id }),
                  row["relativePercentBasis"] != nil else { return nil }
            return ["id": edit.id, "name": (row["group"] as! String) + " · " + (row["name"] as! String),
                    "displayValue": row["displayValue"] as! String]
        }
    }

    private func rows(_ document: Document, language: String, selected: Set<String>?) -> [SaveObject] {
        switch document.source {
        case .slot(let slot):
            return slot.entries.compactMap { entry in
                guard selected?.contains(entry.id) ?? true else { return nil }
                return row(id: entry.id, field: entry.fieldName, value: entry.value,
                    type: entry.bounds == nil ? "boolean" : "integer",
                    limits: entry.bounds.map { ["min": $0.lowerBound, "max": $0.upperBound] },
                    native: entry.nativeName, language: language)
            }
        case .settings(let settings):
            return settings.entries.compactMap { entry in
                guard selected?.contains(entry.id) ?? true else { return nil }
                let definition = entry.field
                return row(id: entry.id, field: definition.name, value: entry.value, type: definition.kind.rawValue,
                           limits: definition.kind == .boolean ? nil : ["min": definition.minimum, "max": definition.maximum],
                           native: nil, language: language)
            }
        }
    }

    private func row(id: String, field: String, value: NSNumber, type: String, limits: SaveObject?,
                     native: String?, language: String) -> SaveObject {
        let path = id.components(separatedBy: ".")
        let domain = path[0]
        let subgroup = path.count > 2
        let group = labels.names[subgroup ? path[1] : domain]!.text(language)
        let groupID = subgroup ? "\(domain).\(path[1])" : domain
        let ownerID = native == nil ? groupID : "\(groupID).\(path[2])"
        let name = labels.names[field]!
        let display: String
        if type == "boolean" { display = String(value.boolValue) }
        else if BackendFiles.isFloat(value) { display = String(value.doubleValue) }
        else { display = value.stringValue }
        let raw: SaveObject = ["id": id, "domain": domain, "name": name.text(language), "englishName": name.en,
                "group": group, "groupId": groupID, "owner": native ?? group, "ownerId": ownerID,
                "valueType": type, "value": value, "displayValue": display, "editable": true, "operations": ["set"],
                "choices": [SaveObject](), "constraints": limits as Any? ?? NSNull(), "warning": NSNull(), "hasChildren": false]
        if ["assist", "assistCurrent"].contains(domain), ["trapDamage", "enemyHealth", "enemyDamage"].contains(field) {
            return relativePercentSaveRow(raw, basis: field, encoded: value)
        }
        return raw
    }
}
