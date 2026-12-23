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
        let catalog = directory.deletingLastPathComponent().appendingPathComponent("data/world_catalog.json")
        let world = try BackendFiles.json(Data(contentsOf: catalog))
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
        if value is NSNull { return "nil" }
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
        let data = try? JSONSerialization.data(withJSONObject: ["id": id, "method": "status"], options: [.sortedKeys])
        let header = data.map { String(decoding: $0, as: UTF8.self) } ?? #"{"id":"","method":"status"}"#
        return #"{"__mgtReceipt":\#(header),"needsBootstrap":true}"#
    }

    // The Host can only choose a declared command. Names and the order of
    // positional arguments come from this module, never from user text.
    func command(_ id: String, method: String, values: [String: Any]) throws -> String {
        var source = verified(id)
        if let scope = values["target"] as? [String: Any], let hero = scope["heroId"] as? String {
            source += "\nif runtime.status().heroId ~= \(try Self.literal(hero)) then return \(try Self.literal("stale:" + id)) end"
        }
        let keys: [String]
        var deferred = false
        switch method {
        case "configure": keys = ["features"]
        case "configure_locks": keys = ["health", "money", "rerolls", "resourceLocks"]
        case "disable_all", "open_sell_traits": keys = []
        case "set_feature": keys = ["feature", "value"]
        case "set_boon_rarity": keys = ["target", "forceLegendary", "forceDuo"]
        case "set_fishing_chance", "set_chaos_gate_chance": keys = ["chance"]
        case "set_value": keys = ["field", "value"]
        case "set_resource": keys = ["resource", "value"]
        case "lock_resource": keys = ["resource", "locked"]
        case "lock_vital": keys = ["vital", "locked"]
        case "lock_rerolls": keys = ["locked"]
        case "add_trait": keys = ["trait", "rarity", "level"]; deferred = true
        case "add_chaos_pair": keys = ["blessing", "curse", "rarity", "encounters"]; deferred = true
        case "update_trait": keys = ["instanceId", "rarity", "level"]; deferred = true
        case "set_trait_uses": keys = ["instanceId", "uses"]; deferred = true
        case "remove_trait", "expire_trait", "refresh_trait": keys = ["instanceId"]; deferred = true
        case "trait_command_result":
            return source + "\nreturn runtime.json(runtime.trait_command_result('\(id)'))"
        case "gain_resource", "spawn_reward", "generate_fishing", "generate_chaos_gate",
             "generate_chamber_object", "apply_world_exit", "cancel_world_exit",
             "apply_world_occurrence", "cancel_world_occurrence":
            let params = values.filter { $0.key != "target" }
            return source + "\nlocal result=runtime.\(method)(\(try Self.literal(params)))\n" + receipt(id, method: method)
        default: throw BackendStorageError.malformed
        }
        let args = try keys.map { try Self.literal(values[$0] ?? NSNull()) }.joined(separator: ",")
        if deferred {
            return source + "\nreturn runtime.json(runtime.submit_trait_command('\(id)','\(method)',table.pack(\(args))))"
        }
        return source + "\nlocal result=runtime.\(method)(\(args))\n" + receipt(id, method: method)
    }

    private func verified(_ id: String) -> String {
        let fallback = (try? Self.literal(Self.unavailable(id))) ?? "'\(Self.unavailable(id))'"
        return """
        local runtime=rawget(_G,"MacGamingTrainerHades")
        if type(runtime)~="table" or runtime.revision~="\(revision)" or not runtime.bootstrapId
          or not runtime.worldDefinitions or runtime.worldDefinitionsIdentity~="\(definitionsID)" then
          return \(fallback)
        end
        """
    }

    private func install(_ id: String) -> String {
        """
        \(bootstrap)
        if not runtime.bootstrapId then
          runtime.bootstrapId="\(id)"
          runtime.generationId=runtime.bootstrapId
        end
        """
    }

    func status(_ id: String, resuming: Bool) -> String {
        // Only the first status on a newly verified slot may initialize an
        // empty Lua world. Never replace an existing table, even a stale one.
        let initialize = resuming ? """
        if rawget(_G,"MacGamingTrainerHades")==nil then
          \(install(id))
        end
        """ : ""
        return """
        \(initialize)
        \(verified(id))
        local result=runtime.status()
        \(receipt(id, method: "status"))
        """
    }

    func configure(_ id: String, features: HadesPreferences.Fields) throws -> String {
        """
        \(install(id))
        local result=runtime.configure(\(try Self.literal(features)))
        \(receipt(id, method: "configure"))
        """
    }

    private func receipt(_ id: String, method: String) -> String {
        let data = try? JSONSerialization.data(withJSONObject: ["id": id, "method": method], options: [.sortedKeys])
        let header = data.map { String(decoding: $0, as: UTF8.self) } ?? #"{"id":"","method":""}"#
        let prefix = (try? Self.literal("{\"__mgtReceipt\":\(header),\"result\":")) ?? "'{\"__mgtReceipt\":{\"id\":\"\(id)\",\"method\":\"\(method)\"},\"result\":'"
        return """
        result.runtimeRevision="\(revision)"
        return \(prefix)..runtime.json(result)..'}'
        """
    }
}
