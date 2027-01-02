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
          runtime.worldDefinitions=\(try LuaLiteral.encode(definitions))
          runtime.worldDefinitionsIdentity="\(definitionsID)"
        end
        """
    }

    private static func header(_ id: String, method: String) throws -> String {
        String(decoding: try JSONSerialization.data(withJSONObject: ["id": id, "method": method], options: [.sortedKeys]),
               as: UTF8.self)
    }

    /// The resident's answer when it is missing or of another revision.
    static func unavailable(_ id: String) throws -> String {
        #"{"__mgtReceipt":\#(try header(id, method: "status")),"needsBootstrap":true}"#
    }

    /// The answer of a command whose Hero is gone. Nothing ran.
    static func stale(_ id: String) -> String { "stale:" + id }

    // The Host can only choose a declared command. Names and the order of
    // positional arguments come from this module, never from user text.
    func command(_ id: String, method: String, values: [String: Any]) throws -> String {
        var source = try verified(id)
        let scope = values["target"] as? [String: Any]
        let hero = scope?["heroId"] as? String
        let metric = scope?["metricOwner"] as? String
        let rawMetric = ["set_value", "lock_vital", "lock_rerolls"].contains(method)
            || (method == "lock_resource" && values["resource"] as? String == "Money")
        let permanentResource = method == "set_resource"
            || (["lock_resource", "gain_resource"].contains(method) && values["resource"] as? String != "Money")
        let resourceOwner = values["expectedResourceOwner"] as? String
        // Ordinary durable restoration is deliberately session-wide. An
        // edit's compensation, however, is bound to its acknowledged save.
        let resourceScoped = permanentResource || (method == "configure_locks" && resourceOwner != nil)
        if (rawMetric && (hero?.isEmpty != false || metric?.isEmpty != false)) ||
            (resourceScoped && resourceOwner?.isEmpty != false) {
            return source + "\nreturn \(try LuaLiteral.encode(Self.stale(id)))"
        }
        if hero != nil || resourceScoped { source += "\nlocal observed=runtime.status()" }
        if resourceScoped, let resourceOwner {
            source += "\nif observed.resourceOwnerToken ~= \(try LuaLiteral.encode(resourceOwner)) then return \(try LuaLiteral.encode(Self.stale(id))) end"
        }
        if let hero {
            source += "\nif observed.heroId ~= \(try LuaLiteral.encode(hero)) then return \(try LuaLiteral.encode(Self.stale(id))) end"
            if let metric {
                source += "\nif observed.metricOwner ~= \(try LuaLiteral.encode(metric)) then return \(try LuaLiteral.encode(Self.stale(id))) end"
            }
        }
        let keys: [String]
        var deferred = false
        switch method {
        case "configure": keys = ["features"]
        case "configure_locks": keys = ["health", "money", "rerolls", "resourceLocks"]
        case "disable_all", "open_sell_traits": keys = []
        case "set_feature": keys = values["metricEnabled"] == nil ? ["feature", "value"] : ["feature", "value", "metricEnabled"]
        case "set_boon_rarity": keys = ["target", "forceLegendary", "forceDuo"]
        case "set_fishing_chance", "set_chaos_gate_chance": keys = ["chance"]
        case "set_value": keys = ["field", "value"]
        case "set_resource": keys = ["resource", "value"]
        case "lock_resource": keys = ["resource", "locked"]
        case "lock_vital": keys = ["vital", "locked"]
        case "lock_rerolls": keys = ["locked"]
        case "add_trait": keys = ["trait", "rarity", "level"]; deferred = true
        case "apply_aspect": keys = ["trait", "rarity"]; deferred = true
        case "add_chaos_pair": keys = ["blessing", "curse", "rarity", "encounters"]; deferred = true
        case "update_trait": keys = ["instanceId", "rarity", "level"]; deferred = true
        case "set_trait_uses": keys = ["instanceId", "uses"]; deferred = true
        case "remove_trait", "expire_trait", "refresh_trait": keys = ["instanceId"]; deferred = true
        case "trait_command_result":
            return source + "\nreturn runtime.json(runtime.trait_command_result('\(id)'))"
        case "gain_resource", "spawn_reward", "generate_fishing", "generate_chaos_gate",
             "generate_chamber_object", "apply_world_exit", "cancel_world_exit",
             "apply_world_occurrence", "cancel_world_occurrence":
            let params = values.filter { $0.key != "target" && $0.key != "expectedResourceOwner" }
            return try source + "\nlocal result=runtime.\(method)(\(LuaLiteral.encode(params)))\n" + receipt(id, method: method)
        default: throw BackendStorageError.malformed
        }
        let args = try keys.map { try LuaLiteral.encode(values[$0] ?? NSNull()) }.joined(separator: ",")
        if deferred {
            return source + "\nreturn runtime.json(runtime.submit_trait_command('\(id)','\(method)',table.pack(\(args))))"
        }
        return try source + "\nlocal result=runtime.\(method)(\(args))\n" + receipt(id, method: method)
    }

    private func verified(_ id: String) throws -> String {
        """
        local runtime=rawget(_G,"MacGamingTrainerHades")
        if type(runtime)~="table" or runtime.revision~="\(revision)" or not runtime.bootstrapId
          or not runtime.worldDefinitions or runtime.worldDefinitionsIdentity~="\(definitionsID)" then
          return \(try LuaLiteral.encode(Self.unavailable(id)))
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

    func status(_ id: String, resuming: Bool) throws -> String {
        // Only the first status on a newly verified slot may initialize an
        // empty Lua world. Never replace an existing table, even a stale one.
        let initialize = resuming ? """
        if rawget(_G,"MacGamingTrainerHades")==nil then
          \(install(id))
        end
        """ : ""
        return """
        \(initialize)
        \(try verified(id))
        local result=runtime.status()
        \(try receipt(id, method: "status"))
        """
    }

    func configure(_ id: String, features: HadesPreferences.Fields) throws -> String {
        """
        \(install(id))
        local result=runtime.configure(\(try LuaLiteral.encode(features)))
        \(try receipt(id, method: "configure"))
        """
    }

    private func receipt(_ id: String, method: String) throws -> String {
        let prefix = "{\"__mgtReceipt\":\(try Self.header(id, method: method)),\"result\":"
        return """
        result.runtimeRevision="\(revision)"
        return \(try LuaLiteral.encode(prefix))..runtime.json(result)..'}'
        """
    }
}
