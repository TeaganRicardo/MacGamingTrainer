import CoreFoundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
import Foundation

package enum BackendStorageError: Error, Equatable {
    case malformed
    case invalidPayload
    case unsupportedVersion(Int)
    case oversizedVersion
    case fileChanged
}

/// Same lock inodes and publication protocol as core.persistence and core.runtime_recovery.
package enum BackendFiles {
    private static func failure() -> NSError {
        NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
    }

    package static func withLock<T>(at lock: URL, _ body: () throws -> T) throws -> T {
        try FileManager.default.createDirectory(at: lock.deletingLastPathComponent(), withIntermediateDirectories: true)
        let fd = open(lock.path, O_CREAT | O_WRONLY | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw failure() }
        defer { close(fd) }
        guard flock(fd, LOCK_EX) == 0 else { throw failure() }
        return try body()
    }

    package static func read(_ url: URL) throws -> Data? {
        do { return try Data(contentsOf: url) }
        catch CocoaError.fileReadNoSuchFile { return nil }
    }

    package static func syncDirectory(_ directory: URL) {
        // Publication has already succeeded. A filesystem may not support directory sync.
        let fd = open(directory.path, O_RDONLY | O_CLOEXEC)
        if fd >= 0 {
            fsync(fd)
            close(fd)
        }
    }

    package static func write(
        _ data: Data, to url: URL, exclusive: Bool = false, beforeReplace: () throws -> Void = {}
    ) throws {
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var pattern = directory.appendingPathComponent(".\(url.lastPathComponent).XXXXXX").path.utf8CString
        let fd = pattern.withUnsafeMutableBufferPointer { mkstemp($0.baseAddress!) }
        guard fd >= 0 else { throw failure() }
        let temporary = String(decoding: pattern.dropLast().map { UInt8(bitPattern: $0) }, as: UTF8.self)
        defer { unlink(temporary) }
        do {
            let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            try file.write(contentsOf: data)
            try file.synchronize()
            try file.close()
        }
        try beforeReplace()
        let result = exclusive ? link(temporary, url.path) : rename(temporary, url.path)
        guard result == 0 else { throw failure() }
        syncDirectory(directory)
    }

    package static func quarantine(_ url: URL) throws {
        let date = Date().ISO8601Format().replacingOccurrences(of: "-", with: "").replacingOccurrences(of: ":", with: "")
        let destination = url.appendingPathExtension("corrupt-\(date)-\(UUID().uuidString.prefix(8))")
        try FileManager.default.moveItem(at: url, to: destination)
        syncDirectory(url.deletingLastPathComponent())
    }

    package static func json(_ data: Data) throws -> [String: Any] {
        let value: Any
        do { value = try TrainerJSON.request(with: data) }
        catch { throw BackendStorageError.malformed }
        guard let document = value as? [String: Any] else {
            throw BackendStorageError.malformed
        }
        return document
    }

    // A version token can be wider than both UInt64 and finite Double.
    private struct WideVersion: CustomStringConvertible {
        let description: String
    }

    /// Future documents are opaque. An unrelated number outside this Worker's
    /// range must not authorize quarantine, repair, or deletion. On a failed
    /// decode, expose only the header of a provably newer format. An owner
    /// may also isolate an independently versioned section of valid JSON.
    package static func versionedJSON(_ data: Data, through current: Int,
                                      payloadVersion: (key: String, current: Int)? = nil,
                                      recoverSection: ((Data) throws -> [String: Any])? = nil) throws -> [String: Any] {
        do { return try json(data) }
        catch BackendStorageError.malformed {
            var tokens: [String] = []
            guard let fields = try? TrainerJSON.object(with: data, rejectTrailingCommas: true, uniqueKeys: true, number: {
                tokens.append($0)
                return NSNumber(value: tokens.count - 1)
            }) as? [String: Any] else { throw BackendStorageError.malformed }

            var header: [String: Any] = [:]
            func newer(_ key: String, than limit: Int) -> Bool {
                guard let slot = integer(fields[key]) else { return false }
                let token = tokens[slot]
                guard token.utf8.allSatisfy({ (48...57).contains($0) }) else { return false }
                if let version = Int(token) {
                    header[key] = version
                    return version > limit
                }
                header[key] = WideVersion(description: token)
                return true
            }
            guard newer("schemaVersion", than: current) ||
                    payloadVersion.map({ newer($0.key, than: $0.current) }) == true else {
                if let recoverSection { return try recoverSection(data) }
                throw BackendStorageError.malformed
            }
            header["name"] = fields["name"] as? String
            header["updatedAt"] = fields["updatedAt"] as? String
            return header
        }
    }

    /// The canonical pack filename is authoritative even if its schema is
    /// missing. Source module declarations retain their existing JSON dialect.
    package static func moduleManifestData(at url: URL) throws -> Data {
        let data = try Data(contentsOf: url)
        if url.lastPathComponent == "pack.json" || RuntimePackJSON.hasSchemaMarker(data) {
            try RuntimePackJSON.validate(data)
        }
        return data
    }

    package static func moduleManifest(at url: URL) throws -> [String: Any] {
        try json(moduleManifestData(at: url))
    }

    /// Read only the declared build identifier. The caller still owns all
    /// architecture, compatibility, installed-file and live-target evidence.
    package static func supportedBuildUUID(at url: URL) throws -> UUID {
        struct Manifest: Decodable {
            struct Build: Decodable { let uuid: UUID }
            let supportedBuild: Build
        }
        return try JSONDecoder().decode(Manifest.self, from: moduleManifestData(at: url)).supportedBuild.uuid
    }

    package static func isFloat(_ number: NSNumber) -> Bool {
        #if canImport(Darwin)
        return CFNumberIsFloatType(number)
        #else
        return ["f", "d"].contains(String(cString: number.objCType))
        #endif
    }

    // Foundation will otherwise bridge true or 1.0 to an Int.
    package static func integer(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        guard !isFloat(number) else { return nil }
        return Int(exactly: number)
    }

    package static func number(_ value: Any?, in bounds: ClosedRange<Double>? = nil) -> Double? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              number.doubleValue.isFinite else { return nil }
        if let bounds, !bounds.contains(number.doubleValue) { return nil }
        return number.doubleValue
    }

    package static func schemaVersion(_ document: [String: Any], missing: Int = 0) throws -> Int {
        guard let raw = document["schemaVersion"] else { return missing }
        return try version(raw)
    }

    /// The version of a document written by a later release, or nil if this release may read it.
    package static func newerVersion(of document: [String: Any], than current: Int, missing: Int = 0) throws -> String? {
        do {
            let version = try schemaVersion(document, missing: missing)
            return version > current ? String(version) : nil
        } catch BackendStorageError.oversizedVersion {
            return document["schemaVersion"].map { "\($0)" }
        }
    }

    package static func version(_ raw: Any) throws -> Int {
        if raw is WideVersion { throw BackendStorageError.oversizedVersion }
        if let value = integer(raw), value >= 0 { return value }
        // A stored JSON integer may be wider than Int and UInt64. Never mistake
        // their floating bridge for a missing key or quarantine future data.
        if let value = raw as? NSNumber, value.doubleValue >= Double(Int.max) {
            throw BackendStorageError.oversizedVersion
        }
        throw BackendStorageError.malformed
    }
}

