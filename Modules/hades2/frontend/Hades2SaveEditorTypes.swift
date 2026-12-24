import Foundation
import CoreFoundation

enum Hades2SaveEditorDomain: String, CaseIterable, Identifiable {
    case entities
    case overview
    case discover
    case resources
    case playerStats
    case progression
    case quests
    case arcana
    case investigate
    case dialogue
    case flags
    case relationships
    case weapons
    case advanced

    var id: String { rawValue }
}

enum Hades2SaveEditorPathComponent: Hashable {
    case string(String)
    case integer(Int)
    case number(Double)
    case boolean(Bool)
    case typed(Hades2SaveTypedValue)
    case saveContainer(String)

    init?(_ value: Any) {
        if let text = value as? String {
            self = .string(text)
            return
        }
        if let object = value as? [String: Any], object["saveContainer"] != nil {
            guard object.count == 1, let name = object["saveContainer"] as? String,
                  ["header", "payload", "main"].contains(name) else { return nil }
            self = .saveContainer(name)
            return
        }
        if let object = value as? [String: Any],
           let typed = Hades2SaveTypedValue(object),
           typed.kind == "string" || (typed.kind == "number" && object["encoding"] as? String == "nonfinite"
               && ["inf", "-inf"].contains(object["value"] as? String ?? "")) {
            self = .typed(typed)
            return
        }
        guard let number = value as? NSNumber else { return nil }
        if CFGetTypeID(number) == CFBooleanGetTypeID() {
            self = .boolean(number.boolValue)
        } else if let integer = value as? Int {
            self = .integer(integer)
        } else {
            let scalar = number.doubleValue
            guard scalar.isFinite else { return nil }
            if scalar.rounded() == scalar, scalar >= Double(Int.min),
               scalar < Double(Int.max) {
                self = .integer(Int(scalar))
            } else {
                self = .number(scalar)
            }
        }
    }

    var jsonValue: Any {
        switch self {
        case .string(let value): return value
        case .integer(let value): return value
        case .number(let value): return value
        case .boolean(let value): return value
        case .typed(let value): return value.object
        case .saveContainer(let name): return ["saveContainer": name]
        }
    }
}

struct Hades2SaveEditorConstraints: Equatable {
    let minimum: Double?
    let maximum: Double?
    let integer: Bool
}

struct Hades2SaveEditorCoverage: Identifiable, Equatable {
    let id: String
    let discoverability: String
    let understanding: String
    let write: String
    let reasonCode: String
}

struct Hades2SaveEditorChange: Identifiable, Equatable {
    let entryID: String
    let domain: String
    let rawID: String
    let operation: String
    let name: String?
    let before: AnyHashable?
    let after: AnyHashable?
    let beforeDisplay: String?
    let afterDisplay: String?

    var id: String { entryID }
}

struct Hades2SaveEditorAction: Identifiable, Equatable {
    let entryID: String
    let entityID: String
    let entityName: String
    let domain: String
    let rawID: String
    let name: String
    let englishName: String
    let operation: String
    let before: AnyHashable?
    let after: AnyHashable?
    let valueType: String
    let mutationKinds: [String]
    let constraints: Hades2SaveEditorConstraints?
    let choices: [String]
    let choiceNames: [String: String]
    let effects: [Hades2SaveEditorChange]
    var choiceDescriptions: [String: [String: Hades2OfficialDescription]] = [:]
    var baselineGeneration = ""
    var typedBefore: Hades2SaveTypedValue? = nil
    var typedAfter: Hades2SaveTypedValue? = nil
    var beforePresent = true
    var afterPresent = true
    var hostName: String? = nil
    var content: [String] = []

    var id: String { entryID }

    var editorEntry: Hades2SaveEditorEntry {
        Hades2SaveEditorEntry(
            id: entryID,
            domain: domain,
            rawID: rawID,
            path: [],
            displayName: name,
            englishName: englishName,
            value: before,
            valueType: valueType,
            editable: true,
            mutationKinds: mutationKinds,
            group: nil,
            entityID: entityID,
            entityName: entityName,
            choices: choices,
            choiceNames: choiceNames,
            constraints: constraints,
            childCount: nil,
            pathAmbiguous: false,
            investigationStatus: nil,
            investigationSnippet: nil,
            investigationSourceStatus: nil,
            investigationReason: nil,
            discoveryState: nil,
            discoveryReasonCode: nil,
            discoveryReason: nil,
            typedValue: typedAfter ?? typedBefore,
            baselineGeneration: baselineGeneration,
            choiceDescriptions: choiceDescriptions
        )
    }
}

