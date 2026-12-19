import Foundation
import TrainerCore

extension Hades2TrainerModel {
    func send(
        _ request: Hades2Request,
        title: String,
        titleArguments: [String] = [],
        interaction: TrainerRequestInteraction = .barrier,
        repeatableSpawn: Bool = false,
        announceSuccess: Bool = true,
        onReply: ((BackendReply) -> Void)? = nil,
        completion: ((Bool) -> Void)? = nil
    ) {
        let identity = UUID()
        var previousFailureReceiptID: String?
        let observesScene = request.command == .status
        let observesMaterials = observesScene || request.command == .observeStatus
        let setting = request.command == .setDesired || request.command == .setBoonRarityDesired
            || request.command == .setGatheringDesired || request.command == .setChaosGateDesired
        let foregroundObservation = interaction == .observation
        if foregroundObservation {
            beginForegroundSceneObservation()
        } else if setting {
            pendingSettings += 1
        } else {
            pendingOtherRequests += 1
        }
        if interaction.blocksFollowingAction { pendingBlockingRequests += 1 }
        if repeatableSpawn { pendingRepeatableSpawns += 1 }
        projectRequests()
        api.request(
            request,
            runtimeConnected: connected,
            operation: title,
            operationArguments: titleArguments,
            announceSuccess: announceSuccess,
            started: { [weak self] in
                self?.activeRequestInteraction = interaction.blocksFollowingAction ? nil : (identity, interaction)
                self?.projectRequests()
                previousFailureReceiptID = self?.notices.transientFailureReceiptID
                if observesMaterials { self?.materials.activeStatusRequestID = identity }
                if observesScene { self?.projectedStatusSceneEvidence = [] }
            },
            // Session has now applied the payload and any generic envelope.
            // Even a receipt with no generic publication ends its suppression
            // here, so a later transport/recovery failure is a new event.
            reply: { [weak self] reply in
                if let self {
                    if observesScene { self.acceptForegroundSceneObservation(reply) }
                    if reply.success, let previousFailureReceiptID,
                       self.notices.transientFailureReceiptID == previousFailureReceiptID {
                        self.notices.errorToken = nil
                    }
                    self.notices.receiptPresentedDuringReply = false
                    self.services.feedback.clearStatusSuppression()
                }
                onReply?(reply)
            },
            completion: { [weak self] success in
                if let self {
                    if self.activeRequestInteraction?.id == identity { self.activeRequestInteraction = nil }
                    if self.materials.activeStatusRequestID == identity {
                        self.materials.activeStatusRequestID = nil
                        if observesScene { self.projectedStatusSceneEvidence = nil }
                    }
                    if interaction.blocksFollowingAction { self.pendingBlockingRequests -= 1 }
                    if repeatableSpawn { self.pendingRepeatableSpawns -= 1 }
                    if foregroundObservation {
                        self.foregroundObservationPending = false
                    } else if setting {
                        self.pendingSettings -= 1
                    } else {
                        self.pendingOtherRequests -= 1
                    }
                    self.projectRequests()
                }
                completion?(success)
            }
        )
    }

    /// A transport receipt alone does not refresh an old selection. The
    /// current target's room snapshot must already have reached its owner.
    private func acceptForegroundSceneObservation(_ reply: BackendReply) {
        guard let projectedStatusSceneEvidence, !sceneObservationsNeedingRefresh.isEmpty,
              reply.success, reply.result != nil, backendSession.acceptsCurrentReply(reply) else { return }
        sceneObservationsNeedingRefresh.subtract(projectedStatusSceneEvidence)
    }

    /// The model never embeds localized copy. Notices and errors carry a token
    /// that the Host resolves against the live language, so switching language
    /// re-renders them without re-issuing any work.
    func presentation(_ key: String, arguments: [String] = []) -> TrainerTextToken {
        TrainerTextToken(key: key, arguments: arguments)
    }

    func sendBarrier(
        _ request: Hades2Request,
        title: String,
        titleArguments: [String] = [],
        announceSuccess: Bool = true,
        completion: ((Bool) -> Void)? = nil
    ) {
        invalidateTextEdits()
        send(request, title: title, titleArguments: titleArguments, announceSuccess: announceSuccess, completion: completion)
    }

    // Runtime observations refresh through explicit user requests and lifecycle
    // synchronization. Keep this event-driven policy with the default mailbox
    // transport as well as the debugger transport; background status polling is
    // not part of the observation contract.

    func sendEdit(
        request: Hades2Request,
        title: String,
        titleArguments: [String] = [],
        completion: ((Bool) -> Void)? = nil
    ) {
        send(request, title: title, titleArguments: titleArguments,
             interaction: .queuedEdit, announceSuccess: false,
             completion: completion)
    }
}
