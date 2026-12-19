import Foundation

/// The two Steam directories use different account identifiers. Keep the full
/// root and relative path for every file, even for identical slot names.
struct DaveTheDiverSaves: SaveProvider {
    func resolve(roots: [String: URL], declared: [SaveFile]) throws -> [SaveKey] {
        declared.compactMap { file in
            let parts = file.key.relativePath.split(separator: "/")
            guard let account = parts.first, account.wholeMatch(of: #/[0-9]+/#) != nil,
                  let name = parts.last,
                  name.wholeMatch(of: #/GameSave_[0-9]{2}_[A-Z]{2}(_o)?\.sav/#) != nil else { return nil }
            return file.key
        }
    }

    /// Expose only aggregate counts. A file, a slot and a playable save are
    /// different things, and the Steam cache says nothing about cloud sync.
    static func inventory(_ files: [SaveFile]) -> [[String: Any]] {
        [("local", "daveTheDiver.saves.local"), ("steam", "daveTheDiver.saves.steam")].map { root, name in
            let members = files.filter { $0.key.rootID == root }
            let accounts = Set(members.compactMap { $0.key.relativePath.split(separator: "/").first })
            return [
                "id": root, "name": name, "ok": !members.isEmpty,
                "status": members.isEmpty ? "unknown" : "passed",
                "detail": members.isEmpty ? "daveTheDiver.saves.empty" : "daveTheDiver.saves.count",
                "detailArguments": members.isEmpty ? [] : [String(members.count), String(accounts.count)]
            ]
        }
    }
}
