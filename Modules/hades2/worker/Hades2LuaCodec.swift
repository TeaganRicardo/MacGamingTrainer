import CoreFoundation
import Foundation

/// Exact Lua 5.2 wire encoding for Hades II resident commands and batch replays.
enum Hades2LuaCodec {
    typealias Object = [String: Any]

    /// Preserves exact UTF-8 bytes inside a Lua 5.2 string literal.
    static func literal(_ value: String) -> String {
        let digits = Array("0123456789abcdef".utf8)
        var bytes: [UInt8] = [34]
        for byte in value.utf8 {
            if byte >= 32 && byte != 34 && byte != 92 {
                bytes.append(byte)
            } else {
                bytes += [92, 120, digits[Int(byte >> 4)], digits[Int(byte & 15)]]
            }
        }
        bytes.append(34)
        return String(decoding: bytes, as: UTF8.self)
    }

    static func encode(_ raw: Any) throws -> String {
        if raw is NSNull { return "nil" }
        if let number = raw as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                return number.boolValue ? "true" : "false"
            }
            let objCType = String(cString: number.objCType)
            if objCType == "f" || objCType == "d" {
                let d = number.doubleValue
                guard d.isFinite else {
                    throw WorkerFailure("invalid_request", "hades2.error.statFinite", diagnostic: "Input must be a finite number.")
                }
                return String(d)
            }
            return String(number.int64Value)
        }
        if let value = raw as? Bool { return value ? "true" : "false" }
        if let string = raw as? String { return literal(string) }
        if let dict = raw as? Object {
            var pairs: [String] = []
            pairs.reserveCapacity(dict.count)
            for key in dict.keys.sorted() {
                if let item = dict[key] {
                    pairs.append("[\(literal(key))]=\(try encode(item))")
                }
            }
            return "{\(pairs.joined(separator: ","))}"
        }
        if let array = raw as? [Any] {
            let items = try array.map { try encode($0) }
            return "{\(items.joined(separator: ","))}"
        }
        throw WorkerFailure("invalid_request", "hades2.error.invalidParamsObject", diagnostic: "Unsupported parameter type.")
    }

    static func mutationSource(
        command: String,
        params: Object,
        generation: String,
        acknowledgedRevision: Int?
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
        return m.encodeObservation(m.observe(\(literal(command)),\(encodedParams),\(literal(generation)),\(rev)))
        """
    }

    static func batchSource(
        calls: [(command: String, params: Object)],
        generation: String,
        acknowledgedRevision: Int?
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
        return m.encodeObservation(m.observeBatch({\(encodedCalls.joined(separator: ","))},false,\(literal(generation)),\(rev)))
        """
    }
}
