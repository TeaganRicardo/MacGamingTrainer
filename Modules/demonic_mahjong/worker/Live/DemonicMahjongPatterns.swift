import Foundation

enum DemonicMahjongPatterns {
    struct Status: Codable {
        let catalog, unlocked: [Int32]
        var consistent: Bool {
            !catalog.isEmpty && catalog.count <= 512 && catalog.allSatisfy { $0 > 0 } &&
                Set(catalog).count == catalog.count && Set(unlocked).count == unlocked.count &&
                Set(unlocked).isSubset(of: Set(catalog))
        }
        var encodedCatalog: String { catalog.map(String.init).joined(separator: ",") }
    }

    struct Request {
        let owner: String
        let catalog: [Int32]
        let requested: Int32
        var method: String { requested == 0 ? "unlock_all_patterns" : "unlock_pattern" }

        init(method: String, params: BackendFields) throws {
            let single = method == "unlock_pattern"
            guard single || method == "unlock_all_patterns",
                  Set(params.keys) == Set(single ? ["profileOwner", "patternCatalog", "id"] : ["profileOwner", "patternCatalog"]),
                  case .string(let owner) = params["profileOwner"], DemonicMahjongProgression.validToken(owner),
                  case .string(let csv) = params["patternCatalog"] else {
                throw WorkerFailure.invalid("Invalid profile pattern catalog")
            }
            let parts = csv.split(separator: ",", omittingEmptySubsequences: false)
            let catalog = parts.compactMap { Int32($0) }
            guard catalog.count == parts.count,
                  Status(catalog: catalog, unlocked: []).consistent,
                  catalog.map(String.init).joined(separator: ",") == csv else {
                throw WorkerFailure.invalid("Invalid profile pattern catalog")
            }
            var requested: Int32 = 0
            if single {
                guard case .string(let selection) = params["id"], let id = Int32(selection), String(id) == selection,
                      catalog.contains(id) else { throw WorkerFailure.invalid("Invalid selected pattern") }
                requested = id
            }
            self.owner = owner
            self.catalog = catalog
            self.requested = requested
        }
        var packet: String { "pattern:\(owner):\(requested):\(catalog.map(String.init).joined(separator: ","))" }

        func admits(owner: String?, status: Status?) -> Bool {
            owner?.utf8.elementsEqual(self.owner.utf8) == true && status?.consistent == true &&
                status?.catalog == catalog
        }

        func confirms(command: String, echoedOwner: String, requested: Int32, actual: Int32?,
                      statusOwner: String?, status: Status?) -> Bool {
            guard command == "pattern", echoedOwner.utf8.elementsEqual(owner.utf8), requested == self.requested,
                  actual == requested, admits(owner: statusOwner, status: status), let status else { return false }
            return requested == 0 ? Set(status.unlocked) == Set(catalog) : status.unlocked.contains(requested)
        }
    }

    static func project(_ state: inout WorkbenchState, owner: String?, status: Status?, writable: Bool) {
        let unavailable = WorkbenchState.Text("demonicMahjong.issue.profileUnavailable")
        guard state.connected, let owner, DemonicMahjongProgression.validToken(owner),
              let status, status.consistent else {
            state.controls["unlockPatternChoice"] = .init(issue: unavailable, choices: [])
            state.controls["unlockPattern"] = .init(issue: unavailable)
            state.controls["unlockAllPatterns"] = .init(issue: unavailable)
            return
        }
        let choices = status.catalog.map { id -> WorkbenchState.Choice in
            var names = [String: String]()
            for language in ["zh-CN", "en"] {
                names[language] = BackendFiles.localizedTextIfPresent("demonicMahjong.pattern." + String(id), language)
                    ?? BackendFiles.localizedText("demonicMahjong.input.patternID", language, [String(id)])
            }
            return .init(id: String(id), names: names)
        }
        state.controls["unlockPatternChoice"] = .init(choices: choices, selected: .string(choices[0].id),
            selectionOwner: ["profileOwner": .string(owner), "patternCatalog": .string(status.encodedCatalog)])
        let binding: BackendFields? = writable ? ["profileOwner": .string(owner),
                                                  "patternCatalog": .string(status.encodedCatalog)] : nil
        state.controls["unlockPattern"] = .init(issue: writable ? nil : unavailable, binding: binding)
        state.controls["unlockAllPatterns"] = .init(issue: writable ? nil : unavailable, binding: binding)
    }
}
