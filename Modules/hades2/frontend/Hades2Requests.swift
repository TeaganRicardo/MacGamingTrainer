import Foundation
import TrainerCore

extension Hades2TrainerModel {
    func send(
        _ request: Hades2Request,
        title: String,
        titleArguments: [String] = [],
        allowsFollowingAction: Bool = false,
        repeatableSpawn: Bool = false,
        announceSuccess: Bool = true,
        onReply: ((BackendReply) -> Void)? = nil,
        completion: ((Bool) -> Void)? = nil
    ) {
        let identity = UUID()
        var previousFailureReceiptID: String?
        let observesMaterials = request.command == .status || request.command == .observeStatus
        let setting = request.command == .setDesired || request.command == .setBoonRarityDesired
            || request.command == .setGatheringDesired || request.command == .setChaosGateDesired
        if setting { pendingSettings += 1 } else { pendingOtherRequests += 1 }
        if !allowsFollowingAction { pendingBlockingRequests += 1 }
        if repeatableSpawn { pendingRepeatableSpawns += 1 }
        projectRequests()
        api.request(
            request,
            runtimeConnected: connected,
            operation: title,
            operationArguments: titleArguments,
            announceSuccess: announceSuccess,
            started: { [weak self] in
                self?.activeEditRequest = allowsFollowingAction ? identity : nil
                self?.projectRequests()
                previousFailureReceiptID = self?.notices.transientFailureReceiptID
                if observesMaterials { self?.materials.activeStatusRequestID = identity }
            },
            // Session has now applied the payload and any generic envelope.
            // Even a receipt with no generic publication ends its suppression
            // here, so a later transport/recovery failure is a new event.
            reply: { [weak self] reply in
                if let self {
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
                    if self.activeEditRequest == identity { self.activeEditRequest = nil }
                    if self.materials.activeStatusRequestID == identity { self.materials.activeStatusRequestID = nil }
                    if !allowsFollowingAction { self.pendingBlockingRequests -= 1 }
                    if repeatableSpawn { self.pendingRepeatableSpawns -= 1 }
                    if setting { self.pendingSettings -= 1 } else { self.pendingOtherRequests -= 1 }
                    self.projectRequests()
                }
                completion?(success)
            }
        )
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
             allowsFollowingAction: true, announceSuccess: false,
             completion: completion)
    }
}
