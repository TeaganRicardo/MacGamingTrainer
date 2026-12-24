import Foundation

/// A status owns its completion bit, not the reward. Only questClaim grants inventory.
struct Hades2SaveQuest {
    private static let names = Dictionary(uniqueKeysWithValues: Hades2SaveCodec.questIDs.map { (Data($0.utf8), $0) })

    static func observed(_ table: LuaValue) -> Set<String> {
        Set(table.entries.compactMap { entry -> String? in
            guard case .string(let key) = entry.key else { return nil }
            return names[key]
        })
    }

    private static let companions = [
        ("QuestsCompleted", BackendFiles.localizedText("hades2.worker.saveQuest.completion.record", "zh-CN"), BackendFiles.localizedText("hades2.worker.saveQuest.completion.record", "en")),
        ("QuestsViewed", BackendFiles.localizedText("hades2.worker.saveQuest.viewed", "zh-CN"), BackendFiles.localizedText("hades2.worker.saveQuest.viewed", "en")),
        ("QuestsUpdated", BackendFiles.localizedText("hades2.worker.saveQuest.update.marker", "zh-CN"), BackendFiles.localizedText("hades2.worker.saveQuest.update.marker", "en")),
        ("PlayedQuestInterstitials", BackendFiles.localizedText("hades2.worker.saveQuest.quest.interstitial.played", "zh-CN"), BackendFiles.localizedText("hades2.worker.saveQuest.quest.interstitial.played", "en")),
    ]
    private static let choices = ["Unrecorded", "Unlocked", "Complete", "CashedOut"]
    private let companion: (String, String, String)?
    let name: String
    var status: Bool { companion == nil }
    var id: String { companion.map { "questObservation:" + $0.0 + ":" + name } ?? "quest:" + name }
    var ownsGrantPath: Bool { status || companion?.0 == "QuestsCompleted" }
    var completionID: String { "questObservation:QuestsCompleted:" + name }
    private var path: [String] { ["GameState", companion?.0 ?? "QuestStatus", name] }
    private var completion: [String] { ["GameState", "QuestsCompleted", name] }
    private var value: Any = NSNull()
    private var completed: Bool?
    private var stored = false
    private var markerStored = false
    private var error: (ambiguous: Bool, detail: String)?

    init?(_ id: String, state: LuaValue) {
        guard id.hasPrefix("quest:") || id.hasPrefix("questObservation:") else { return nil }
        let parts = id.split(separator: ":", omittingEmptySubsequences: false)
        if parts.count == 2, parts[0] == "quest" {
            companion = nil
        } else if parts.count == 3, parts[0] == "questObservation",
                  let field = Self.companions.first(where: { $0.0 == parts[1] }) {
            companion = field
        } else { return nil }
        guard let raw = Self.names[Data(parts.last!.utf8)] else { return nil }
        name = raw
        guard self.id.utf8.elementsEqual(id.utf8) else { return nil }
        var key = name
        func read(_ owner: String) throws -> LuaValue? {
            key = owner
            guard let table = try state.child(owner) else { return nil }
            key = name
            if case .null = table { return nil }
            return try table.child(name)
        }
        do {
            let item = try read(path[1])
            stored = item != nil
            switch item {
            case nil, .null: break
            case .string(let bytes) where status:
                guard let text = String(data: bytes, encoding: .utf8) else { throw Hades2SaveDocument.Lookup.unsupported }
                value = text
            case .boolean(let flag) where !status: value = flag
            default:
                error = (false, status ? "Save Editor quest status owner is not a string."
                                      : "Save Editor value does not match its writable Lua type: boolean")
                return
            }
            if status {
                let marker = try read("QuestsCompleted")
                markerStored = marker != nil
                switch marker {
                case .boolean(let flag): completed = flag
                case nil, .null: break
                default: error = (false, "Save Editor value does not match its writable Lua type: boolean")
                }
            }
        } catch Hades2SaveDocument.Lookup.ambiguous {
            error = (true, "Save Editor ambiguous Lua table key: '" + key + "'")
        } catch {
            self.error = (false, "Save Editor narrative path crosses a non-table owner.")
        }
    }

