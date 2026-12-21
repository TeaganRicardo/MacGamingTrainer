import Foundation

/// Delta sent to the Host after the resident and durable preferences have
/// been projected. Receipt evidence can also carry unchanged fields.
enum Hades2PublishedState {
    typealias Fields = [String: Any]
    static let actionFields: Set<String> = ["requestId", "duplicate", "applied", "actionOutcome", "actionError", "lootObjectId"]
    private static let speedReceiptFields: Set<String> = [
        "gameSpeed", "connected", "runtimeDiagnostics", "featureErrorPresentations", "preferenceApplyError",
    ]

    static func delta(_ current: Fields, previous: Fields, retainsSpeedReceipt: Bool) -> Fields {
        var changed = Fields()
        for (key, value) in current {
            if actionFields.contains(key) || (retainsSpeedReceipt && speedReceiptFields.contains(key))
                || (key == "lastAction" && value is Fields) || (previous[key] as? NSObject)?.isEqual(value) != true {
                changed[key] = value
            }
        }
        for key in previous.keys where current[key] == nil { changed[key] = NSNull() }
        return changed
    }
}
