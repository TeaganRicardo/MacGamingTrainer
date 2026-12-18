import Foundation
import Observation
import TrainerCore

/// Display-only definitions used to browse the workbench even while detached.
@MainActor
@Observable
final class HadesWorkbenchDisplayCatalog {
    private(set) var resources: [HadesResourceDefinition] = []
    private(set) var worldTerms: [String: [String: String]] = [:]
    private var worldDescriptions: [String: [String: String]] = [:]
    private var traitDescriptions: [String: [String: String]] = [:]
    private var traitNames: [String: [String: String]] = [:]

    func seedResources(_ definitions: [HadesResourceDefinition]) {
        resources = definitions
    }

    func apply(_ payload: HadesCatalogPayload, shipped: [HadesResourceDefinition]?) {
        let nextResources = Self.reconcileResources(received: payload.resourceCatalog, shipped: shipped)
        let nextTerms = payload.worldTerms ?? [:]
        let nextWorldDescriptions = payload.worldDescriptions ?? [:]
        let nextTraitDescriptions = payload.traitDescriptions ?? [:]
        let nextTraitNames = payload.traitNames ?? [:]
        if resources != nextResources { resources = nextResources }
        if worldTerms != nextTerms { worldTerms = nextTerms }
        if worldDescriptions != nextWorldDescriptions { worldDescriptions = nextWorldDescriptions }
        if traitDescriptions != nextTraitDescriptions { traitDescriptions = nextTraitDescriptions }
        if traitNames != nextTraitNames { traitNames = nextTraitNames }
    }

    private static func reconcileResources(
        received: [HadesResourceDefinition], shipped: [HadesResourceDefinition]?
    ) -> [HadesResourceDefinition] {
        guard let shipped else { return received }
        let byID = received.reduce(into: [String: HadesResourceDefinition]()) { $0[$1.id] = $1 }
        return shipped.map { byID[$0.id] ?? $0 }
    }

    func matchingResources(_ query: String) -> [HadesResourceDefinition] {
        resources.filter { resource in
            query.isEmpty || resource.id.localizedCaseInsensitiveContains(query)
                || resource.names.values.contains { $0.localizedCaseInsensitiveContains(query) }
        }
    }

    func traitName(_ id: String, catalog: [HadesCatalogEntry], language: TrainerPresentationLanguage) -> String {
        catalog.first { $0.id == id }?.name(language: language.rawValue)
            ?? traitNames[id]?[language.rawValue] ?? traitNames[id]?["en"]
            ?? HadesPresentation.text("hades.unknownTrait", language: language)
    }

    func traitSourceLabel(_ id: String, catalog: [HadesCatalogEntry], language: TrainerPresentationLanguage) -> String {
        let source = catalog.first { $0.id == id }?.sourceGroup(language: language.rawValue) ?? ""
        return source.isEmpty ? traitName(id, catalog: catalog, language: language) : source
    }

    func matchingTraits(_ traits: [HadesCurrentTrait], catalog: [HadesCatalogEntry],
                        query: String, language: TrainerPresentationLanguage) -> [HadesCurrentTrait] {
        let words = query.lowercased().split(whereSeparator: \.isWhitespace)
        let rows = words.isEmpty ? traits : traits.filter { trait in
            var searchable = [trait.name]
            for locale in TrainerPresentationLanguage.allCases {
                searchable.append(traitName(trait.name, catalog: catalog, language: locale))
                searchable.append(traitSourceLabel(trait.name, catalog: catalog, language: locale))
                if let entry = catalog.first(where: { $0.id == trait.name }) {
                    searchable.append(entry.source(language: locale.rawValue))
                }
            }
            let haystack = searchable.joined(separator: " ").lowercased()
            return words.allSatisfy { haystack.contains($0) }
        }
        return rows.sorted {
            let left = traitSourceLabel($0.name, catalog: catalog, language: language)
            let right = traitSourceLabel($1.name, catalog: catalog, language: language)
            if left != right { return left.localizedStandardCompare(right) == .orderedAscending }
            return traitName($0.name, catalog: catalog, language: language)
                .localizedStandardCompare(traitName($1.name, catalog: catalog, language: language)) == .orderedAscending
        }
    }

    func worldTerm(_ id: String, language: TrainerPresentationLanguage) -> String? {
        worldTerms[id]?[language.rawValue] ?? worldTerms[id]?["en"]
    }

    func worldDescription(_ id: String) -> [String: String]? { worldDescriptions[id] }
    func traitDescription(_ id: String) -> [String: String]? { traitDescriptions[id] }
}