/// Player-facing Worker labels come from the selected module's declared locale tables.
/// The Worker resolves them before returning established Save row/presentation values.
extension BackendFiles {
    private static let localizationTables: [String: [String: String]] = {
        let urls: [URL]
        let args = CommandLine.arguments
        let moduleWorker = (args.count == 4 && args[2] == "--game") ||
            (args.count == 3 && args[2] == "--bootstrap-mailbox")
        if moduleWorker {
            // Worker mode is authoritative even if the declaration disappears
            // after startup. A corrupt pack must never select fixture authority.
            let manifestURL = URL(fileURLWithPath: args[1])
            guard let manifest = try? BackendFiles.moduleManifest(at: manifestURL) else {
                // No decoded schema is available when the declaration vanished.
                // Preserve the legacy module diagnostic and the same fail-closed
                // authority; the runtime pack has its distinct resource field.
                if manifestURL.lastPathComponent == "pack.json" {
                    preconditionFailure("Missing or malformed Worker localization manifest")
                }
                preconditionFailure("Missing or malformed Worker localization manifest/appResources")
            }
            let root = manifestURL.deletingLastPathComponent()
            let resourcePaths: [String]
            if manifest["packSchemaVersion"] != nil {
                guard let resources = manifest["resources"] as? [String] else {
                    preconditionFailure("Missing or malformed Worker localization pack resources")
                }
                resourcePaths = resources
            } else {
                guard let resources = manifest["appResources"] as? [[String: Any]] else {
                    preconditionFailure("Missing or malformed Worker localization manifest/appResources")
                }
                resourcePaths = resources.map { $0["destination"] as! String }
            }
            urls = resourcePaths
                .filter { $0.hasSuffix(".en.json") || $0.hasSuffix(".zh-CN.json") }
                .map { root.appendingPathComponent($0) }
        } else if let fixture = ProcessInfo.processInfo.environment["MGT_WORKER_LOCALIZATION_FILES"] {
            // Source-only fixture executables that do not take a module manifest
            // explicitly supply their one module's localization files.
            let files = try! JSONDecoder().decode([String].self, from: Data(fixture.utf8))
            urls = files.map { URL(fileURLWithPath: $0) }
        } else {
            urls = []
        }
        var result: [String: [String: String]] = [:]
        for url in urls {
            let language = url.lastPathComponent.hasSuffix(".zh-CN.json") ? "zh-CN" : "en"
            precondition(result[language] == nil, "Duplicate Worker locale: " + language)
            result[language] = try! localizedEntries(Data(contentsOf: url))
        }
        return result
    }()
    /// The Host's localization contract accepts the original headerless v1 tables.
    /// The exact token must be 1 if versioned: Foundation may bridge 1.0 to Int(1).
    package static func localizedEntries(_ data: Data) throws -> [String: String] {
        do { return try TrainerJSON.moduleStringEntries(data) }
        catch { throw BackendStorageError.malformed }
    }

    private static let placeholders = try! NSRegularExpression(pattern: #"\{([0-9]+)\}"#)

    package static func localizedText(_ key: String, _ language: String, _ arguments: [String] = []) -> String {
        guard let text = localizedTextIfPresent(key, language, arguments) else {
            let locale = language == "zh-CN" ? "zh-CN" : "en"
            preconditionFailure("Missing Worker localization: \(key) (\(locale))")
        }
        return text
    }

    /// Dynamic native catalog identifiers can lack product text.
    package static func localizedTextIfPresent(_ key: String, _ language: String, _ arguments: [String] = []) -> String? {
        let locale = language == "zh-CN" ? "zh-CN" : "en"
        guard let template = localizationTables[locale]?[key] else { return nil }
        // Static labels need no Foundation string conversion or placeholder scan.
        guard template.utf8.contains(UInt8(ascii: "{")) else { return template }
        // Replace from the end so interpolated argument text is never interpreted as a token.
        let result = NSMutableString(string: template)
        let matches = placeholders.matches(in: template, range: NSRange(location: 0, length: result.length))
        for match in matches.reversed() {
            let index = Int((template as NSString).substring(with: match.range(at: 1)))!
            result.replaceCharacters(in: match.range, with: arguments[index])
        }
        return result as String
    }
}
