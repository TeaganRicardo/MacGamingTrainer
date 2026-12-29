import Foundation
import XCTest
@testable import TrainerCore

final class SaveRecoveryTests: XCTestCase {
    private let source = TrainerSaveRecoveryFile(rootID: "café", relativePath: "résumé.save")
    private let target = TrainerSaveRecoveryFile(rootID: "sauvé", relativePath: "été.save")
    private let digest = String(repeating: "a", count: 64)

    private func response(_ snapshot: String?) -> [String: Any] {
        var selected = source.identity
        selected["kind"] = snapshot == nil ? "currentFile" : "managedBackup"
        selected["snapshotId"] = snapshot
        return [
            "confirmationId": "one-use", "source": selected, "target": target.identity,
            "sourceSHA256": digest, "targetSHA256": String(repeating: "b", count: 64),
            "installedSHA256": digest, "previousSnapshotId": "before", "recovered": true, "verified": true,
        ]
    }

    func testPreviewAndReceiptIdentifyExactFilesAndBackup() throws {
        for snapshot in [nil, "copié"] {
            let result = response(snapshot)
            func preview(_ reply: [String: Any]) -> TrainerSaveRecoveryPlan? {
                TrainerSaveRecoveryPlan(reply, source: source, target: target, snapshotID: snapshot)
            }
            let plan = try XCTUnwrap(preview(result))
            XCTAssertNotNil(TrainerSaveRecoveryReceipt(result, plan: plan))
            for role in ["source", "target"] {
                let file = try XCTUnwrap(result[role] as? [String: String])
                for key in ["rootId", "relativePath", "snapshotId"] {
                    guard let original = file[key] else { continue }
                    var different = file
                    let changed = original.decomposedStringWithCanonicalMapping
                    XCTAssertFalse(changed.utf8.elementsEqual(original.utf8))
                    different[key] = changed
                    var reply = result
                    reply[role] = different
                    XCTAssertNil(preview(reply), "\(role).\(key)")
                    XCTAssertNil(TrainerSaveRecoveryReceipt(reply, plan: plan), "\(role).\(key)")
                }
            }
        }
    }

    func testRecoveryRequiresTwoJSONTrueFlags() throws {
        let valid = response(nil)
        let plan = try XCTUnwrap(TrainerSaveRecoveryPlan(valid, source: source, target: target, snapshotID: nil))
        let flags = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(#"[true,1,1.0,0,false,null,"true"]"#.utf8)) as? [Any])
        for key in ["recovered", "verified"] {
            for (index, flag) in flags.enumerated() {
                var reply = valid
                reply[key] = flag
                XCTAssertEqual(TrainerSaveRecoveryReceipt(reply, plan: plan) != nil, index == 0, "\(key) #\(index)")
            }
            var missing = valid
            missing[key] = nil
            XCTAssertNil(TrainerSaveRecoveryReceipt(missing, plan: plan))
        }
    }
}
