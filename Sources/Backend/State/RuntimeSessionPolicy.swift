/// One per serial session owner. Lifetime keys must be stable across rebindings,
/// not connection IDs. The session and journal still own all request checks.
final class RuntimeSessionPolicy<Lifetime: Hashable> {
    enum Fence { case outcomeUnknown, restartRequired }
    enum Failure { case provenRefusal, fenced(Fence) }
    enum JournalDecision { case withdrawIfOwned, preserve }

    enum State: Equatable {
        case detached
        case waiting(Lifetime)
        case ready(Lifetime)
        case fenced(Lifetime, Fence)
    }

    private var fences: [Lifetime: Fence] = [:]

    /// Also supply unresolved journal evidence on startup. An unrelated refusal
    /// must never withdraw earlier evidence, even after a detach or reselection.
    func record(_ failure: Failure, for lifetime: Lifetime) -> JournalDecision {
        switch failure {
        case .provenRefusal:
            return fences[lifetime] == nil ? .withdrawIfOwned : .preserve
        case .fenced(let reason):
            if fences[lifetime] != .outcomeUnknown { fences[lifetime] = reason }
            return .preserve
        }
    }

    /// Read the current binding and RuntimeTargetSession.ready together. That
    /// gate already accounts for in-flight requests and unretired receipts.
    func state(for lifetime: Lifetime?, sessionReady: Bool) -> State {
        guard let lifetime else { return .detached }
        if let reason = fences[lifetime] { return .fenced(lifetime, reason) }
        return sessionReady ? .ready(lifetime) : .waiting(lifetime)
    }

    func permitsWrite(to lifetime: Lifetime, current: Lifetime?, sessionReady: Bool) -> Bool {
        state(for: current, sessionReady: sessionReady) == .ready(lifetime)
    }
}
