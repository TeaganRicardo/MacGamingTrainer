import Foundation

enum DemonicMahjongRoles {
    struct Row: Codable, Equatable {
        let id, level, active, passive: Int32
        let pool, exclusive: Bool
        var consistent: Bool { id > 0 && (1...7).contains(level) && (1...3).contains(active) && (1...3).contains(passive) }
    }
    static func consistent(_ rows: [Row]) -> Bool {
        rows.count <= 128 && rows.allSatisfy(\.consistent) &&
            zip(rows, rows.dropFirst()).allSatisfy { $0.id < $1.id }
    }
    static func roster(_ rows: [Row]) -> String { rows.map { String($0.id) }.joined(separator: ",") }

    struct Request {
        enum Kind { case level, active, passive }
        let owner: String
        let roster: [Int32]
        let id, target: Int32
        let kind: Kind
        var method: String {
            switch kind {
            case .level: id == 0 ? "max_character_levels" : "raise_character_level"
            case .active: "set_active_skill_level"
            case .passive: "set_passive_skill_level"
            }
        }
        var nativeCommand: String {
            switch kind {
            case .level: "role_level"
            case .active: "role_skill_active"
            case .passive: "role_skill_passive"
            }
        }

        init(method: String, params: BackendFields) throws {
            let kind: Kind
            switch method {
            case "raise_character_level", "max_character_levels": kind = .level
            case "set_active_skill_level": kind = .active
            case "set_passive_skill_level": kind = .passive
            default: throw WorkerFailure.invalid("Invalid profile character operation")
            }
            let single = method != "max_character_levels"
            guard
                  Set(params.keys) == Set(single ? ["profileOwner", "roleRoster", "character", "level"] : ["profileOwner", "roleRoster"]),
                  case .string(let owner) = params["profileOwner"], DemonicMahjongProgression.validToken(owner),
                  case .string(let csv) = params["roleRoster"] else { throw WorkerFailure.invalid("Invalid profile character roster") }
            let parts = csv.split(separator: ",", omittingEmptySubsequences: false)
            let roster = parts.compactMap { Int32($0) }
            guard roster.count == parts.count, !roster.isEmpty, roster.count <= 128,
                  roster.allSatisfy({ $0 > 0 }), zip(roster, roster.dropFirst()).allSatisfy({ $0 < $1 }),
                  roster.map(String.init).joined(separator: ",") == csv else { throw WorkerFailure.invalid("Invalid profile character roster") }
            var id: Int32 = 0, target: Int32 = 7
            if single {
                guard case .string(let selection) = params["character"], let chosen = Int32(selection), String(chosen) == selection,
                      roster.contains(chosen), let value = params["level"]?.number, let level = Int32(exactly: value),
                      (1...(kind == .level ? 7 : 3)).contains(level) else { throw WorkerFailure.invalid("Invalid character level") }
                id = chosen; target = level
            }
            self.owner = owner; self.roster = roster; self.id = id; self.target = target; self.kind = kind
        }
        var rosterString: String { roster.map(String.init).joined(separator: ",") }
        var packet: String { "\(nativeCommand):\(owner):\(id):\(target):\(rosterString)" }

        func admits(owner: String?, rows: [Row]?) -> Bool {
            guard owner?.utf8.elementsEqual(self.owner.utf8) == true, let rows,
                  DemonicMahjongRoles.consistent(rows), rows.map(\.id) == roster else { return false }
            return kind != .level || rows.filter { id == 0 || $0.id == id }.allSatisfy { $0.level <= target }
        }
        func confirms(command: String, echoedOwner: String, echoedID: String,
                      requested: Int32, actual: Int32?, statusOwner: String?, rows: [Row]?) -> Bool {
            guard command == nativeCommand, echoedOwner == owner, echoedID == String(id),
                  requested == target, actual == target, admits(owner: statusOwner, rows: rows), let rows else { return false }
            return rows.filter { id == 0 || $0.id == id }.allSatisfy {
                (kind == .active ? $0.active : kind == .passive ? $0.passive : $0.level) == target &&
                    (id != 0 || ($0.active == 3 && $0.passive == 3))
            }
        }
    }

    static func project(_ state: inout WorkbenchState, owner: String?, rows: [Row]?, writable: Bool) {
        let unavailable = WorkbenchState.Text("demonicMahjong.issue.profileUnavailable")
        guard state.connected, let owner, DemonicMahjongProgression.validToken(owner),
              let rows, consistent(rows), !rows.isEmpty else {
            state.controls["characterLevelSubject"] = .init(issue: unavailable, choices: [])
            for id in ["characterLevel", "activeSkillLevel", "passiveSkillLevel", "setCharacterLevel", "maxCharacterLevels", "setActiveSkillLevel", "setPassiveSkillLevel"] {
                state.controls[id] = .init(issue: unavailable)
            }
            return
        }
        let binding: BackendFields = ["profileOwner": .string(owner), "roleRoster": .string(roster(rows))]
        let choices = rows.map { row -> WorkbenchState.Choice in
            var names = [String: String]()
            for language in ["zh-CN", "en"] {
                names[language] = BackendFiles.localizedTextIfPresent("demonicMahjong.saveEditor.role." + String(row.id), language)
                    ?? BackendFiles.localizedText("demonicMahjong.saveEditor.characterID", language, [String(row.id)])
            }
            return .init(id: String(row.id), names: names)
        }
        state.controls["characterLevelSubject"] = .init(choices: choices, selected: .string(choices[0].id), selectionOwner: binding)
        state.controls["characterLevel"] = .init(variants: Dictionary(uniqueKeysWithValues: rows.map {
            (String($0.id), .init(value: .integer(Int64($0.level)), minimum: .integer(Int64($0.level)), ceiling: .integer(7), inputEnabled: writable))
        }))
        for (control, key) in [("activeSkillLevel", \Row.active), ("passiveSkillLevel", \Row.passive)] {
            state.controls[control] = .init(variants: Dictionary(uniqueKeysWithValues: rows.map {
                (String($0.id), .init(value: .integer(Int64($0[keyPath: key])), minimum: .integer(1), ceiling: .integer(3), inputEnabled: writable))
            }))
        }
        state.controls["setCharacterLevel"] = .init(issue: writable ? nil : unavailable,
            binding: writable ? binding : nil, allowedSubjects: writable ? choices.map(\.id) : [])
        state.controls["maxCharacterLevels"] = .init(issue: writable ? nil : unavailable, binding: writable ? binding : nil)
        for id in ["setActiveSkillLevel", "setPassiveSkillLevel"] {
            state.controls[id] = .init(issue: writable ? nil : unavailable,
                binding: writable ? binding : nil, allowedSubjects: writable ? choices.map(\.id) : [])
        }
    }
}