    private static func marker(_ choice: String) -> Bool? {
        choice == "Complete" || choice == "CashedOut" ? true : nil
    }

    func unchanged(_ operation: String?, _ input: Any?) throws -> Bool {
        guard operation == (status ? "setEnum" : "set") else {
            throw SaveFailure("invalid_request", "hades2.saveEditor.error.invalidMutation",
                              "Save Editor mutation is not allowed for this entry.")
        }
        if let error { throw Hades2SaveSources.invalid(error.detail) }
        if status {
            guard let choice = input as? String, Self.choices.contains(choice) else {
                throw Hades2SaveSources.invalid("Save Editor quest status is not an authorized transition.")
            }
            return (value as? String) == (choice == "Unrecorded" ? nil : choice) && completed == Self.marker(choice)
        }
        guard let flag = saveBool(input) else {
            throw Hades2SaveSources.invalid("Save Editor value does not match its writable Lua type: boolean")
        }
        return saveBool(value) == flag
    }

    func write(_ input: Any?, to draft: inout Hades2SaveCodec.Document) {
        if status {
            let choice = input as! String
            let marker = Self.marker(choice)
            // The legacy writer creates completion before status and never inserts
            // an empty table when removing an absent key.
            if marker != nil || markerStored {
                draft.writes.append((id, completion, marker.map(LuaValue.boolean), true))
            }
            if choice != "Unrecorded" || stored {
                let stored: LuaValue? = choice == "Unrecorded" ? nil : .string(Data(choice.utf8))
                draft.writes.append((id, path, stored, true))
            }
        } else {
            draft.writes.append((id, path, .boolean(saveBool(input)!), true))
        }
    }

    func effect(_ choice: String, title: String, zh: Bool) -> (SaveObject, SaveObject)? {
        let marker = Self.marker(choice)
        guard marker != completed else { return nil }
        let raw: SaveObject = ["id": "linked:quest:" + name, "domain": "progression", "rawId": name,
            "name": "Quest completion history · " + name, "operation": marker == nil ? "unset" : "set",
            "before": completed as Any? ?? NSNull(), "after": marker as Any? ?? NSNull()]
        var localized = raw
        if stored { localized["name"] = title + (BackendFiles.localizedText("hades2.worker.saveQuest.completion.history", zh ? "zh-CN" : "en")) }
        return (raw, localized)
    }

    struct Titles {
        let en: [String: String]
        let cn: [String: String]
        let zh: Bool
        init(_ text: Hades2InstalledText?, _ language: String) {
            en = text?.index(language: "en").displayNames ?? [:]
            cn = text?.index(language: "zh-CN").displayNames ?? [:]
            zh = language == "zh-CN"
        }
    }

