import Foundation

package enum TrainerDeferredRefreshGate {
    package static func shouldConsume(
        pending: Bool,
        connected: Bool,
        backendAvailable: Bool,
        busy: Bool,
        exiting: Bool,
        requiresTargetRestart: Bool = false
    ) -> Bool {
        pending && connected && backendAvailable && !busy && !exiting && !requiresTargetRestart
    }
}

/// Shared launch-time startup barrier over observed target-lifecycle readiness.
///
/// Host owns the one-shot launch intent; this gate postpones target attachment
/// until the observed boot/reset cycle has reported usable readiness.
package struct TrainerLaunchReadinessGate {
    package private(set) var isPending = false
    private var runtimeReadyObserved = false

    package init() {}

    package mutating func deferUntilReady(targetJustLaunched: Bool, canObserveLifecycle: Bool) -> Bool {
        if isPending { return true }
        guard targetJustLaunched && canObserveLifecycle else { return false }
        isPending = true
        return true
    }

    package mutating func observeRuntimeReady() {
        runtimeReadyObserved = true
    }

    /// A reset during a disconnected first boot has not retired any native
    /// owner. Keep only the local awaiting draft; the later Worker receipt
    /// must still claim its exact token and first process.
    static func retainsUnclaimedMetricDraft(on signal: BackendLifecycleSignal, connected: Bool,
                                            runtimeReadinessPending: Bool, readyScene: Bool) -> Bool {
        !readyScene && (signal != .runtimeReset || !connected && !runtimeReadinessPending)
    }

    package mutating func observeRuntimeReset() {
        runtimeReadyObserved = false
    }

    package mutating func targetLifetimeChanged() {
        cancel()
    }

    package mutating func consumeIfEligible(
        backendAvailable: Bool,
        busy: Bool,
        connected: Bool,
        exiting: Bool,
        requiresTargetRestart: Bool = false
    ) -> Bool {
        guard isPending,
              runtimeReadyObserved,
              backendAvailable,
              !busy,
              !connected,
              !exiting,
              !requiresTargetRestart else {
            return false
        }
        cancel()
        return true
    }

    package mutating func cancel() {
        isPending = false
        runtimeReadyObserved = false
    }
}
