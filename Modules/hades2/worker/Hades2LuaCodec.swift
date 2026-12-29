import CoreFoundation
import Foundation

/// Exact Lua 5.2 wire encoding for Hades II resident commands and batch replays.
enum Hades2LuaCodec {
    typealias Object = [String: Any]

    /// Preserves exact UTF-8 bytes inside a Lua 5.2 string literal.
    static func literal(_ value: String) -> String {
        LuaLiteral.string(value)
    }

    static func encode(_ raw: Any) throws -> String {
        do {
            return try LuaLiteral.encode(raw)
        } catch BackendStorageError.malformed {
            if containsNonFiniteNumber(raw) {
                throw WorkerFailure("invalid_request", "hades2.error.statFinite", diagnostic: "Input must be a finite number.")
            }
            throw WorkerFailure("invalid_request", "hades2.error.invalidParamsObject", diagnostic: "Unsupported parameter type.")
        }
    }

    private static func containsNonFiniteNumber(_ raw: Any) -> Bool {
        if let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() {
            return !number.doubleValue.isFinite
        }
        if let array = raw as? [Any] { return array.contains(where: containsNonFiniteNumber) }
        if let dict = raw as? Object { return dict.values.contains(where: containsNonFiniteNumber) }
        return false
    }

    static func mutationSource(
        command: String,
        params: Object,
        generation: String,
        acknowledgedRevision: Int?,
        resultLimit: Int
    ) throws -> String {
        var runtimeParams = params
        runtimeParams["includeCatalogs"] = false
        let encodedParams = try encode(runtimeParams)
        let rev = acknowledgedRevision.map(String.init) ?? "nil"
        return """
        local m=__MacGamingTrainerV1
        if not m or m.traitInventoryGeneration~=\(literal(generation)) then error("Hades II generation changed",0) end
        local tray=type(ActiveScreens)=="table" and ActiveScreens.TraitTrayScreen or nil
        if tray then
          if type(thread)~="function" or type(TraitTrayScreenClose)~="function" then
            return m.encodeObservation({__trainerTraitTrayHandoff="unsupported"})
          end
          if not tray.Closing then thread(TraitTrayScreenClose,tray) end
          return m.encodeObservation({__trainerTraitTrayHandoff="closing"})
        end
        return m.encodeObservation(m.observe(\(literal(command)),\(encodedParams),\(literal(generation)),\(rev)),\(resultLimit))
        """
    }

    static func batchSource(
        calls: [(command: String, params: Object)],
        generation: String,
        acknowledgedRevision: Int?,
        resultLimit: Int
    ) throws -> String {
        var encodedCalls: [String] = []
        encodedCalls.reserveCapacity(calls.count)
        for call in calls {
            var itemParams = call.params
            itemParams["includeCatalogs"] = false
            encodedCalls.append("{[\"command\"]=\(literal(call.command)),[\"params\"]=\(try encode(itemParams))}")
        }
        let rev = acknowledgedRevision.map(String.init) ?? "nil"
        return """
        local m=__MacGamingTrainerV1
        if not m or m.traitInventoryGeneration~=\(literal(generation)) then error("Hades II generation changed",0) end
        local tray=type(ActiveScreens)=="table" and ActiveScreens.TraitTrayScreen or nil
        if tray then
          if type(thread)~="function" or type(TraitTrayScreenClose)~="function" then
            return m.encodeObservation({__trainerTraitTrayHandoff="unsupported"})
          end
          if not tray.Closing then thread(TraitTrayScreenClose,tray) end
          return m.encodeObservation({__trainerTraitTrayHandoff="closing"})
        end
        return m.encodeObservation(m.observeBatch({\(encodedCalls.joined(separator: ","))},false,\(literal(generation)),\(rev)),\(resultLimit))
        """
    }
}
