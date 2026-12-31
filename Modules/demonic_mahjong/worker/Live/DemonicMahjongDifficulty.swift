import Foundation

enum DemonicMahjongDifficulty {
    struct Status: Codable {
        let count, highest, enabled: Int32
        var consistent: Bool {
            (1...128).contains(count) && highest >= -1 &&
                enabled == (highest >= count - 2 ? count - 1 : highest + 1)
        }
    }

    struct Request {
        let owner: String
        let count, requested: Int32
        var method: String { "unlock_difficulty" }
        var packet: String { "difficulty:\(owner):\(requested):\(count)" }

        init(params: BackendFields) throws {
            guard Set(params.keys) == ["profileOwner", "difficultyCount", "id"],
                  case .string(let owner) = params["profileOwner"], DemonicMahjongProgression.validToken(owner),
                  let number = params["difficultyCount"]?.number, let count = Int32(exactly: number),
                  (1...128).contains(count),
                  case .string(let id) = params["id"], let requested = Int32(id), String(requested) == id,
                  requested >= 0, requested < count else {
                throw WorkerFailure.invalid("Invalid current profile difficulty choice")
            }
            self.owner = owner; self.count = count; self.requested = requested
        }

        func admits(owner: String?, status: Status?) -> Bool {
            owner?.utf8.elementsEqual(self.owner.utf8) == true && status?.consistent == true && status?.count == count
        }

        func confirms(command: String, echoedOwner: String, requested: Int32, actual: Int32?,
                      statusOwner: String?, status: Status?) -> Bool {
            guard command == "difficulty", echoedOwner == owner, requested == self.requested,
                  admits(owner: statusOwner, status: status), let status, let actual else { return false }
            return actual == status.enabled && actual >= requested
        }
    }

    static func project(_ state: inout WorkbenchState, owner: String?, status: Status?, writable: Bool) {
        let unavailable = WorkbenchState.Text(state.connected ? "demonicMahjong.issue.profileUnavailable" : "demonicMahjong.issue.notConnected")
        guard state.connected, let owner, DemonicMahjongProgression.validToken(owner),
              let status, status.consistent else {
            state.controls["unlockDifficultyChoice"] = .init(issue: unavailable, choices: [])
            state.controls["unlockDifficulty"] = .init(issue: unavailable)
            return
        }
        let binding: BackendFields = ["profileOwner": .string(owner), "difficultyCount": .integer(Int64(status.count))]
        let choices = (0..<status.count).map { id -> WorkbenchState.Choice in
            let names = Dictionary(uniqueKeysWithValues: ["zh-CN", "en"].map { language in
                (language, BackendFiles.localizedText("demonicMahjong.choice.difficultyIndex", language, [String(id)]))
            })
            let detail: [WorkbenchState.Text] = [.init(id <= status.enabled ? "demonicMahjong.choice.unlocked" : "demonicMahjong.choice.locked")]
            return .init(id: String(id), names: names, detail: detail)
        }
        let next = min(status.enabled+1, status.count-1)
        state.controls["unlockDifficultyChoice"] = .init(choices: choices, selected: .string(String(next)), selectionOwner: binding)
        state.controls["unlockDifficulty"] = .init(issue: writable ? nil : unavailable, binding: writable ? binding : nil)
    }
}
