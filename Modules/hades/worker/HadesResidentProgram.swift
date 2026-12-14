import CoreFoundation
import Foundation

/// Only module-owned Lua and normalized settings cross the command mailbox.
/// Keep the revision and gameplay-only reward identity compatible with the
/// existing resident so a rejoin never overwrites another revision's state.
struct HadesResidentProgram {
    private let revision: String
    private let definitionsID: String
    private let bootstrap: String

    init(directory: URL) throws {
        let data = try Data(contentsOf: directory.appendingPathComponent("runtime.lua"))
        let world = try BackendFiles.json(Data(contentsOf: directory.appendingPathComponent("world_catalog.json")))
        guard let template = String(data: data, encoding: .utf8),
              let rewards = world["rewards"] as? [String: [String: Any]] else { throw BackendStorageError.malformed }
        let definitions = rewards.mapValues { row in
            row.filter { !["names", "group", "section", "sectionNames"].contains($0.key) }
        }
        revision = saveHash(data)
        let source = template.replacingOccurrences(of: "__MGT_RESIDENT_SOURCE_SHA256__", with: revision)
        definitionsID = saveHash(try JSONSerialization.data(withJSONObject: definitions, options: [.sortedKeys, .withoutEscapingSlashes]))
        bootstrap = """
        local runtime = (function()
        \(source)
        end)()
        if runtime.worldDefinitions then
          assert(runtime.worldDefinitionsIdentity=="\(definitionsID)", "hades.error.restartRequired")
        else
          runtime.worldDefinitions=\(try Self.literal(definitions))
          runtime.worldDefinitionsIdentity="\(definitionsID)"
        end
        """
    }

    private static func literal(_ value: Any) throws -> String {
        if let fields = value as? [String: Any] {
            let entries = try fields.keys.sorted().map { "[\(try literal($0))]=\(try literal(fields[$0]!))" }
            return "{" + entries.joined(separator: ",") + "}"
        }
        if let text = value as? String {
            return "\"" + text.utf8.map {
                (32...126).contains($0) && $0 != 34 && $0 != 92 ? String(UnicodeScalar($0)) : String(format: "\\%03d", $0)
            }.joined() + "\""
        }
        guard let number = value as? NSNumber, number.doubleValue.isFinite else { throw BackendStorageError.malformed }
        if CFGetTypeID(number) == CFBooleanGetTypeID() { return number.boolValue ? "true" : "false" }
        return number.stringValue
    }

    static func unavailable(_ id: String) -> String {
        #"{"__mgtReceipt":{"id":"\#(id)","method":"status"},"needsBootstrap":true}"#
    }

    func status(_ id: String) -> String {
        """
        local runtime=rawget(_G,"MacGamingTrainerHades")
        if type(runtime)~="table" or runtime.revision~="\(revision)" or not runtime.bootstrapId
          or not runtime.worldDefinitions or runtime.worldDefinitionsIdentity~="\(definitionsID)" then
          return '\(Self.unavailable(id))'
        end
        local result=runtime.status()
        \(receipt(id, method: "status"))
        """
    }

    func configure(_ id: String, features: HadesPreferences.Fields) throws -> String {
        """
        \(bootstrap)
        if not runtime.bootstrapId then
          runtime.bootstrapId="\(id)"
          runtime.generationId=runtime.bootstrapId
        end
        local result=runtime.configure(\(try Self.literal(features)))
        \(receipt(id, method: "configure"))
        """
    }

    private func receipt(_ id: String, method: String) -> String {
        """
        result.runtimeRevision="\(revision)"
        return '{"__mgtReceipt":{"id":"\(id)","method":"\(method)"},"result":'..runtime.json(result)..'}'
        """
    }
}