    func row(_ labels: Titles, staging: Bool = false) -> SaveObject {
        let zh = labels.zh
        let en = labels.en[name] ?? BackendFiles.localizedText("hades2.worker.saveQuest.quest", "en") + name
        let cn = labels.cn[name] ?? BackendFiles.localizedText("hades2.worker.saveQuest.quest", "zh-CN") + name
        let operations = error == nil ? [status ? "setEnum" : "set"] : []
        var row: SaveObject = ["id": id, "domain": status ? "progression" : "questObservation", "rawId": name,
            "path": path, "name": zh ? (companion?.1 ?? cn) : (companion?.2 ?? en),
            "englishName": companion?.2 ?? en, "entityName": zh ? cn : en, "entityId": "quest:" + name,
            "value": error == nil ? value : NSNull(), "valueType": status ? "enum" : "boolean",
            "editable": error == nil, "mutationKinds": operations, "constraints": SaveObject(),
            "group": BackendFiles.localizedText("hades2.worker.saveQuest.fated.list.quests", zh ? "zh-CN" : "en"), "reasonCode": "editable"]
        if status {
            row["choices"] = error == nil ? Self.choices : []
            let names = zh ? [BackendFiles.localizedText("hades2.worker.saveQuest.status.unrecorded", "zh-CN"), BackendFiles.localizedText("hades2.worker.saveArcana.unlocked", "zh-CN"), BackendFiles.localizedText("hades2.worker.saveQuest.complete", "zh-CN"), BackendFiles.localizedText("hades2.worker.saveQuest.reward.claimed", "zh-CN")]
                           : [BackendFiles.localizedText("hades2.worker.saveQuest.status.unrecorded", "en"), BackendFiles.localizedText("hades2.worker.saveArcana.unlocked", "en"), BackendFiles.localizedText("hades2.worker.saveQuest.complete", "en"), BackendFiles.localizedText("hades2.worker.saveQuest.reward.claimed", "en")]
            row["choiceNames"] = Dictionary(uniqueKeysWithValues: zip(Self.choices, names))
            row["reason"] = BackendFiles.localizedText("hades2.worker.saveQuest.edits.the.status.and.completion.record.does.not.grant.or.reclaim", zh ? "zh-CN" : "en")
        } else {
            row["choices"] = [false, true]
            row["reason"] = BackendFiles.localizedText("hades2.worker.saveQuest.shows.authored.conditions.and.investigation.results.edit.saved.f", zh ? "zh-CN" : "en")
        }
        if let error {
            let code = error.ambiguous ? "ambiguousOwner" : "unsupportedOwner"
            row["constraints"] = nil
            row["reasonCode"] = code
            row["blockReasonCode"] = code
            row["ownerState"] = error.ambiguous ? "ambiguous" : "unsupported"
            row["blockReasonDiagnostic"] = error.detail
            row["reason"] = error.ambiguous
                ? (BackendFiles.localizedText("hades2.worker.saveNarrative.the.target.path.has.duplicate.physical.records", zh ? "zh-CN" : "en"))
                : (BackendFiles.localizedText("hades2.worker.saveNarrative.the.saved.type.differs.from.this.field.type.edit.its.actual.type", zh ? "zh-CN" : "en"))
        }
        if staging {
            row["operations"] = error == nil ? ["set"] : []
            row["displayValue"] = String(describing: value)
            if status {
                // Core compares the whole logical field. A repeated status can
                // still repair an absent or contradictory completion record.
                row["value"] = [value, completed as Any? ?? NSNull()]
                row["reviewUsesInput"] = true
            }
        } else {
            row["_search"] = [cn, en, companion?.1, companion?.2, BackendFiles.localizedText("hades2.worker.saveQuest.fated.list.quests", "zh-CN"), BackendFiles.localizedText("hades2.worker.saveQuest.fated.list.quests", "en")].compactMap { $0 }
        }
        return row
    }

    static func rows(_ state: LuaValue, _ labels: Titles, story: Bool, includeAbsent: Bool,
                     source: Hades2SaveSources?) -> [SaveObject] {
        let owner = Result { try state.child("QuestStatus") }
        var observed = Set<String>()
        var visible = [String]()
        switch owner {
        case .success(let table?):
            guard case .table = table else { break }
            observed = Self.observed(table)
            visible = includeAbsent ? Hades2SaveCodec.questIDs.sorted() : observed.sorted()
        case .failure: visible = Hades2SaveCodec.questIDs.sorted()
        default: break
        }
        var rows = visible.map { name in
            var row = Self("quest:" + name, state: state)!.row(labels)
            if case .success = owner, includeAbsent, !observed.contains(name),
               !story || row["editable"] as? Bool == true {
                if !story {
                    row["_search"] = [labels.cn[name], labels.en[name]].compactMap { $0 }
                }
                row["state"] = "absent"
                row["reasonCode"] = "editableAbsent"
            }
            return row
        }
        if story {
            if includeAbsent, let source { observed.formUnion(source.knownQuests) }
            for name in observed.sorted() {
                for field in companions {
                    let id = "questObservation:" + field.0 + ":" + name
                    var row = Self(id, state: state)!.row(labels)
                    if includeAbsent, let source {
                        row["_search"] = (row["_search"] as! [String]) + source.questSearchTerms(name)
                    }
                    rows.append(row)
                }
            }
        }
        return rows
    }
}