struct Hades2SaveEditorApplyReceipt: Equatable {
    let source: String
    let target: String
    let hot: Bool
    let runtimeReloaded: Bool
    let previousSnapshotID: String
    let installedSHA256: String
    let fileCount: Int
    var maintenanceWarning: String? = nil
    var namingWarning: String? = nil
}

struct Hades2SaveEditorEntry: Identifiable, Equatable {
    let id: String
    let domain: String
    let rawID: String
    let path: [Hades2SaveEditorPathComponent]
    let displayName: String
    let englishName: String
    let value: AnyHashable?
    let valueType: String
    let editable: Bool
    let mutationKinds: [String]
    let group: String?
    let entityID: String?
    let entityName: String?
    let choices: [String]
    let choiceNames: [String: String]
    let constraints: Hades2SaveEditorConstraints?
    let childCount: Int?
    let pathAmbiguous: Bool
    let investigationStatus: String?
    let investigationSnippet: String?
    let investigationSourceStatus: String?
    let investigationReason: String?
    let discoveryState: String?
    let discoveryReasonCode: String?
    let discoveryReason: String?
    var typedValue: Hades2SaveTypedValue? = nil
    var warning: String? = nil
    var content: [String] = []
    var hostID: String? = nil
    var hostName: String? = nil
    var baselineGeneration = ""
    var choiceDescriptions: [String: [String: Hades2OfficialDescription]] = [:]

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id
            && lhs.baselineGeneration == rhs.baselineGeneration
            && lhs.domain == rhs.domain
            && lhs.rawID == rhs.rawID
            && lhs.path == rhs.path
            && lhs.displayName == rhs.displayName
            && lhs.englishName == rhs.englishName
            && lhs.content == rhs.content
            && lhs.hostID == rhs.hostID
            && lhs.hostName == rhs.hostName
            && lhs.value == rhs.value
            && lhs.valueType == rhs.valueType
            && lhs.editable == rhs.editable
            && lhs.mutationKinds == rhs.mutationKinds
            && lhs.group == rhs.group
            && lhs.entityID == rhs.entityID
            && lhs.entityName == rhs.entityName
            && lhs.choices == rhs.choices
            && lhs.choiceNames == rhs.choiceNames
            && lhs.choiceDescriptions == rhs.choiceDescriptions
            && lhs.constraints == rhs.constraints
            && lhs.childCount == rhs.childCount
            && lhs.pathAmbiguous == rhs.pathAmbiguous
            && lhs.investigationStatus == rhs.investigationStatus
            && lhs.investigationSnippet == rhs.investigationSnippet
            && lhs.investigationSourceStatus == rhs.investigationSourceStatus
            && lhs.investigationReason == rhs.investigationReason
            && lhs.discoveryState == rhs.discoveryState
            && lhs.discoveryReasonCode == rhs.discoveryReasonCode
            && lhs.discoveryReason == rhs.discoveryReason
            && lhs.typedValue == rhs.typedValue
            && lhs.warning == rhs.warning
    }
}

struct Hades2SaveEditorFile: Identifiable, Equatable {
    let rootID: String
    let relativePath: String
    let profile: String
    let variant: String
    var id: String { rootID + "/" + relativePath }
    var identity: [String: String] { ["rootId": rootID, "relativePath": relativePath] }

    init?(_ row: [String: Any]) {
        guard let rootID = row["rootId"] as? String, !rootID.isEmpty,
              let relativePath = row["relativePath"] as? String, !relativePath.isEmpty,
              let profile = row["profile"] as? String,
              let variant = row["variant"] as? String else { return nil }
        self.rootID = rootID
        self.relativePath = relativePath
        self.profile = profile
        self.variant = variant
    }
}

struct Hades2SaveRetiredDraft: Identifiable, Equatable {
    let id: String
    let name: String
    let text: String
}
