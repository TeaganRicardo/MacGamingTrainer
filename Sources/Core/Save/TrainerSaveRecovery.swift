import Combine
import CoreFoundation
import Foundation
import Observation

package struct TrainerSaveSourceIssue: Identifiable, Decodable {
    package let rootID: String
    package let relativePath: String
    package let presentation: TrainerTextToken

    private enum CodingKeys: String, CodingKey { case rootID = "rootId", relativePath, presentation, arguments }
    package var id: String { rootID + "/" + relativePath }

    package init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        rootID = try container.decode(String.self, forKey: .rootID)
        relativePath = try container.decode(String.self, forKey: .relativePath)
        presentation = try TrainerTextToken(key: container.decode(String.self, forKey: .presentation),
                                            arguments: container.decodeIfPresent([String].self, forKey: .arguments) ?? [])
    }

    package init?(_ row: [String: Any]) {
        guard let root = row["rootId"] as? String, let path = row["relativePath"] as? String,
              let key = row["presentation"] as? String else { return nil }
        rootID = root
        relativePath = path
        presentation = TrainerTextToken(key: key, arguments: row["arguments"] as? [String] ?? [])
    }
}

package struct TrainerSaveRecoveryFile: Identifiable {
    package var identity: [String: String] { ["rootId": rootID, "relativePath": relativePath] }
    package let rootID: String
    package let relativePath: String
    package var id: String { rootID + "/" + relativePath }

    // Swift String equality folds Unicode spellings. A reviewed Worker
    // path must keep the exact spelling of both components.
    fileprivate func matches(_ fields: [String: String]) -> Bool {
        fields["rootId"]?.utf8.elementsEqual(rootID.utf8) == true
            && fields["relativePath"]?.utf8.elementsEqual(relativePath.utf8) == true
    }

    package init(rootID: String, relativePath: String) {
        self.rootID = rootID
        self.relativePath = relativePath
    }
}

