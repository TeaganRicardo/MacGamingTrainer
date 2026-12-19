import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

struct BackendProtocolExpectation {
    let gameID: String
    let hostProtocolVersion: Int
    let moduleProtocolVersion: Int

    func envelope(_ id: String?, ok: Bool) -> [String: Any] {
        ["id": id as Any, "type": "result", "ok": ok,
         "gameID": gameID, "protocolVersion": hostProtocolVersion,
         "moduleProtocolVersion": moduleProtocolVersion]
    }
}

/// The Host and worker must agree with Python str.strip() before hashing a profile
/// name. Foundation also trims U+200B and can redirect a save to a different file.
enum BackendProfileName {
    static func trimmed(_ name: String) -> String {
        func isContent(_ scalar: Unicode.Scalar) -> Bool {
            !scalar.properties.isWhitespace && !(0x1c...0x1f).contains(scalar.value)
        }
        let scalars = name.unicodeScalars
        guard let start = scalars.firstIndex(where: isContent),
              let end = scalars.lastIndex(where: isContent) else { return "" }
        return String(scalars[start...end])
    }
}

package struct BackendFailure: Equatable {
    package let code: String
    package let presentation: String
    let diagnostic: String?
    package let recoveryPath: String?
    /// Optional positional arguments for a presentation key. A game module
    /// sends the bare key and the values it needs; Core carries them without
    /// knowing the wording, and the owning module renders the sentence.
    package let presentationArguments: [String]
    package var outcomeUnknown = false
}

enum BackendTargetScope {
    case independent, observation, process(Int?)

    init(evidence: [String: Any]?) {
        switch evidence?["kind"] as? String {
        case "independent": self = .independent
        case "process": self = .process(evidence?["pid"] as? Int)
        default: self = .observation
        }
    }

    var isProcess: Bool {
        if case .process = self { return true }
        return false
    }
}

/// The Host creates the private directory. The selected worker opens that same
/// directory. Both endpoints use identical atomic publication and consumption.
final class BackendFileChannel: Sendable {
    let directory: URL
    let inlineBytes: Int
    private let descriptor: Int32

    init(directory: URL, inlineBytes: Int) throws {
        self.directory = directory
        self.inlineBytes = inlineBytes
        descriptor = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw Self.posixError() }
    }

    deinit { close(descriptor) }

    static func failure(_ message: String) -> NSError {
        BackendDiagnostic.fixedError(message, domain: "BackendProcess", code: 1)
    }

    static func posixError() -> NSError { NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }

    func encode(_ object: [String: Any]) throws -> Data {
        guard JSONSerialization.isValidJSONObject(object) else {
            throw Self.failure("Backend request contains an unencodable JSON value.")
        }
        let payload = try JSONSerialization.data(withJSONObject: object)
        return try frame(payload, id: object["id"] as? String)
    }

    /// Duplicate replies reuse their frozen JSON, never a consumed payload file.
    func frame(_ payload: Data, id: String?) throws -> Data {
        if payload.count + 1 <= inlineBytes {
            var data = payload
            data.append(10)
            return data
        }
        guard let id else { throw Self.failure("Missing payload ID.") }
        let name = "payload-" + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased() + ".json"
        let temporary = "." + name
        let file = openat(descriptor, temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard file >= 0 else { throw Self.posixError() }
        let handle = FileHandle(fileDescriptor: file, closeOnDealloc: true)
        defer {
            try? handle.close()
            _ = unlinkat(descriptor, temporary, 0)
        }
        try handle.write(contentsOf: payload)
        try handle.close()
        guard renameat(descriptor, temporary, descriptor, name) == 0 else { throw Self.posixError() }
        do {
            var control = try JSONSerialization.data(withJSONObject: [
                "id": id, "type": "mgt.file", "file": name, "bytes": payload.count,
            ])
            control.append(10)
            return control
        } catch {
            _ = unlinkat(descriptor, name, 0)
            throw error
        }
    }

    /// Read no more than the declared payload and one EOF probe. File reads
    /// may return a partial chunk, even if the complete payload is available.
    private static func readPayload(expectedBytes: Int, using read: (Int) throws -> Data?) rethrows -> Data? {
        var payload = Data()
        while payload.count < expectedBytes {
            guard let chunk = try read(expectedBytes - payload.count), !chunk.isEmpty else { break }
            payload.append(chunk)
        }
        guard payload.count == expectedBytes, try read(1)?.isEmpty != false else { return nil }
        return payload
    }

    func decode(_ envelope: [String: Any], using parse: (Data) throws -> Any = TrainerJSON.object(with:)) throws -> [String: Any] {
        guard envelope["type"] as? String == "mgt.file" else { return envelope }
        guard Set(envelope.keys) == ["id", "type", "file", "bytes"],
              let id = envelope["id"] as? String, !id.isEmpty, id.unicodeScalars.count <= 128,
              let name = envelope["file"] as? String,
              name.range(of: #"^payload-[0-9a-f]{32}\.json\z"#, options: .regularExpression) != nil,
              let number = envelope["bytes"] as? NSNumber, String(cString: number.objCType) != "d",
              let bytes = envelope["bytes"] as? Int, bytes >= inlineBytes else {
            throw Self.failure("Invalid private message descriptor.")
        }
        let file = openat(descriptor, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard file >= 0 else { throw Self.posixError() }
        let handle = FileHandle(fileDescriptor: file, closeOnDealloc: true)
        defer {
            try? handle.close()
            _ = unlinkat(descriptor, name, 0)
        }
        var metadata = stat()
        guard fstat(file, &metadata) == 0 else { throw Self.posixError() }
        guard metadata.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG), metadata.st_size == off_t(bytes) else {
            throw Self.failure("Invalid private message file type or length.")
        }
        guard let payload = try Self.readPayload(expectedBytes: bytes, using: handle.read(upToCount:)),
              let object = try parse(payload) as? [String: Any],
              let actual = object["id"] as? String, actual.utf8.elementsEqual(id.utf8) else {
            throw Self.failure("Invalid private message body or request ID.")
        }
        return object
    }
}
