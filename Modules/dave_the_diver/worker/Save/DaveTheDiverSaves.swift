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

    // The same numeric directory name in both roots need not identify
    // the same account. Never include directory names in presentations.
    private struct Source {
        let id: String
        let key: String
        let files: Int
        let directories: Int
    }

    private static func sources(_ files: [SaveFile]) -> [Source] {
        [("local", "daveTheDiver.saves.local"), ("steam", "daveTheDiver.saves.steam")].map { root, name in
            let members = files.filter { $0.key.rootID == root }
            let accounts = Set(members.compactMap { $0.key.relativePath.split(separator: "/").first })
            return Source(id: root, key: name, files: members.count, directories: accounts.count)
        }
    }

    static func inventory(_ files: [SaveFile]) -> [[String: Any]] {
        sources(files).map { source in
            let found = source.files > 0
            return [
                "id": source.id, "name": source.key, "ok": found,
                "status": found ? "passed" : "unknown",
                "detail": found ? "daveTheDiver.saves.count" : "daveTheDiver.saves.empty",
                "detailArguments": found ? [String(source.files), String(source.directories)] : []
            ]
        }
    }

    /// Describe the captured files, without inferring playable slots or cloud sync.
    func describeSnapshot(files: [SaveFile], createdAt: String) -> [String: Any]? {
        let captured = Self.sources(files).filter { $0.files > 0 }
        guard !captured.isEmpty else { return nil }
        let time = createdAt.replacingOccurrences(of: "T", with: " ")
        func label(chinese: Bool) -> (name: String, details: [String]) {
            let names = captured.map { source in
                source.id == "local" ? (chinese ? "本地存档" : "Local saves") : (chinese ? "Steam 缓存" : "Steam cache")
            }
            let details = zip(names, captured).map { name, source in
                if chinese { return "\(name) · \(source.files) 个文件 · \(source.directories) 个账号目录" }
                let files = source.files == 1 ? "1 file" : "\(source.files) files"
                let folders = source.directories == 1 ? "1 account folder" : "\(source.directories) account folders"
                return "\(name) · \(files) · \(folders)"
            }
            return (time + " · " + names.joined(separator: " + "), details)
        }
        let english = label(chinese: false)
        let chinese = label(chinese: true)
        let localized: [String: [String: Any]] = [
            "en": ["name": english.name, "details": english.details],
            "zh-CN": ["name": chinese.name, "details": chinese.details]
        ]
        return ["defaultName": english.name, "nameDetails": english.details, "localizedPresentation": localized]
    }
}
