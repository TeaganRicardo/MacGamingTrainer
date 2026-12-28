import Foundation

/// The directory derived from the resident's ResourceData is independent of
/// mutable save counts. Send its full definition on changes and explicit reads.
struct Hades2PackMaterials {
    typealias Observation = WorkbenchState.ResourceObservation
    typealias Item = WorkbenchState.ResourceItem
    private var gameVersion: String?
    private var catalogVersion: String?
    private var directory: BackendValue?
    private var generation: String?
    private var owner: String?
    private var profile: String?
    private var currentItems: Set<String> = []

    mutating func observe(_ state: BackendFields, ownerToken: String?, forceCatalog: Bool = false) -> Observation {
        let version = Hades2PackWorkbench.string(state["version"])
        if let version, !version.isEmpty, gameVersion != version {
            gameVersion = version
            directory = nil
            generation = nil
            owner = nil
            profile = nil
            catalogVersion = UUID().uuidString
        }
        let live = state["connected"] == .bool(true) &&
            state["hasCurrentRuntimeObservations"] != .bool(false)
        let nextGeneration = live ? Hades2PackWorkbench.string(state["catalogGeneration"]) : nil
        let nativeScopes = Hades2PackWorkbench.object(state["metricOwnerScope"])
        let nativeProfile = Hades2PackWorkbench.string(Hades2PackWorkbench.object(nativeScopes["profile"])["token"])
        let nextProfile = nextGeneration.flatMap { generation in
            nativeProfile.flatMap { $0.hasPrefix(generation + ":metric:profile:") ? $0 : nil }
        }
        let validOwner = ownerToken != nil && nextGeneration != nil && nextProfile != nil && state["status"] != .string("restart_required")
        let canEdit = validOwner &&
            Hades2PackWorkbench.object(state["capabilities"])["setResource"] == .bool(true)
        let rows = live ? Hades2PackWorkbench.rows(state["resources"]).filter {
            Hades2PackWorkbench.string($0["id"]) != "Money" && Hades2PackWorkbench.number($0["count"]) != nil
        } : []
        let newDirectory = Self.catalog(rows)
        let ownerChanged = generation.map { Data($0.utf8) } != nextGeneration.map { Data($0.utf8) }
            || owner.map { Data($0.utf8) } != ownerToken.map { Data($0.utf8) }
            || profile.map { Data($0.utf8) } != nextProfile.map { Data($0.utf8) }
        let directoryChanged = newDirectory != nil && newDirectory != directory
        if let newDirectory, directoryChanged || ownerChanged || catalogVersion == nil {
            directory = newDirectory
            catalogVersion = UUID().uuidString
        }
        generation = validOwner && newDirectory != nil ? nextGeneration : nil
        owner = generation != nil ? ownerToken : nil
        profile = generation != nil ? nextProfile : nil
        currentItems = []
        var items: [String: Item] = [:]
        if let generation, let profile, let catalogVersion, newDirectory != nil {
            for row in rows {
                guard let id = Hades2PackWorkbench.string(row["id"]),
                      let value = Hades2PackWorkbench.number(row["count"]) else { continue }
                let locked: Bool? = if case .bool(let flag) = row["locked"] { flag } else { nil }
                if canEdit { currentItems.insert(id) }
                items[id] = .init(value: value, locked: locked,
                    issue: canEdit ? nil : .init("host.workbench.unavailable"),
                    binding: canEdit ? [
                        "expectedGeneration": .string(generation),
                        "expectedResourceVersion": .string(catalogVersion),
                        "expectedMetricOwner": .string(profile)
                    ] : nil)
            }
        }
        let sendDirectory = forceCatalog || directoryChanged || ownerChanged
        return .init(catalogVersion: catalogVersion,
                     catalog: sendDirectory ? directory : nil, items: items,
                     refreshNeeded: nil, missingIssue: .init("host.workbench.unavailable"))
    }

    /// Directory identity and the loaded native inventory are independent:
    /// the same game PID, resident generation and resource catalog may
    /// describe a different profile. The native action rechecks this token.
    func admits(_ resource: String, version: String?, ownerToken: String?, profileToken: String?) -> Bool {
        guard generation != nil, let owner, let ownerToken, owner.utf8.elementsEqual(ownerToken.utf8),
              let profile, let profileToken, profile.utf8.elementsEqual(profileToken.utf8),
              let version, let catalogVersion else { return false }
        return version.utf8.elementsEqual(catalogVersion.utf8) && currentItems.contains(resource)
    }

    private static func catalog(_ rows: [BackendFields]) -> BackendValue? {
        var groups: [BackendValue] = [], items: [BackendValue] = []
        var seen: Set<String> = []
        for row in rows.sorted(by: {
            ($0["sortOrder"]?.number ?? .infinity) < ($1["sortOrder"]?.number ?? .infinity)
        }) {
            guard let id = Hades2PackWorkbench.string(row["id"]), !id.isEmpty else { continue }
            let group = nonempty(row["sectionId"]) ?? nonempty(row["sectionKind"]) ?? "resources"
            if seen.insert(group).inserted {
                groups.append(.object(["id": .string(group), "names": bilingual(row, english: "englishSectionTitle", chinese: "sectionTitle", fallback: "hades2.resource.sectionDefault")]))
            }
            var item: BackendFields = [
                "id": .string(id), "group": .string(group),
                "names": bilingual(row, english: "englishName", chinese: "name", fallback: "hades2.resource.unnamed"),
                "params": .object(["resource": .string(id)])
            ]
            if let descriptions = Hades2PackScenes.description(row) {
                item["descriptions"] = .object(descriptions.mapValues(BackendValue.string))
            }
            items.append(.object(item))
        }
        return items.isEmpty ? nil : .object(["groups": .array(groups), "items": .array(items)])
    }

    private static func nonempty(_ value: BackendValue?) -> String? {
        Hades2PackWorkbench.string(value).flatMap { $0.isEmpty ? nil : $0 }
    }

    private static func bilingual(_ row: BackendFields, english: String, chinese: String, fallback: String) -> BackendValue {
        let en = nonempty(row[english]), zh = nonempty(row[chinese])
        return .object([
            "en": .string(en ?? zh ?? BackendFiles.localizedText(fallback, "en")),
            "zh-CN": .string(zh ?? en ?? BackendFiles.localizedText(fallback, "zh-CN"))
        ])
    }
}
