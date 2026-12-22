import Foundation
import CoreFoundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

typealias Object = [String: Any]
struct EvidenceError: Error, CustomStringConvertible {
    let description: String
    init(_ message: String) { description = message }
}

func require(_ condition: Bool, _ message: String) throws {
    if !condition { throw EvidenceError(message) }
}
func matches(_ regex: String, _ value: String) -> Bool {
    value.range(of: "\\A(?:" + regex + ")\\z", options: .regularExpression) != nil
}
func checked<T>(_ value: Any?, _ message: String) throws -> T {
    guard let value = value as? T else { throw EvidenceError(message) }
    return value
}
func exactKeys(_ object: Object, _ keys: String...) -> Bool { Set(object.keys) == Set(keys) }
func strictBool(_ value: Any?) -> Bool? {
    guard let value = value as? NSNumber, CFGetTypeID(value) == CFBooleanGetTypeID() else { return nil }
    return value.boolValue
}
func strictInt(_ value: Any?) -> Int? {
    guard let value = value as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID(),
          !["f", "d"].contains(String(cString: value.objCType)) else { return nil }
    return value as? Int
}
func text(_ bytes: Data) throws -> String {
    guard let string = String(data: bytes, encoding: .utf8) else { throw EvidenceError("Invalid UTF-8") }
    return string
}
func trim(_ string: String) -> String { string.trimmingCharacters(in: .whitespacesAndNewlines) }
func lines(_ value: String) -> [String] {
    guard !value.isEmpty else { return [] }
    var result = value.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init)
    if result.last == "" { result.removeLast() }
    return result
}
func order(_ a: String, _ b: String) -> Bool { a.utf8.lexicographicallyPrecedes(b.utf8) }
func command(_ args: [String], environment: [String: String]? = nil,
             input: FileHandle? = nil, mergeError: Bool = false) throws -> Data {
    let process = Process(), pipe = Pipe()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = args
    process.environment = environment
    process.standardInput = input ?? FileHandle.nullDevice
    process.standardOutput = pipe
    process.standardError = mergeError ? pipe : FileHandle.nullDevice
    try process.run()
    let bytes = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    try require(process.terminationReason == .exit && process.terminationStatus == 0, "Command failed: \(args.joined(separator: " "))")
    return bytes
}
func canonicalPath(_ path: String) -> String {
    guard let result = realpath(path, nil) else { return URL(fileURLWithPath: path).standardizedFileURL.path }
    defer { free(result) }
    return String(cString: result)
}
func json(_ value: String) throws -> Any { try MGTMetadataJSON.decode(Data(value.utf8)) }

// Keep sorted, compact, ASCII JSON byte-compatible with the receipt schema-1 writer.
func receiptJSON(_ value: Any) throws -> String {
    if let object = value as? Object {
        return "{" + (try object.keys.sorted(by: order).map { try receiptJSON($0) + ":" + receiptJSON(object[$0]!) }).joined(separator: ",") + "}"
    }
    if let array = value as? [Any] { return "[" + (try array.map(receiptJSON)).joined(separator: ",") + "]" }
    let raw = try text(JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed, .withoutEscapingSlashes]))
    return raw.unicodeScalars.map { scalar in
        switch scalar.value {
        case 0...126: return String(scalar)
        case 127...0xffff: return String(format: "\\u%04x", scalar.value)
        default:
            let shifted = scalar.value - 0x10000
            return String(format: "\\u%04x\\u%04x", 0xd800 + (shifted >> 10), 0xdc00 + (shifted & 0x3ff))
        }
    }.joined()
}
