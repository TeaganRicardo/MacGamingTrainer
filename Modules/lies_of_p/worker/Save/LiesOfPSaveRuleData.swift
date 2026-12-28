import Foundation

/// Use one declaration for build identity and resource authority. Standalone
/// fixtures supply a temporary manifest through their own WorkerConfiguration.
enum LiesOfPSaveData {
    static let declaration: (paths: [String], steamBuildID: String?)? = {
        guard let manifest = try? BackendFiles.moduleManifest(at: WorkerConfiguration.manifestURL) else { return nil }
        let paths: [String]
        if manifest["packSchemaVersion"] != nil {
            guard let resources = manifest["resources"] as? [String] else { return nil }
            paths = resources
        } else {
            guard let resources = manifest["appResources"] as? [[String: Any]] else { return nil }
            paths = resources.compactMap { $0["destination"] as? String }
            guard paths.count == resources.count else { return nil }
        }
        let build = manifest["supportedBuild"] as? [String: Any]
        return (paths, build?["steamBuildID"] as? String)
    }()

    static func data(_ name: String) -> Data? {
        guard declaration?.paths.filter({ $0 == name }).count == 1,
              let root = try? SaveDirectory(root: WorkerConfiguration.manifestURL.deletingLastPathComponent()),
              let handle = try? root.openFile(name) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 2 * 1024 * 1024 + 1),
              data.count > 0, data.count <= 2 * 1024 * 1024, root.isCurrent else { return nil }
        return data
    }
}

/// Exact version-bound derived scalars only; not raw game asset archives.
/// PCInfo SHA256 8cc950a29622ec8187b7103f70d562d49a598b3e89cb2bc7c8f39d47cefe92f9.
/// ItemInfo SHA256 4eb5f8670f468bda5e8a8ca27004fb439a81dc734af04b0e03d8f20fee30edc1.
/// Weapon cap SHA256 4257e7deb440f4159cbfba6f8a9c6a1aab59792a369edc932ea2ff8c3a0c98d1.
extension LiesOfPSaveRules {
    static let stock: LiesOfPSaveRules = {
        guard let data = LiesOfPSaveData.data("save_rules.json"),
              saveHash(data) == "2518e6574a4ca4d7fea7cbcea18451c13f1ed5b2f048a5b6e612ec52f0f5266c",
              let rules = try? JSONDecoder().decode(LiesOfPSaveRules.self, from: data),
              rules.schemaVersion == 1, rules.steamBuildID == LiesOfPSaveData.declaration?.steamBuildID else {
            return LiesOfPSaveRules(schemaVersion: 0, steamBuildID: "", levelStart: 0,
                cumulative: [], classes: [:], allowedTotals: [:], humanity: [],
                humanityMax: -1, stackMaxima: [:], handlePairs: [:], bladeMaxima: [:])
        }
        return rules
    }()
}

private struct LiesOfPSaveNames: Decodable {
    struct Label: Decodable {
        let en, chinese: String
        enum CodingKeys: String, CodingKey { case en, chinese = "zh-CN" }
    }
    let schemaVersion: Int
    let items: [String: Label]
    let weapons: [String: [String: Label]]
    static let catalog: Self? = {
        guard let data = LiesOfPSaveData.data("item_names.json"),
              saveHash(data) == "46a728a30e15417cb2a6dcbab9c99e5fa4a67e0380e53307c43a46a09d23626f",
              let table = try? JSONDecoder().decode(Self.self, from: data), table.schemaVersion == 1 else { return nil }
        return table
    }()
}

extension LiesOfPSaveData {
    static func names(code: String, blade: String?) -> (en: String, chinese: String)? {
        // Swift dictionaries compare canonically equivalent strings. A
        // non-ASCII alias must never inherit a stock item's edit bounds.
        func catalogComponent(_ value: String) -> Bool {
            !value.isEmpty && value.utf8.count <= 128 && value.utf8.allSatisfy {
                (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 95
            } && value.caseInsensitiveCompare("None") != .orderedSame
        }
        guard catalogComponent(code), blade.map(catalogComponent) ?? true,
              let catalog = LiesOfPSaveNames.catalog else { return nil }
        func valid(_ label: LiesOfPSaveNames.Label?) -> LiesOfPSaveNames.Label? {
            guard let label, !label.en.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !label.chinese.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return label
        }
        if let blade {
            if let name = valid(catalog.weapons[code]?[blade]) { return (name.en, name.chinese) }
            // Exact separate part labels describe the persisted pair; do not
            // claim a conjectured assembled weapon's official full name.
            guard let handle = valid(catalog.items[code]), let edge = valid(catalog.items[blade]) else { return nil }
            return (handle.en + " / " + edge.en, handle.chinese + " / " + edge.chinese)
        }
        guard let label = valid(catalog.items[code]) else { return nil }
        return (label.en, label.chinese)
    }
}
