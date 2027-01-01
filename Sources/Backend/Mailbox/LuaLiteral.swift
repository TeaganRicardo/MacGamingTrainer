import CoreFoundation
import Foundation

/// Exact Lua 5.2 literal encoding shared by Lua-resident workers.
package enum LuaLiteral {
    /// Preserves exact UTF-8 bytes inside a Lua 5.2 double-quoted literal.
    package static func string(_ value: String) -> String {
        let digits = Array("0123456789abcdef".utf8)
        var bytes: [UInt8] = [34]
        bytes.reserveCapacity(value.utf8.count + 2)
        for byte in value.utf8 {
            if byte >= 32 && byte != 34 && byte != 92 && byte != 127 {
                bytes.append(byte)
            } else {
                bytes += [92, 120, digits[Int(byte >> 4)], digits[Int(byte & 15)]]
            }
        }
        bytes.append(34)
        return String(decoding: bytes, as: UTF8.self)
    }

    package static func encode(_ value: Any) throws -> String {
        if value is NSNull { return "nil" }
        // Check NSNumber (and CFBoolean) before Bool because Foundation bridges numeric NSNumber(1) to Bool.
        if let number = value as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                return number.boolValue ? "true" : "false"
            }
            if BackendFiles.isFloat(number) {
                if String(cString: number.objCType) == "f" {
                    let single = number.floatValue
                    guard single.isFinite else { throw BackendStorageError.malformed }
                    return String(single)
                }
                let double = number.doubleValue
                guard double.isFinite else { throw BackendStorageError.malformed }
                return String(double)
            }
            if let signed = Int64(exactly: number) { return String(signed) }
            if let unsigned = UInt64(exactly: number) { return String(unsigned) }
            return number.stringValue
        }
        if let flag = value as? Bool { return flag ? "true" : "false" }
        if let text = value as? String { return string(text) }
        if let array = value as? [Any] {
            return "{\(try array.map { try encode($0) }.joined(separator: ","))}"
        }
        if let dict = value as? [String: Any] {
            var pairs: [String] = []
            pairs.reserveCapacity(dict.count)
            for key in dict.keys.sorted() {
                if let item = dict[key] {
                    pairs.append("[\(string(key))]=\(try encode(item))")
                }
            }
            return "{\(pairs.joined(separator: ","))}"
        }
        throw BackendStorageError.malformed
    }
}
