import Foundation
import TrainerCore

struct HadesSaveRecoveryDraft {
    var sourceID = ""
    var targetID = ""
    var prepared: (plan: TrainerSaveRecoveryPlan, lifecycle: UUID, revision: UUID)?
    var receipt: TrainerSaveRecoveryReceipt?
    var failure: TrainerTextToken?
}

extension HadesSaveEditorModel {
    var repairPlan: TrainerSaveRecoveryPlan? {
        guard let prepared = recovery.prepared, prepared.revision == repairState.revision else { return nil }
        return prepared.plan
    }
    var unconfirmedRepair: TrainerSaveRecoveryPlan? { repairState.unconfirmed }
    var repairUnconfirmed: Bool { unconfirmedRepair != nil }
    var canChooseRepair: Bool { canWriteRecovery && repairState.available }

    private var repairSelection: (HadesSaveFile, HadesSaveFile)? {
        guard let source = sources.first(where: { $0.id == recovery.sourceID }),
              let target = repairTargets.first(where: { $0.id == recovery.targetID }),
              snapshotID != nil || source.id != target.id else { return nil }
        return (source, target)
    }

    var canPreviewRepair: Bool {
        canChooseRepair && repairSelection != nil && repairPlan == nil && !recoveryUnresolved
    }

    func beginRepair() {
        guard !busy else { return }
        recovery = HadesSaveRecoveryDraft()
    }

    func selectRepairSource(_ id: String) {
        guard canChooseRepair, recovery.sourceID != id else { return }
        recovery.sourceID = id
        resetRepairPlan()
    }

    func selectRepairTarget(_ id: String) {
        guard canChooseRepair, recovery.targetID != id else { return }
        recovery.targetID = id
        resetRepairPlan()
    }

    func resetRepairPlan() {
        guard !busy else { return }
        recovery.prepared = nil
        recovery.failure = nil
    }

    func acknowledgeRepairReview() {
        guard !busy, !recoveryUnresolved, repairUnconfirmed else { return }
        beginRepair()
        repairState.acknowledgeReview()
        refreshInventory()
    }

    func previewRepair() {
        guard canPreviewRepair, let (source, target) = repairSelection else { return }
        recovery.failure = nil
        let lifecycle = client.backendLifecycleID
        let revision = repairState.revision
        var params: [String: Any] = ["source": source.identity, "target": target.identity, "language": language.rawValue]
        if let snapshotID { params["snapshotId"] = snapshotID }
        sendRepair(
            .saveEditorPreviewRecovery, params: params,
            onReply: { [weak self] reply in
                guard let self, self.repairState.revision == revision else { return }
                guard reply.success, let result = reply.result,
                      let plan = TrainerSaveRecoveryPlan(result, source: .init(rootID: source.rootId, relativePath: source.relativePath),
                                                         target: .init(rootID: target.rootId, relativePath: target.relativePath),
                                                         snapshotID: self.snapshotID) else {
                    self.showRepairFailure(reply.failure)
                    return
                }
                self.recovery.prepared = (plan, lifecycle, revision)
            },
            onTransportFailure: { [weak self] failure in self?.recovery.failure = failure.token }
        )
    }

    func confirmRepair() {
        guard canChooseRepair, !recoveryUnresolved, let plan = repairPlan, let prepared = recovery.prepared else { return }
        // Forget the one-use confirmation before sending it, even on loss.
        resetRepairPlan()
        guard prepared.lifecycle == client.backendLifecycleID,
              let confirmation = repairState.begin(plan, from: prepared.revision) else {
            recovery.failure = TrainerTextToken(key: "host.save.error.recoveryConfirmationRequired")
            return
        }
        sendRepair(
            .saveEditorConfirmRecovery, params: ["confirmationId": plan.confirmationID, "language": language.rawValue],
            onReply: { [weak self, repairState] reply in
                if reply.success {
                    let receipt = reply.result.flatMap { TrainerSaveRecoveryReceipt($0, plan: plan) }
                    repairState.settle(confirmation, outcomeUnknown: receipt == nil)
                    self?.recovery.receipt = receipt
                } else if let failure = reply.failure {
                    repairState.settle(confirmation, outcomeUnknown: failure.outcomeUnknown)
                    if !failure.outcomeUnknown { self?.showRepairFailure(failure) }
                }
            },
            onTransportFailure: { [weak self, repairState] failure in
                repairState.settle(confirmation, outcomeUnknown: failure.outcomeUnknown)
                if !failure.outcomeUnknown { self?.recovery.failure = failure.token }
            },
            onCompletion: { [repairState] _ in
                // If the workspace stopped accepting callbacks before a reply
                // settled, the admitted write is not known to have failed.
                repairState.settle(confirmation, outcomeUnknown: true)
            }
        )
    }

    private func showRepairFailure(_ failure: BackendFailure?) {
        recovery.failure = failure.map { TrainerTextToken(key: $0.presentation, arguments: $0.presentationArguments) }
            ?? TrainerTextToken(key: "hades.saveEditor.invalidResponse")
    }

    private func sendRepair(
        _ command: HadesCommand, params: [String: Any],
        onReply: @escaping (BackendReply) -> Void,
        onTransportFailure: @escaping (TrainerStructuredSaveEditorClient.TransportFailure) -> Void,
        onCompletion: ((Bool) -> Void)? = nil
    ) {
        client.send(
            command.rawValue, params: params, operation: "hades.saveEditor.recovery.title",
            announceSuccess: false, timeout: command.timeout, bindsWorkspace: false, lock: .workspace,
            onReply: onReply, onTransportFailure: onTransportFailure, onCompletion: onCompletion
        )
    }

}
