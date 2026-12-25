import Foundation

/// A raw Lua value as text. Core shows this text and sends it back unread, so
/// signed zero, NaN payloads, large integers and binary strings never have to
/// survive as a JSON number or a Swift string on the way.
enum Hades2SaveTypedText {
    /// A longer table is summarized in review instead of printed twice.
    private static let reviewLimit = 2_000

    static func owns(_ id: String) -> Bool { id.hasPrefix("advanced:") || id.hasPrefix("save-container:") }

    static func number(_ value: Double) -> String {
        guard value.isFinite else { return String(value) }
        return value == 0 && value.sign == .minus ? "-0" : TrainerJSON.exactIntegerDecimal(value) ?? String(value)
    }

    /// One canonical spelling per stored value, from a `Hades2SaveAdvanced.typed` node.
    static func text(_ node: SaveObject, indent: String = "") -> String {
        let kind = node["luaType"] as! String
        guard kind != "table" else {
            let inner = indent + "  "
            let entries = (node["entries"] as! [SaveObject]).map { entry in
                inner + #"{"key":\#(text(entry["key"] as! SaveObject)),"value":\#(text(entry["value"] as! SaveObject, indent: inner))}"#
            }
            let body = entries.isEmpty ? "" : "\n" + entries.joined(separator: ",\n") + "\n" + indent
            return #"{"luaType":"table","arraySize":\#(node["arraySize"]!),"hashSize":\#(node["hashSize"]!),"entries":[\#(body)]}"#
        }
        let encoding = node["encoding"] as? String
        let value: String
        if let text = node["value"] as? String { value = quoted(text) }
        else if let flag = saveBool(node["value"]) { value = String(flag) }
        else if let stored = node["value"] as? NSNumber { value = number(stored.doubleValue) }
        else { value = "null" }
        return #"{"luaType":"\#(kind)",\#(encoding.map { #""encoding":"\#($0)","# } ?? "")"value":\#(value)}"#
    }

    /// Only the grammar is checked here. The same rules as every other typed
    /// edit then decide whether the value is legal for its path.
    static func parse(_ input: Any?) throws -> SaveObject {
        guard let text = input as? String,
              let node = try? TrainerJSON.authored(with: Data(text.utf8), rejectTrailingCommas: true, uniqueKeys: true),
              let node = node as? SaveObject, node["luaType"] is String else {
            throw WorkerFailure("invalid_request", "hades2.saveEditor.error.typedText",
                                diagnostic: "Save Editor typed text is not a typed Lua value.")
        }
        return node
    }

    /// Short text for a row, or for one side of a review.
    static func display(_ node: SaveObject, language: String, review: Bool = false) -> String {
        let value = node["value"]
        switch (node["luaType"] as! String, node["encoding"] as? String) {
        case ("table", _):
            if review {
                let full = text(node)
                if full.count <= reviewLimit { return full }
            }
            return children((node["entries"] as! [SaveObject]).count, language)
        case ("string", "base64"): return "base64:" + (value as! String)
        case ("string", _): return (value as? String).map(quoted) ?? "—"
        case ("number", "ieee754"):
            // Little-endian bytes on the wire, ordinary hexadecimal for a reader.
            let bits = UInt64(value as! String, radix: 16)!.byteSwapped
            return bits == (-0.0).bitPattern ? "-0" : "NaN (0x" + String(bits, radix: 16) + ")"
        case ("number", "nonfinite"): return value as! String
        // A record that shares its key with another may not say which value is its own.
        case ("number", _): return (value as? NSNumber).map { number($0.doubleValue) } ?? "—"
        case ("boolean", _): return saveBool(value).map { String($0) } ?? "—"
        default: return "nil"
        }
    }

    static func children(_ count: Int, _ language: String) -> String {
        BackendFiles.localizedText("hades2.saveEditor.childCount", language, [String(count)])
    }

    private static func quoted(_ text: String) -> String {
        String(decoding: try! JSONSerialization.data(withJSONObject: text, options: [.fragmentsAllowed, .withoutEscapingSlashes]),
               as: UTF8.self)
    }
}
