import Foundation

/// The native reset removes a verified set of records; editing a playback bit never does this.
struct Hades2SaveDialogueReset {
    enum Denial: String, Error {
        case sourceUnavailable, notResettable, notPlayed, companionMissing, giftHistory, giftLinked
        case currentRun, linkedHistory, ambiguousOwner
        var reason: String {
            switch self {
            case .sourceUnavailable: return "Game source missing or reset-manifest mismatch; native context unavailable."
            case .notResettable: return "Save Editor dialogue identity is not a native reset target."
            case .notPlayed: return "Save Editor dialogue must be a played record."
            case .companionMissing: return "Save Editor dialogue companion history is unavailable."
            case .giftHistory: return "Save Editor gift dialogue history is malformed or ambiguous."
            case .giftLinked: return "Save Editor gift-linked dialogue cannot be reset alone."
            case .currentRun: return "Save Editor current-run dialogue history is malformed."
            case .linkedHistory: return "Save Editor linked dialogue history is malformed."
            case .ambiguousOwner: return "Save Editor dialogue owner has duplicate keys."
            }
        }
        var failure: SaveFailure {
            self == .sourceUnavailable
                ? SaveFailure("invalid_request", "hades2.saveEditor.error.evidenceUnavailable", reason)
                : SaveFailure(rawValue, "hades2.saveEditor.investigate.block." + rawValue, reason)
        }
    }
    struct Intent { let sourceHash: String }
    struct Owner {
        let path: [String], choice: Bool, english: String, chinese: String
        var key: String { path.joined(separator: ".") }
    }
    static let main = ["GameState", "TextLinesRecord"]
    static let gifts = ["GameState", "GiftTextLinesOrderRecord"]
    static let companions = [
        Owner(path: ["GameState", "TextLinesChoiceRecord"], choice: true, english: "Scene choice", chinese: "剧情选择"),
        Owner(path: ["CurrentRun", "TextLinesRecord"], choice: false,
              english: "Current run · Played scene", chinese: "当前挑战 · 已播放剧情"),
        Owner(path: ["CurrentRun", "HubTextLinesRecord"], choice: false,
              english: "Current run · Hub dialogue", chinese: "当前挑战 · 营地对话"),
        Owner(path: ["CurrentRun", "TextLinesChoiceRecord"], choice: true,
              english: "Current run · Scene choice", chinese: "当前挑战 · 剧情选择"),
        Owner(path: ["CurrentRun", "CurrentRoom", "TextLinesRecord"], choice: false,
              english: "Current room · Played scene", chinese: "当前区域 · 已播放剧情"),
    ]

    struct Authority {
        let lines: LuaValue
        private var giftScenes = Set<Data>()
        private var records = [(Owner, LuaValue)]()

        init(_ file: Hades2SaveDocument) throws {
            let root = file.values[0]
            guard let state = try root.child("GameState"), case .table = state, let lines = try state.child("TextLinesRecord"), case .table = lines,
                  let history = try state.child("GiftTextLinesOrderRecord"), case .table = history,
                  let choices = try state.child("TextLinesChoiceRecord"), case .table = choices
            else { throw Denial.companionMissing }
            self.lines = lines
            var people = Set<Data>()
            for (person, gifts) in history.entries {
                guard case .string(let key) = person, people.insert(key).inserted, case .table = gifts
                else { throw Denial.giftHistory }
                var indices = Set<Double>()
                for (index, scene) in gifts.entries {
                    guard case .number(let bits) = index, case .string(let name) = scene else { throw Denial.giftHistory }
                    let value = Double(bitPattern: bits)
                    guard value.isFinite, value >= 1, value.rounded() == value, indices.insert(value).inserted
                    else { throw Denial.giftHistory }
                    giftScenes.insert(name)
                }
            }
            records = [(companions[0], choices)]
            for owner in companions.dropFirst() {
                var table: LuaValue? = root
                for field in owner.path {
                    switch table {
                    case nil, .null: table = nil
                    case let parent?:
                        guard case .table = parent else { throw Denial.currentRun }
                        table = try parent.child(field)
                    }
                }
                switch table {
                case nil, .null: break
                case let parent?:
                    guard case .table = parent else { throw Denial.currentRun }
                    records.append((owner, parent))
                }
            }
        }

        func plan(_ name: String, requirePlayed: Bool = true) throws -> Hades2SaveDialogueReset {
            let id = Data(name.utf8)
            guard Hades2SaveNarrative.storyIDs.contains(id) else { throw Denial.notResettable }
            if requirePlayed { guard case .boolean(true)? = try lines.child(name) else { throw Denial.notPlayed } }
            guard !giftScenes.contains(id) else { throw Denial.giftLinked }
            var effects = [(owner: Owner, before: Any)]()
            var removals = [main + [name]]
            for (owner, table) in records {
                guard let value = try table.child(name) else { continue }
                removals.append(owner.path + [name])
                switch value {
                case .null: break
                case .boolean(let value) where !owner.choice: effects.append((owner, value))
                case .string(let bytes) where owner.choice:
                    guard let before = String(data: bytes, encoding: .utf8) else { throw Denial.linkedHistory }
                    effects.append((owner, before))
                default: throw Denial.linkedHistory
                }
            }
            return .init(name: name, removals: removals, links: effects)
        }
    }

    let name: String
    let removals: [[String]]
    let links: [(owner: Owner, before: Any)]
    var id: String { "dialogueReset:" + name }

    static func capture(_ file: Hades2SaveDocument) -> Result<Authority, Denial> {
        do { return .success(try Authority(file)) }
        catch let reason as Denial { return .failure(reason) }
        catch LuaValue.Lookup.ambiguous { return .failure(.ambiguousOwner) }
        catch { return .failure(.companionMissing) }
    }

    static func resolve(_ name: String, _ authority: Result<Authority, Denial>) -> Result<Self, Denial> {
        do { return .success(try authority.get().plan(name)) }
        catch let reason as Denial { return .failure(reason) }
        catch { return .failure(.ambiguousOwner) }
    }

    static func row(_ name: String, played: Bool, editable: Bool, zh: Bool) -> SaveObject {
        let title = (zh ? "重置剧情事件 · " : "Reset narrative event · ") + name
        return ["id": "dialogueReset:" + name, "rawId": name, "domain": "dialogue", "path": main + [name],
                "name": title, "englishName": "Reset narrative event · " + name, "value": played,
                "valueType": "boolean", "choices": [false], "editable": editable, "reasonCode": editable ? "editable" : "notPlayed",
                "mutationKinds": editable ? ["set"] : [], "group": zh ? "对话历史" : "Dialogue history"]
    }

    static let conflict = SaveFailure("invalid_request", "hades2.saveEditor.error.typedLuaConflict",
        "The dialogue reset and another edit own the same saved record.")

    static func check(_ name: String, raw: Hades2SaveAdvanced.RawPaths) throws {
        for owner in [main] + companions.map(\.path) { try raw.check(owner + [name]) }
    }

    func effects(zh: Bool) -> [(raw: SaveObject, localized: SaveObject)] {
        links.map { owner, before in
            let key = owner.key
            let suffix = (owner.path[0] == "GameState" ? "" : key + ":") + name
            let raw: SaveObject = ["id": "linked:dialogue:" + suffix, "domain": "dialogue", "rawId": name,
                                   "name": key + " · " + name, "operation": "unset", "before": before, "after": NSNull()]
            var localized = raw
            localized["name"] = zh ? owner.chinese : owner.english
            return (raw, localized)
        }
    }
}
