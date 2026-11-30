import Foundation
import TrainerCore

enum DeadCellsValue: Decodable, Equatable {
    case boolean(Bool)
    case integer(Int)
    case number(Double)
    case text(String)

    init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer()
        if let boolean = try? value.decode(Bool.self) {
            self = .boolean(boolean)
        } else if let integer = try? value.decode(Int.self) {
            self = .integer(integer)
        } else if let number = try? value.decode(Double.self), number.isFinite {
            self = .number(number)
        } else {
            self = .text(try value.decode(String.self))
        }
    }

    var payload: Any {
        switch self {
        case .boolean(let value): value
        case .integer(let value): value
        case .number(let value): value
        case .text(let value): value
        }
    }

    func matches(_ other: DeadCellsValue) -> Bool {
        switch (self, other) {
        case (.integer(let integer), .number(let number)), (.number(let number), .integer(let integer)):
            Double(integer) == number
        default: self == other
        }
    }

    var display: String {
        switch self {
        case .boolean: ""
        case .integer(let value): String(value)
        case .number(let value): String(value)
        case .text(let value): value
        }
    }

    @MainActor
    func display(using localization: TrainerLocalizationStore) -> String {
        if case .boolean(let enabled) = self {
            return localization.string(enabled ? "deadcells.fields.on" : "deadcells.fields.off")
        }
        return display
    }
}

struct DeadCellsField: Decodable, Identifiable {
    let id: String
    let category: String
    let titleKey: String
    let nativeName: String?
    let kind: String
    let minimum: Double?
    let maximum: Double?
    let value: DeadCellsValue
    let original: DeadCellsValue?
    let staged: Bool?
    let editable: Bool?

    func parse(_ text: String) -> DeadCellsValue? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch kind {
        case "integer":
            guard let parsed = Int(trimmed), contains(Double(parsed)) else { return nil }
            return .integer(parsed)
        case "number":
            guard let parsed = Double(trimmed), contains(parsed) else { return nil }
            return .number(parsed)
        case "text": return .text(text)
        default: return nil
        }
    }

    private func contains(_ number: Double) -> Bool {
        number.isFinite && number >= (minimum ?? -.infinity) && number <= (maximum ?? .infinity)
    }

    @MainActor
    func title(using localization: TrainerLocalizationStore, catalog: DeadCellsWorkshopCatalog? = nil) -> String {
        let label = localization.string(titleKey)
        guard let nativeName else { return label }
        let name = catalog?.itemName(nativeName, language: localization.language) ?? nativeName
        return "\(name) · \(label)"
    }

    @MainActor
    func matches(_ query: String, using localization: TrainerLocalizationStore, catalog: DeadCellsWorkshopCatalog? = nil) -> Bool {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if term.isEmpty || id.localizedStandardContains(term) { return true }
        return TrainerPresentationLanguage.allCases.contains { language in
            localization.string(titleKey, language: language).localizedStandardContains(term)
                || nativeName.map { (catalog?.itemName($0, language: language) ?? $0).localizedStandardContains(term) } == true
        }
    }
}

struct DeadCellsSaveSource: Decodable, Hashable, Identifiable {
    let rootId: String
    let relativePath: String
    let fileName: String

    var id: String { "\(rootId):\(relativePath)" }

    var identity: [String: String] { ["rootId": rootId, "relativePath": relativePath] }

    var kind: Kind {
        if fileName.hasSuffix(".dat") { return .slot }
        return fileName == "dc_options.json" ? .options : .custom
    }

    enum Kind { case slot, options, custom }

    @MainActor
    func title(using localization: TrainerLocalizationStore) -> String {
        if rootId == "steam", let account = relativePath.split(separator: "/").first {
            return localization.string("deadcells.save.cloudSource", arguments: [fileName, String(account)])
        }
        return localization.string("deadcells.save.localSource", arguments: [fileName])
    }
}

struct DeadCellsSaveIdentity: Decodable {
    let rootId: String
    let relativePath: String

    var id: String { "\(rootId):\(relativePath)" }
}

struct DeadCellsSaveReceipt: Decodable {
    let previousSnapshotId: String
    let relativePath: String
}

struct DeadCellsSaveWorkspace: Decodable {
    let workspaceId: String
    let baselineGeneration: String
    let target: DeadCellsSaveIdentity?
    let rows: [DeadCellsField]
    let warnings: [String]
    let pendingCount: Int
    let receipt: DeadCellsSaveReceipt?
}

struct DeadCellsLiveState: Decodable {
    enum Phase: String, Decodable { case stopped, waiting, ready }

    let phase: Phase
    let pid: Int32?
    let runId: Int?
    let rows: [DeadCellsField]
    let spawnedItem: String?
    let spawnedLevel: Int?
}

struct DeadCellsInventory: Decodable {
    let sources: [DeadCellsSaveSource]
    let targets: [DeadCellsSaveSource]
}

struct DeadCellsWorkshopCatalog: Decodable {
    let sourcePath: String
    let rules: [DeadCellsField]
    let itemNames: [String: [String: String]]
    let equipment: [String]

    func itemName(_ id: String, language: TrainerPresentationLanguage) -> String {
        itemNames[id]?[language.rawValue] ?? itemNames[id]?["en"] ?? id
    }
}

enum DeadCellsReply {
    static func decode<Value: Decodable>(_ type: Value.Type, from payload: [String: Any]?) -> Value? {
        guard let payload, let data = try? JSONSerialization.data(withJSONObject: payload) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    static func error(_ failure: BackendFailure?) -> TrainerTextToken {
        guard let failure else { return TrainerTextToken(key: "host.backend.error.protocolError") }
        return TrainerTextToken(key: failure.presentation, arguments: failure.presentationArguments)
    }
}
