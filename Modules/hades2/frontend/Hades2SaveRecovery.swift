import Foundation
import TrainerCore

struct Hades2SaveSourceIssue: Identifiable {
    let rootID: String
    let relativePath: String
    let presentation: TrainerTextToken

    var id: String { rootID + "/" + relativePath }

    init?(_ row: [String: Any]) {
        guard let root = row["rootId"] as? String, let path = row["relativePath"] as? String,
              let key = row["presentation"] as? String else { return nil }
        rootID = root
        relativePath = path
        presentation = TrainerTextToken(key: key, arguments: row["arguments"] as? [String] ?? [])
    }
}

struct Hades2SaveRecoveryPlan {
    let confirmationID: String
    let source: Hades2SaveEditorFile
    let target: Hades2SaveEditorFile
    let snapshotID: String?
    let sourceSHA256: String
    let targetSHA256: String

    init?(_ result: [String: Any], source: Hades2SaveEditorFile, target: Hades2SaveEditorFile, snapshotID: String?) {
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

    func matchesReceipt(_ result: [String: Any]) -> Bool {
        Self.matches(result, source: source, target: target, snapshotID: snapshotID)
            && result["sourceSHA256"] as? String == sourceSHA256
            && result["targetSHA256"] as? String == targetSHA256
    }

    private static func matches(
        _ result: [String: Any], source: Hades2SaveEditorFile, target: Hades2SaveEditorFile, snapshotID: String?
    ) -> Bool {
        guard let selected = result["source"] as? [String: String] else { return false }
        return selected["rootId"] == source.rootID && selected["relativePath"] == source.relativePath
            && selected["snapshotId"] == snapshotID && selected["kind"] == (snapshotID == nil ? "currentFile" : "managedBackup")
            && result["target"] as? [String: String] == target.identity
    }

    private static func isDigest(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
}

struct Hades2SaveRecoveryReceipt {
    let plan: Hades2SaveRecoveryPlan
    let previousSnapshotID: String
    let maintenanceWarning: String?
    let namingWarning: String?

    init?(_ result: [String: Any], plan: Hades2SaveRecoveryPlan) {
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
