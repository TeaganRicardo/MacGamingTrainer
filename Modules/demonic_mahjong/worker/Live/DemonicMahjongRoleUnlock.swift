import Foundation

enum DemonicMahjongRoleUnlock {
    typealias Status = DemonicMahjongPatterns.Status

    struct Request {
        private let selection: DemonicMahjongPatterns.Request
        var owner: String { selection.owner }
        var catalog: [Int32] { selection.catalog }
        var requested: Int32 { selection.requested }
        var method: String { requested == 0 ? "unlock_all_characters" : "unlock_character" }
        var catalogString: String { catalog.map(String.init).joined(separator: ",") }
        var packet: String { "role_unlock:\(owner):\(requested):\(catalogString)" }

        init(method: String, params: BackendFields) throws {
            let single = method == "unlock_character"
            let singleIDKeys: Set<String> = ["profileOwner", "roleCatalog", "id"]
            let singleCharacterKeys: Set<String> = ["profileOwner", "roleCatalog", "character"]
            guard single || method == "unlock_all_characters",
                  (single ? (Set(params.keys) == singleIDKeys || Set(params.keys) == singleCharacterKeys)
                          : Set(params.keys) == ["profileOwner", "roleCatalog"]),
                  let catalog = params["roleCatalog"] else { throw WorkerFailure.invalid("Invalid current playable character catalog") }
            var mapped = params
            mapped.removeValue(forKey: "roleCatalog")
            if let character = mapped.removeValue(forKey: "character") { mapped["id"] = character }
            mapped["patternCatalog"] = catalog
            selection = try .init(method: single ? "unlock_pattern" : "unlock_all_patterns", params: mapped)
            guard selection.catalog.count <= 128 else { throw WorkerFailure.invalid("Invalid current playable character catalog") }
        }
        func admits(owner: String?, status: Status?) -> Bool { selection.admits(owner: owner,status: status) }

        func confirms(command: String, echoedOwner: String, requested: Int32, actual: Int32?,
                      statusOwner: String?, status: Status?) -> Bool {
            guard command == "role_unlock", echoedOwner == owner, requested == self.requested,
                  actual == requested, admits(owner: statusOwner,status: status), let status else { return false }
            return requested == 0 ? Set(status.unlocked) == Set(catalog) : status.unlocked.contains(requested)
        }
    }

    static func project(_ state: inout WorkbenchState, owner: String?, status: Status?, writable: Bool) {
        let unavailable = WorkbenchState.Text("demonicMahjong.issue.profileUnavailable")
        guard state.connected, let owner, DemonicMahjongProgression.validToken(owner),
              let status, status.consistent, status.catalog.count <= 128 else {
            state.controls["unlockCharacterChoice"] = .init(issue: unavailable, choices: [])
            state.controls["unlockCharacter"] = .init(issue: unavailable)
            state.controls["unlockAllCharacters"] = .init(issue: unavailable)
            return
        }
        let choices = status.catalog.map { id -> WorkbenchState.Choice in
            var names = [String:String]()
            for language in ["zh-CN","en"] {
                names[language] = BackendFiles.localizedTextIfPresent("demonicMahjong.saveEditor.role." + String(id),language)
                    ?? BackendFiles.localizedText("demonicMahjong.saveEditor.characterID",language,[String(id)])
            }
            return .init(id: String(id), names: names)
        }
        let binding: BackendFields = ["profileOwner": .string(owner), "roleCatalog": .string(status.encodedCatalog)]
        state.controls["unlockCharacterChoice"] = .init(choices: choices, selected: .string(choices[0].id), selectionOwner: binding)
        state.controls["unlockCharacter"] = .init(issue: writable ? nil : unavailable, binding: writable ? binding : nil)
        state.controls["unlockAllCharacters"] = .init(issue: writable ? nil : unavailable, binding: writable ? binding : nil)
    }
}
