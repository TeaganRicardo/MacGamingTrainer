import Combine
import Foundation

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

package struct TrainerSaveRecoveryFile {
    package let rootID: String
    package let relativePath: String
    package var id: String { rootID + "/" + relativePath }

    package init(rootID: String, relativePath: String) {
        self.rootID = rootID
        self.relativePath = relativePath
    }
}

package struct TrainerSaveRecoveryPlan {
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
        guard let selected = result["source"] as? [String: String] else { return false }
        return selected["rootId"] == source.rootID && selected["relativePath"] == source.relativePath
            && selected["snapshotId"] == snapshotID && selected["kind"] == (snapshotID == nil ? "currentFile" : "managedBackup")
            && result["target"] as? [String: String] == ["rootId": target.rootID, "relativePath": target.relativePath]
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
        guard result["recovered"] as? Bool == true, result["verified"] as? Bool == true,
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
@MainActor
package final class TrainerSaveRecoveryState: ObservableObject {
    private enum Outstanding {
        case confirming(TrainerSaveRecoveryPlan)
        case unconfirmed(TrainerSaveRecoveryPlan)
    }

    @Published private var outstanding: Outstanding?
    package private(set) var revision = UUID()

    package init() {}

    package var available: Bool { outstanding == nil }
    package var unconfirmed: TrainerSaveRecoveryPlan? {
        guard case .unconfirmed(let plan) = outstanding else { return nil }
        return plan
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
    }

    package func acknowledgeReview() {
        guard unconfirmed != nil else { return }
        outstanding = nil
    }
}
