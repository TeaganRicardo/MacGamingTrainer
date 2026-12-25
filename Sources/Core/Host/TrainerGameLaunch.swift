import Foundation
import Observation

/// One launch of the game through Steam, from the request until macOS sees the
/// game. Steam accepts the open before the game appears, so a second request in
/// that gap would open the game again.
@MainActor
@Observable
package final class TrainerGameLaunch {
    private enum Phase { case idle, sending, sendingAfterGameAppeared, awaitingGame }

    private var phase = Phase.idle
    @ObservationIgnored private var expiry: Task<Void, Never>?
    @ObservationIgnored private let limit: Duration
    @ObservationIgnored private let expired: @MainActor () -> Void

    init(limit: Duration = .seconds(15), expired: @escaping @MainActor () -> Void = {}) {
        self.limit = limit
        self.expired = expired
    }

    package var isPending: Bool { phase != .idle }
    /// The worker has not answered yet. Afterwards only the game is awaited.
    package var isSending: Bool { phase == .sending || phase == .sendingAfterGameAppeared }

    func begin() -> Bool {
        guard phase == .idle else { return false }
        phase = .sending
        return true
    }

    func finish(success: Bool) {
        guard isSending else { return }
        guard success, phase == .sending else { phase = .idle; return }
        phase = .awaitingGame
        let limit = self.limit
        expiry = Task { [weak self] in
            // Allow a genuine retry if Steam accepted the open but no game appeared.
            do { try await Task.sleep(for: limit) } catch { return }
            guard let self, phase == .awaitingGame else { return }
            phase = .idle
            expired()
        }
    }

    func gameAppeared() {
        expiry?.cancel()
        expiry = nil
        switch phase {
        case .sending: phase = .sendingAfterGameAppeared
        case .awaitingGame: phase = .idle
        case .idle, .sendingAfterGameAppeared: break
        }
    }
}
