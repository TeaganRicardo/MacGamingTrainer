import Foundation

/// Locate members of an already validated JSON object without decoding opaque
/// values. Reserializing a future document could round numbers, collapse 1.0
/// into an integer, or change a nested name that belongs to another format.
enum OpaqueProfile {
    static func isLink(_ path: URL) throws -> Bool {
        do { return try path.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == true }
        catch CocoaError.fileReadNoSuchFile { return false }
    }

    private static func ranges(_ field: String, in data: Data) throws -> [Range<Int>] {
        var depth = 0, key = 0, value = 0
        var quoted = false, escaped = false, matches = false
        var ranges: [Range<Int>] = []
        for i in data.indices {
            let byte = data[i]
            if quoted {
                if escaped { escaped = false }
                else if byte == 92 { escaped = true }
                else if byte == 34 { quoted = false }
                continue
            }
            if depth == 1 {
                if byte == 58 { // colon
                    let token = try JSONSerialization.jsonObject(with: data[key..<i], options: .fragmentsAllowed)
                    matches = token as? String == field
                    value = i + 1
                }
                if byte == 44 || byte == 125 { // comma or closing brace
                    if matches {
                        var end = i
                        let whitespace: Set<UInt8> = [9, 10, 13, 32]
                        while value < end && whitespace.contains(data[value]) { value += 1 }
                        while end > value && whitespace.contains(data[end - 1]) { end -= 1 }
                        ranges.append(value..<end)
                    }
                    key = i + 1
                    matches = false
                }
            }
            switch byte {
            case 34: quoted = true
            case 91, 123:
                if depth == 0 { key = i + 1 }
                depth += 1
            case 93, 125: depth -= 1
            default: break
            }
        }
        return ranges
    }

    static func hasUniqueEnvelope(_ fields: [String: Any], in data: Data) throws -> Bool {
        for field in fields.keys where try ranges(field, in: data).count != 1 { return false }
        if let shortcuts = fields["shortcuts"] as? [String: Any], shortcuts[ProfileShortcuts.marker] != nil,
           let range = try ranges("shortcuts", in: data).first {
            return try ranges(ProfileShortcuts.marker, in: Data(data[range])).count == 1
        }
        return true
    }

    // Only for versions the ordinary decoder classified as oversized. Reject
    // large floating-point tokens: schema versions must be JSON integers.
    static func oversizedSchema(_ field: String, in data: Data) throws -> String {
        guard let range = try ranges(field, in: data).last,
              data[range].allSatisfy({ (48...57).contains($0) }) else { throw BackendStorageError.oversizedVersion }
        let version = String(decoding: data[range], as: UTF8.self)
        guard Int(version) == nil else { throw BackendStorageError.oversizedVersion }
        return version
    }

    /// The envelope has passed strict syntax and unique-key checks. Decode
    /// all settings normally, omitting only the body of a newer layout.
    static func withoutFutureShortcutBody(_ data: Data) throws -> [String: Any] {
        guard let section = try ranges("shortcuts", in: data).first else { throw BackendStorageError.malformed }
        let layout = Data(data[section])
        guard layout.first == UInt8(ascii: "{"),
              let marker = try ranges(ProfileShortcuts.marker, in: layout).first,
              layout[marker].allSatisfy({ (48...57).contains($0) }) else { throw BackendStorageError.malformed }
        let version = Int(String(decoding: layout[marker], as: UTF8.self))
        if let version, version <= BackendProfileShortcutLayout.current { throw BackendStorageError.malformed }

        var readable = data
        readable.replaceSubrange(section, with: "{}".utf8)
        var fields = try BackendFiles.json(readable)
        // An oversized marker must still stop Core from applying an empty layout.
        fields["shortcuts"] = [ProfileShortcuts.marker: version.map { $0 as Any } ?? NSNull()]
        return fields
    }

    static func preservingShortcuts(from previous: Data, in encoded: Data) throws -> Data {
        guard let original = try ranges("shortcuts", in: previous).last,
              let destination = try ranges("shortcuts", in: encoded).last else { throw BackendStorageError.malformed }
        var output = encoded
        output.replaceSubrange(destination, with: previous[original])
        return output
    }

    static func copying(_ data: Data, as name: String) throws -> Data {
        let value = try JSONEncoder().encode(name)
        let positions = try ranges("name", in: data)
        var output = data
        if positions.isEmpty {
            guard let opening = data.firstIndex(of: 123) else { throw BackendStorageError.malformed }
            output.insert(contentsOf: Data("\"name\":".utf8) + value + [44], at: opening + 1)
        } else {
            for range in positions.reversed() { output.replaceSubrange(range, with: value) }
        }
        return output
    }
}

extension ProfileStore {
    func managementVersion(_ raw: Fields, in data: Data, editing: Bool = false) throws -> (key: String, version: String)? {
        do {
            let version = try BackendFiles.schemaVersion(raw)
            guard editing || version >= versions.lowerBound else { return nil }
            if version > versions.upperBound { return ("newerSchemaVersion", String(version)) }
        } catch BackendStorageError.oversizedVersion {
            return ("newerSchemaVersion", try OpaqueProfile.oversizedSchema("schemaVersion", in: data))
        }
        guard let payloadVersion, let nested = raw[payloadVersion.key] else { return nil }
        do {
            let version = try BackendFiles.version(nested)
            if version > payloadVersion.current { return ("newerPayloadVersion", String(version)) }
        } catch BackendStorageError.oversizedVersion {
            return ("newerPayloadVersion", try OpaqueProfile.oversizedSchema(payloadVersion.key, in: data))
        } catch BackendStorageError.malformed {
            // Historical envelopes may infer the payload schema. Validate the migrated field in decode.
            let version = try BackendFiles.schemaVersion(raw)
            guard version < versions.upperBound, let migrated = try migrate?(raw, version),
                  let inferred = BackendFiles.integer(migrated[payloadVersion.key]),
                  (0...payloadVersion.current).contains(inferred) else {
                throw BackendStorageError.malformed
            }
        }
        return nil
    }

    func manageNewer(action: String, identifier: String, name: Any? = nil,
                     expectedRevision: String? = nil, includeRevision: Bool = false) throws -> Fields {
        guard !identifier.isEmpty, !identifier.contains("/"), !identifier.contains("\\"), !identifier.contains("\0") else {
            throw ProfileFailure.invalidName
        }
        let source = root.appendingPathComponent(identifier + ".json")
        func original() throws -> Data {
            guard try !OpaqueProfile.isLink(source), let data = try BackendFiles.read(source),
                  try managementVersion(document(data), in: data) != nil else { throw ProfileFailure.notFound }
            return data
        }
        if action == "export" { return ["profileBytes": try original().base64EncodedString()] }
        try BackendFiles.withLock(at: writerLock) {
            let data = try original()
            try Self.checkRevision(expectedRevision, data: data)
            switch action {
            case "copy":
                let destination = try Self.name(name)
                try BackendFiles.write(OpaqueProfile.copying(data, as: destination), to: path(destination), exclusive: true)
            case "delete":
                guard try BackendFiles.read(source) == data else { throw BackendStorageError.fileChanged }
                try FileManager.default.removeItem(at: source)
                BackendFiles.syncDirectory(root)
            default:
                throw ProfileFailure.invalidName
            }
        }
        return ["profiles": try list(includeRevision: includeRevision || expectedRevision != nil)]
    }
}
