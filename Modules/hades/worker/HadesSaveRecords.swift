import Foundation

/// Stored record edits, not new catches, objective completions or turn-ins.
struct HadesSaveRecords {
    private typealias Key = HadesCatalogKey
    private typealias Lua = HadesLuaValue
    static let prefix = "record:"
    private static let maximum = 9_007_199_254_740_991
    private static let empty = Lua.table(arrayCount: 0, entries: [])

    private enum Column: String, CaseIterable {
        case held = "CaughtFish", lifetime = "TotalCaughtFish", run = "CurrentRun"
        case completed = "ObjectivesCompleted", failed = "ObjectivesFailed"
        case lastCompleted = "LastObjectiveCompletedRun", lastFailed = "LastObjectiveFailedRun"

        var fish: Bool { self == .held || self == .lifetime || self == .run }
        var root: Key { self == .run ? "CurrentRun" : "GameState" }
        var field: Key { self == .run ? "CaughtFish" : .text(Data(rawValue.utf8)) }
        var label: (zh: String, en: String) {
            switch self {
            case .held: (BackendFiles.localizedText("hades.worker.saveRecords.held", "zh-CN"), BackendFiles.localizedText("hades.worker.saveRecords.held", "en"))
            case .lifetime: (BackendFiles.localizedText("hades.worker.saveRecords.lifetime.catches", "zh-CN"), BackendFiles.localizedText("hades.worker.saveRecords.lifetime.catches", "en"))
            case .run: (BackendFiles.localizedText("hades.worker.saveRecords.caught.this.run", "zh-CN"), BackendFiles.localizedText("hades.worker.saveRecords.caught.this.run", "en"))
            case .completed: (BackendFiles.localizedText("hades.worker.saveRecords.completions", "zh-CN"), BackendFiles.localizedText("hades.worker.saveRecords.completions", "en"))
            case .failed: (BackendFiles.localizedText("hades.worker.saveRecords.failures", "zh-CN"), BackendFiles.localizedText("hades.worker.saveRecords.failures", "en"))
            case .lastCompleted: (BackendFiles.localizedText("hades.worker.saveRecords.last.completed.run", "zh-CN"), BackendFiles.localizedText("hades.worker.saveRecords.last.completed.run", "en"))
            case .lastFailed: (BackendFiles.localizedText("hades.worker.saveRecords.last.failed.run", "zh-CN"), BackendFiles.localizedText("hades.worker.saveRecords.last.failed.run", "en"))
            }
        }
    }

    let id: String
    let key: String
    private let column: Column
    private let value: Lua
    private let stored: Bool
    private let titles: [String: String]

    static func read(_ file: HadesSaveDocument, domain: String = "all", ids: Set<String>? = nil) throws -> [Self] {
        let catalog = try HadesSaveCatalog.shared.get()
        let root = file.values[0]
        guard case .table = root.child("GameState", missing: .none) else { return [] }
        var tables = [Column: Lua]()
        var hasFish = false, hasObjectives = false
        for column in Column.allCases {
            guard let owner = root.child(column.root, missing: .none),
                  let table = owner.child(column.field, missing: .none) else { continue }
            switch table {
            case .table:
                tables[column] = table
                if column.fish { hasFish = true } else { hasObjectives = true }
            case .none: tables[column] = Self.empty
            default: break
            }
        }
        var records = [Self]()
        func append(_ key: String, names: [String: String], fish: Bool) {
            for column in Column.allCases where column.fish == fish {
                if domain == "resources" && column != .held { continue }
                let id = prefix + column.rawValue + ":" + key
                if let ids, !ids.contains(id) { continue }
                let nativeKey = Key.text(Data(key.utf8))
                guard let table = tables[column],
                      case .number(let bits) = table.child(nativeKey, missing: .number(bits: 0)),
                      let count = Int(exactly: Double(bitPattern: bits)), (0...maximum).contains(count) else { continue }
                let stored: Bool
                if case .number = table.child(nativeKey, missing: .none) { stored = true } else { stored = false }
                records.append(Self(id: id, key: key, column: column, value: .number(bits: bits), stored: stored, titles: names))
            }
        }
        if hasFish {
            for key in catalog.nativeIds.fish {
                if let names = catalog.names[key] { append(key, names: names, fish: true) }
            }
        }
        if domain != "resources", hasObjectives {
            for key in catalog.nativeIds.objectives {
                if let names = catalog.names["Objective_" + key] { append(key, names: names, fish: false) }
            }
        }
        return records
    }

    func row(_ language: String) -> SaveObject {
        let zh = language == "zh-CN"
        let owner = (column.fish ? "fish:" : "objective:") + key
        let group = column.fish ? (BackendFiles.localizedText("hades.worker.saveRecords.fishing.records", zh ? "zh-CN" : "en")) : (BackendFiles.localizedText("hades.worker.saveRecords.objective.records", zh ? "zh-CN" : "en"))
        return ["id": id, "domain": column == .held ? "resources" : "statistics",
                "name": zh ? column.label.zh : column.label.en, "englishName": column.label.en,
                "owner": titles[language]!, "ownerId": owner, "group": group, "groupId": owner,
                "valueType": value.kind, "displayValue": value.display, "value": value.typed,
                "editable": true, "operations": stored ? ["set", "unset"] : ["set"], "hasChildren": false,
                "constraints": ["min": 0, "max": Self.maximum, "integer": true] as SaveObject]
    }

    var searchKeys: [HadesLuaValue] {
        [key, titles["zh-CN"]!, titles["en"]!, column.label.zh, column.label.en,
         column.fish ? BackendFiles.localizedText("hades.worker.saveRecords.fishing.records", "zh-CN") + " " + BackendFiles.localizedText("hades.worker.saveRecords.fishing.records", "en") : BackendFiles.localizedText("hades.worker.saveRecords.objective.records", "zh-CN") + " " + BackendFiles.localizedText("hades.worker.saveRecords.objective.records", "en")].map { .string(Data($0.utf8)) }
    }

    static func change(_ id: String, _ value: HadesLuaValue) throws -> (path: [HadesCatalogKey], remove: Bool) {
        // Core resolves the exact ID against the original record rows before planning.
        let parts = id.split(separator: ":")
        guard parts.count == 3, let column = Column(rawValue: String(parts[1])),
              case .number(let bits) = value, let count = Int(exactly: Double(bitPattern: bits)),
              (0...maximum).contains(count) else {
            throw SaveFailure("save_editor_invalid", "hades.saveEditor.error.invalidTypedValue", "Expected a non-negative record count.")
        }
        return ([column.root, column.field, .text(Data(parts[2].utf8))], count == 0)
    }
}
