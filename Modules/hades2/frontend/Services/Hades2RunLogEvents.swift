import Foundation
import TrainerCore

extension Hades2TrainerModel {
    func handleRunLogEvent(_ event: BackendLifecycleSignal) {
        guard !exiting, !terminationRequestedFromHost else { return }
        let runtimeEventName: String
        switch event {
        case .initialMenu, .initialLoading, .bootReady, .roomTransitionStarted, .roomLoaded, .observationAvailable, .observationUnavailable: return
        case .mainMenu:
            runtimeEventName = "main_menu"
        case .runtimeReset:
            runtimeEventName = "runtime_reset"
        case .runtimeReady:
            runtimeEventName = "runtime_ready"
        }
        appendLog("runtime event=\(runtimeEventName)", source: "RUNTIME")
        switch event {
        case .initialMenu, .initialLoading, .bootReady, .roomTransitionStarted, .roomLoaded, .observationAvailable, .observationUnavailable: return
        case .mainMenu, .runtimeReset:
            // The native log watcher still owns generation evidence while
            // detached, so stale readiness cannot leak into a newer launch.
            pendingRunReadySignal = false
            launchAttachGate.observeRuntimeReset()
            guard connected else { return }
            // Entering the menu retires the observed owner even if the
            // resident does not emit a separate Lua reset for this process.
            backendSession.invalidateTargetObservation()
            if event == .runtimeReset {
                retireTargetBoundSpeedIntents()
            }
            // The native event, not the reset acknowledgement, ends this
            // catalog's live owner. Static definitions remain browseable.
            boonCatalog.retireLiveCatalog()
            invalidateTextEdits()
            management.diagnostics = []
            status = "waiting"
            scene = event == .mainMenu ? "main_menu" : "loading"
            settings.activeFeatures = [:]
            settings.dormantFeatures = Dictionary(uniqueKeysWithValues:
                Hades2FeatureKey.allCases.filter { desiredFeatureEnabled($0) }.map { ($0.rawValue, true) }
            )
            capabilities = capabilities.mapValues { _ in false }
            capabilities["diagnostics"] = true
            values.statAvailable = values.statAvailable.mapValues { _ in false }
            if event == .runtimeReset {
                send(.runtimeReset, title: "hades2.op.recordRuntimeReset", announceSuccess: false)
            }
        case .runtimeReady:
            // Remember readiness even before Host/backend has delivered the
            // deferred launch intent. This signal is reset by the next native
            // main-menu/runtime-reset event or by a fresh manual connection.
            pendingRunReadySignal = true
            launchAttachGate.observeRuntimeReady()
            if launchAttachGate.isPending {
                consumeDeferredLaunchAttachIfPossible()
                return
            }
            guard connected else { return }
            consumeRunLogReadySignalIfPossible()
        }
    }

    func consumeDeferredLaunchAttachIfPossible() {
        guard !terminationRequestedFromHost, !requiresTargetRestart else { return }
        guard launchAttachGate.consumeIfEligible(
            backendAvailable: backendAvailable,
            busy: busy,
            connected: connected,
            exiting: exiting
        ) else { return }
        // The game has finished an observed boot/reset load cycle, so the
        // initial debugger attach and first runtime probe can now run together.
        connect()
    }

    func consumeRunLogReadySignalIfPossible() {
        guard !terminationRequestedFromHost, !requiresTargetRestart else { return }
        guard Hades2RunLogRefreshGate.shouldConsume(
            pending: pendingRunReadySignal,
            connected: connected,
            backendAvailable: backendAvailable,
            busy: busy,
            exiting: exiting
        ) else { return }
        pendingRunReadySignal = false
        send(.status, title: "hades2.op.probeScene", announceSuccess: false,
             completion: { [weak self] _ in
                 self?.consumeRunLogReadySignalIfPossible()
             })
    }
}