package struct TrainerSaveRecoveryPlan {
    // A new preview requires a new approval even when the Worker returns
    // the same files and the same opaque confirmation value.
    let reviewID = UUID()
    package let confirmationID: String
    package let source: TrainerSaveRecoveryFile
    package let target: TrainerSaveRecoveryFile
    package let snapshotID: String?
    package let sourceSHA256: String
    package let targetSHA256: String

    package init?(_ result: [String: Any], source: TrainerSaveRecoveryFile, target: TrainerSaveRecoveryFile, snapshotID: String?) {
        guard let confirmationID = result["confirmationId"] as? String, !confirmationID.isEmpty,
              let sourceSHA256 = result["sourceSHA256"] as? String, Self.isDigest(sourceSHA256),
              let targetSHA256 = result["targetSHA256"] as? String, Self.isDigest(targetSHA256),
              Self.matches(result, source: source, target: target, snapshotID: snapshotID) else { return nil }
        self.confirmationID = confirmationID
        self.source = source
        self.target = target
        self.snapshotID = snapshotID
        self.sourceSHA256 = sourceSHA256
        self.targetSHA256 = targetSHA256
    }

    package func matchesReceipt(_ result: [String: Any]) -> Bool {
        Self.matches(result, source: source, target: target, snapshotID: snapshotID)
            && result["sourceSHA256"] as? String == sourceSHA256
            && result["targetSHA256"] as? String == targetSHA256
    }

    private static func matches(
        _ result: [String: Any], source: TrainerSaveRecoveryFile, target: TrainerSaveRecoveryFile, snapshotID: String?
    ) -> Bool {
        guard let selected = result["source"] as? [String: String],
              let destination = result["target"] as? [String: String], destination.count == 2 else { return false }
        return source.matches(selected) && target.matches(destination)
            && selected["snapshotId"].map { Data($0.utf8) } == snapshotID.map { Data($0.utf8) }
            && selected["kind"] == (snapshotID == nil ? "currentFile" : "managedBackup")
    }

    package static func isDigest(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
}

package struct TrainerSaveRecoveryReceipt {
    package let plan: TrainerSaveRecoveryPlan
    package let previousSnapshotID: String
    package let maintenanceWarning: String?
    package let namingWarning: String?

    package init?(_ result: [String: Any], plan: TrainerSaveRecoveryPlan) {
        // Foundation also bridges a JSON number 1 to Bool. Only a literal
        // true can settle a write that would otherwise need review.
        func confirmed(_ value: Any?) -> Bool {
            guard let flag = value as? NSNumber, CFGetTypeID(flag) == CFBooleanGetTypeID() else { return false }
            return flag.boolValue
        }
        guard confirmed(result["recovered"]), confirmed(result["verified"]),
              plan.matchesReceipt(result),
              result["installedSHA256"] as? String == plan.sourceSHA256,
              let snapshot = result["previousSnapshotId"] as? String, !snapshot.isEmpty else { return nil }
        self.plan = plan
        previousSnapshotID = snapshot
        maintenanceWarning = result["maintenanceWarning"] as? String
        namingWarning = result["namingWarning"] as? String
    }
}

/// One live save set is shared by the live editor and every backup editor.
@MainActor @Observable
package final class TrainerSaveRecoveryState {
    private enum Outstanding {
        case confirming(TrainerSaveRecoveryPlan)
        case unconfirmed(TrainerSaveRecoveryPlan)
    }

    enum InventoryChange {
        case acknowledged
        case verified(editor: ObjectIdentifier, lifecycle: UUID)
    }

    private var outstanding: Outstanding?
    @ObservationIgnored weak var saveManager: TrainerSaveManagerModel?
    package private(set) var revision = UUID()
    let inventoryChanges = PassthroughSubject<InventoryChange, Never>()

    package init() {}

    package var available: Bool { outstanding == nil }
    package var unconfirmed: TrainerSaveRecoveryPlan? {
        guard case .unconfirmed(let plan) = outstanding else { return nil }
        return plan
    }

    func beginPreview() -> UUID? {
        guard available else { return nil }
        // The Worker has one pending recovery per save set. Even a preview
        // that fails can supersede a different window's previous selection.
        revision = UUID()
        return revision
    }

    package func begin(_ plan: TrainerSaveRecoveryPlan, from previewRevision: UUID) -> UUID? {
        guard available, previewRevision == revision else { return nil }
        // Starting a write retires all previews from before it, in every window.
        revision = UUID()
        outstanding = .confirming(plan)
        return revision
    }

    package func settle(_ confirmation: UUID, outcomeUnknown: Bool) {
        guard confirmation == revision, case .confirming(let plan) = outstanding else { return }
        outstanding = outcomeUnknown ? .unconfirmed(plan) : nil
        if outcomeUnknown {
            saveManager?.recordUnconfirmedWrite(id: confirmation, operation: "host.saveEditor.recovery.title") { [weak self] in
                self?.acknowledgeReview()
            }
        }
    }

    package func acknowledgeReview() {
        guard unconfirmed != nil else { return }
        outstanding = nil
        saveManager?.acknowledgeUnconfirmedWrite(id: revision)
        inventoryChanges.send(.acknowledged)
    }
}

package struct TrainerSaveRecoveryDraft {
    package init() {}
    fileprivate(set) var id = UUID()
    package var sourceID = ""
    package var targetID = ""
    package var prepared: (plan: TrainerSaveRecoveryPlan, lifecycle: UUID, revision: UUID)?
    package var receipt: TrainerSaveRecoveryReceipt?
    package var failure: TrainerTextToken?
}

/// A document supplies inventory and pending-edit admission; Core owns the recovery transaction.
@MainActor
package protocol TrainerRecoverableSaveDocument: AnyObject, Observable {
    var client: TrainerStructuredSaveEditorClient { get }
    var repairState: TrainerSaveRecoveryState { get }
    var recovery: TrainerSaveRecoveryDraft { get set }
    var recoverySources: [TrainerSaveRecoveryFile] { get }
    var recoveryTargets: [TrainerSaveRecoveryFile] { get }
    var recoveryInventoryFailure: TrainerTextToken? { get }
    var sourceIssues: [TrainerSaveSourceIssue] { get }
    var snapshotID: String? { get }
    var language: TrainerPresentationLanguage { get }
    var busy: Bool { get }
    var hasPendingRecoveryEdits: Bool { get }
    var recoveryUnresolved: Bool { get }
    var recoveryPath: String? { get }
    func refreshRecoveryInventory()
}

package extension TrainerRecoverableSaveDocument {
    var canWriteRecovery: Bool { !busy && !hasPendingRecoveryEdits }
    var repairSourceID: String { recovery.sourceID }
    var repairTargetID: String { recovery.targetID }
    var repairReceipt: TrainerSaveRecoveryReceipt? { recovery.receipt }
    var repairFailure: TrainerTextToken? { recovery.failure }
    var repairPlan: TrainerSaveRecoveryPlan? {
        guard let prepared = recovery.prepared, prepared.revision == repairState.revision,
              prepared.lifecycle == client.backendLifecycleID,
              let (source, target) = repairSelection,
              source.matches(prepared.plan.source.identity), target.matches(prepared.plan.target.identity),
              snapshotID.map({ Data($0.utf8) }) == prepared.plan.snapshotID.map({ Data($0.utf8) }) else { return nil }
        return prepared.plan
    }
    var unconfirmedRepair: TrainerSaveRecoveryPlan? { repairState.unconfirmed }
    var repairUnconfirmed: Bool { unconfirmedRepair != nil }
    var canChooseRepair: Bool { canWriteRecovery && repairState.available && recoveryInventoryFailure == nil }

    private var repairSelection: (TrainerSaveRecoveryFile, TrainerSaveRecoveryFile)? {
        guard let source = recoverySources.first(where: { $0.id.utf8.elementsEqual(recovery.sourceID.utf8) }),
              let target = recoveryTargets.first(where: { $0.id.utf8.elementsEqual(recovery.targetID.utf8) }),
              snapshotID != nil || source.id != target.id else { return nil }
        return (source, target)
    }

    var canPreviewRepair: Bool {
        canChooseRepair && repairSelection != nil && repairPlan == nil && !recoveryUnresolved
    }

    func beginRepair() {
        guard !busy else { return }
        recovery = TrainerSaveRecoveryDraft()
    }

    func selectRepairSource(_ id: String) {
        guard canChooseRepair, !recovery.sourceID.utf8.elementsEqual(id.utf8) else { return }
        recovery.sourceID = id
        resetRepairPlan()
    }

    func selectRepairTarget(_ id: String) {
        guard canChooseRepair, !recovery.targetID.utf8.elementsEqual(id.utf8) else { return }
        recovery.targetID = id
        resetRepairPlan()
    }

    func resetRepairPlan() {
        guard !busy else { return }
        // Returning to the same pair of files starts a new selection.
        recovery.id = UUID()
        recovery.prepared = nil
        recovery.failure = nil
    }

    func acknowledgeRepairReview() {
        guard !busy, !recoveryUnresolved, repairUnconfirmed else { return }
        beginRepair()
        repairState.acknowledgeReview()
    }

    func previewRepair() {
        guard canPreviewRepair, let (source, target) = repairSelection,
              let revision = repairState.beginPreview() else { return }
        recovery.failure = nil
        let lifecycle = client.backendLifecycleID
        let draft = recovery.id
        let snapshot = snapshotID
        var params: [String: Any] = ["source": source.identity, "target": target.identity, "language": language.rawValue]
        if let snapshot { params["snapshotId"] = snapshot }
        sendRepair(
            "save_editor_preview_recovery", params: params, timeout: 35,
            onReply: { [weak self] reply in
                guard let self, self.recovery.id == draft, self.repairState.revision == revision else { return }
                guard reply.success, let result = reply.result,
                      let plan = TrainerSaveRecoveryPlan(result, source: source, target: target,
                                                         snapshotID: snapshot) else {
                    self.showRepairFailure(reply.failure)
                    return
                }
                self.recovery.prepared = (plan, lifecycle, revision)
            },
            onTransportFailure: { [weak self] failure in
                guard let self, self.recovery.id == draft, self.repairState.revision == revision else { return }
                self.recovery.failure = failure.token
            }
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
        let editor = ObjectIdentifier(self)
        sendRepair(
            "save_editor_confirm_recovery", params: ["confirmationId": plan.confirmationID, "language": language.rawValue], timeout: 30,
            onWriteOutcome: { [repairState] outcome in
                let unknown: Bool
                switch outcome {
                case .reply(let reply):
                    unknown = reply.success ? reply.result.flatMap { TrainerSaveRecoveryReceipt($0, plan: plan) } == nil
                        : reply.failure?.outcomeUnknown == true
                    if reply.success && !unknown {
                        repairState.saveManager?.refreshAfterEditorWrite(lifecycle: prepared.lifecycle)
                        repairState.inventoryChanges.send(.verified(editor: editor, lifecycle: prepared.lifecycle))
                    }
                case .failure(let failure): unknown = failure.outcomeUnknown
                }
                repairState.settle(confirmation, outcomeUnknown: unknown)
            },
            onReply: { [weak self] reply in
                if reply.success {
                    self?.recovery.receipt = reply.result.flatMap { TrainerSaveRecoveryReceipt($0, plan: plan) }
                } else if let failure = reply.failure, !failure.outcomeUnknown {
                    self?.showRepairFailure(failure)
                }
            },
            onTransportFailure: { [weak self] failure in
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
            ?? TrainerTextToken(key: "host.saveEditor.invalidResponse")
    }

    private func sendRepair(
        _ command: String, params: [String: Any], timeout: TimeInterval,
        onWriteOutcome: ((TrainerStructuredSaveEditorClient.WriteOutcome) -> Void)? = nil,
        onReply: @escaping (BackendReply) -> Void,
        onTransportFailure: @escaping (TrainerStructuredSaveEditorClient.TransportFailure) -> Void,
        onCompletion: ((Bool) -> Void)? = nil
    ) {
        client.send(
            command, params: params, operation: "host.saveEditor.recovery.title",
            announceSuccess: false, timeout: timeout, bindsWorkspace: false, lock: .workspace,
            onWriteOutcome: onWriteOutcome, onReply: onReply, onTransportFailure: onTransportFailure, onCompletion: onCompletion
        )
    }

}
