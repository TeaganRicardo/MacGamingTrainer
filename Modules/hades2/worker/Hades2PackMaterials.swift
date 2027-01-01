import Foundation

/// The directory derived from the resident's ResourceData is independent of
/// mutable save counts. Send its full definition on changes and explicit reads.
struct Hades2PackMaterials {
    typealias Observation = WorkbenchState.ResourceObservation
    typealias Item = WorkbenchState.ResourceItem
    private struct Scope: Equatable {
        let gameVersion: Data?
        let generation: Data
        let owner: Data?
        let profile: Data?
    }
    private struct Directory: Equatable {
        let payload: BackendValue
        static func == (lhs: Self, rhs: Self) -> Bool { lhs.payload.sameWireIdentity(as: rhs.payload) }
    }
    private var gameVersion: Data?
    private var directory = VersionedObservationDirectory<Scope, Directory>()
    private var currentItems: Set<Data> = []

    mutating func observe(_ state: BackendFields, ownerToken: String?, forceCatalog: Bool = false) -> Observation {
        if let version = Hades2PackWorkbench.string(state["version"]), !version.isEmpty {
            gameVersion = Data(version.utf8)
        }
        let live = state["connected"] == .bool(true) &&
            state["hasCurrentRuntimeObservations"] != .bool(false)
        let nextGeneration = live ? Hades2PackWorkbench.string(state["catalogGeneration"]) : nil
        let nativeScopes = Hades2PackWorkbench.object(state["metricOwnerScope"])
        let nativeProfile = Hades2PackWorkbench.string(Hades2PackWorkbench.object(nativeScopes["profile"])["token"])
        let nextProfile = nextGeneration.flatMap { generation in
            nativeProfile.flatMap { $0.utf8.starts(with: (generation + ":metric:profile:").utf8) ? $0 : nil }
        }
        let validOwner = ownerToken != nil && nextGeneration != nil && nextProfile != nil && state["status"] != .string("restart_required")
        let canEdit = validOwner &&
            Hades2PackWorkbench.object(state["capabilities"])["setResource"] == .bool(true)
        let rows = live ? Hades2PackWorkbench.rows(state["resources"]).filter {
            Hades2PackWorkbench.string($0["id"]) != "Money" && Hades2PackWorkbench.number($0["count"]) != nil
        } : []
        // A live directory without an editable profile can be shown read-only.
        // A missing observation cannot supply an earlier owner's directory.
        let scope = nextGeneration.map {
            Scope(gameVersion: gameVersion, generation: Data($0.utf8), owner: ownerToken.map { Data($0.utf8) },
                  profile: nextProfile.map { Data($0.utf8) })
        }
        let published = directory.observe(Self.catalog(rows).map(Directory.init), for: scope, force: forceCatalog)
        currentItems = []
        let desiredLocks = Hades2PackWorkbench.object(Hades2PackWorkbench.object(state["desiredLocks"])["resources"])
        let residentLocks = Hades2PackWorkbench.object(Hades2PackWorkbench.object(state["residentDesiredLocks"])["resourceLocks"])
        var items: [String: Item] = [:]
        if validOwner, let generation = nextGeneration, let profile = nextProfile, let catalogVersion = directory.revision {
            for row in rows {
                guard let id = Hades2PackWorkbench.string(row["id"]),
                      let value = Hades2PackWorkbench.number(row["count"]) else { continue }
                let residentLocked: Bool? = if case .bool(let flag) = row["locked"] { flag } else { nil }
                let target = Hades2PackWorkbench.number(desiredLocks[id])?.number
                let selected: Bool? = target != nil ? true : residentLocked
                let active = residentLocked == true && target != nil
                    && Hades2PackWorkbench.number(residentLocks[id])?.number == target && value.number == target
                if canEdit { currentItems.insert(Data(id.utf8)) }
                items[id] = .init(value: value, locked: selected, active: active,
                    issue: canEdit ? nil : .init("host.workbench.unavailable"),
                    binding: canEdit ? [
                        "expectedGeneration": .string(generation),
                        "expectedResourceVersion": .string(catalogVersion),
                        "expectedMetricOwner": .string(profile)
                    ] : nil)
            }
        }
        return .init(catalogVersion: directory.revision,
                     catalog: published?.payload, items: items,
                     refreshNeeded: nil, missingIssue: .init("host.workbench.unavailable"))
    }

    /// Directory identity and the loaded native inventory are independent:
    /// the same game PID, resident generation and resource catalog may
    /// describe a different profile. The native action rechecks this token.
    func admits(_ resource: String, version: String?, ownerToken: String?, profileToken: String?) -> Bool {
        guard let scope = directory.scope, let ownerToken, scope.owner == Data(ownerToken.utf8),
              let profileToken, scope.profile == Data(profileToken.utf8),
              let version, let revision = directory.revision else { return false }
        return revision.utf8.elementsEqual(version.utf8) && currentItems.contains(Data(resource.utf8))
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
