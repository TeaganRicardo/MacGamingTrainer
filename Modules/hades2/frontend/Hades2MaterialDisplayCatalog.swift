import Foundation
import Observation
import TrainerCore

/// Owns only the Material definitions and the read-only picker projection.
/// Counts, locks and their admission remain with the coordinator.
@MainActor
@Observable
final class Hades2MaterialDisplayCatalog {
    typealias Definition = MaterialResource.Definition

    struct Group {
        let title: String
        let items: [Definition]
    }

    private var cached: [Definition] = []
    @ObservationIgnored private var cachedVersion: String?
    @ObservationIgnored private var observationVersion: String?

    func retireObservation() {
        observationVersion = nil
    }

    /// Returns whether the previously displayed live rows also belonged to a different build.
    func observeVersion(_ version: String, connected: Bool) -> Bool {
        if connected && !version.isEmpty { observationVersion = version }
        guard !version.isEmpty, let cachedVersion, cachedVersion != version else { return false }
        cached = []
        self.cachedVersion = nil
        return true
    }

    func observeRows(_ observed: [MaterialResource], connected: Bool) {
        guard connected, let observationVersion, !observed.isEmpty else { return }
        cachedVersion = observationVersion
        let definitions = observed.map(\.definition)
        if cached != definitions { cached = definitions }
    }

    func definitions(connected: Bool, observed: [MaterialResource]) -> [Definition] {
        connected && !observed.isEmpty ? observed.map(\.definition) : cached
    }

    func matching(_ query: String, connected: Bool, observed: [MaterialResource]) -> [Definition] {
        definitions(connected: connected, observed: observed).filter {
            $0.id != "Money" && (query.isEmpty || $0.name.localizedCaseInsensitiveContains(query)
                || $0.englishName.localizedCaseInsensitiveContains(query) || $0.id.localizedCaseInsensitiveContains(query))
        }
    }

    func groups(_ options: [Definition], language: TrainerPresentationLanguage, fallback: String) -> [Group] {
        var order: [String] = []
        var groups: [String: [Definition]] = [:]
        for item in options.sorted(by: { $0.sortOrder < $1.sortOrder }) {
            if groups[item.sectionID] == nil { order.append(item.sectionID) }
            groups[item.sectionID, default: []].append(item)
        }
        return order.compactMap { id in
            guard let items = groups[id], let item = items.first else { return nil }
            let title = language == .en ? item.englishSectionTitle : item.sectionTitle
            return Group(title: title.isEmpty ? fallback : title, items: items)
        }
    }
}
