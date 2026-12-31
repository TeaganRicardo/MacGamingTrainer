import Foundation
import Observation

/// A presentation order independent of the workspace stack. The saved IDs
/// include temporarily missing games, while only live contexts reach the UI.
@MainActor
@Observable
final class TrainerSidebarOrder {
    private static let key = "sidebarGameOrder"
    private let defaults: UserDefaults
    private var ids: [String]
    private(set) var games: [TrainerGameContext] = []
    var isCustom: Bool { !ids.isEmpty }

    init(contexts: [TrainerGameContext], defaults: UserDefaults) {
        self.defaults = defaults
        var seen = Set<String>()
        ids = (defaults.object(forKey: Self.key) as? [String] ?? []).filter {
            !$0.isEmpty && seen.insert($0).inserted
        }
        update(contexts)
    }

    func update(_ contexts: [TrainerGameContext]) {
        guard isCustom else { games = contexts; return }
        var known = Set(ids)
        let additions = contexts.map(\.id).filter { known.insert($0).inserted }
        if !additions.isEmpty { save(ids + additions) }
        let live = Dictionary(uniqueKeysWithValues: contexts.map { ($0.id, $0) })
        games = ids.compactMap { live[$0] }
    }

    func move(_ game: TrainerGameContext, relativeTo target: TrainerGameContext, after: Bool) -> Bool {
        // Match the exact versions that began the gesture. A replacement has
        // the same ID but must not inherit a drag or a pending menu command.
        guard let source = games.firstIndex(where: { $0 === game }),
              let destination = games.firstIndex(where: { $0 === target }) else { return false }
        let boundary = destination + (after ? 1 : 0)
        guard boundary != source, boundary != source + 1 else { return false }

        var next = isCustom ? ids : games.map(\.id)
        next.removeAll { $0 == game.id }
        guard let anchor = next.firstIndex(of: target.id) else { return false }
        next.insert(game.id, at: anchor + (after ? 1 : 0))
        save(next)
        update(games)
        return true
    }

    func reset(to contexts: [TrainerGameContext]) {
        guard isCustom else { return }
        ids = []
        defaults.removeObject(forKey: Self.key)
        games = contexts
    }

    private func save(_ next: [String]) {
        ids = next
        defaults.set(next, forKey: Self.key)
    }
}
