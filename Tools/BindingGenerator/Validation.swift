import Foundation
import CoreFoundation

enum LocalizationCheck {
    case commandLabels, workerTables, workbench

    func entries(at path: URL) throws -> [String: Any] {
        if self == .workbench {
            // Match the Pack loader, including duplicate keys and UTF-8 BOMs.
            do { return try TrainerJSON.moduleStringEntries(Data(contentsOf: path)) }
            catch TrainerJSON.ModuleStringTableError.unsupportedVersion {
                throw GenerationError("Unsupported localization schema")
            }
        }
        let table = try object(path)
        guard let entries = table["entries"] as? [String: Any] else { throw GenerationError("Missing localization entries") }
        if self == .workerTables {
            if let raw = table["schemaVersion"] {
                let version = try number(raw, "schemaVersion")
                guard !floating(version), version == 1 else { throw GenerationError("Unsupported localization schema") }
            }
            guard entries.values.allSatisfy({ $0 is String }) else { throw GenerationError("Expected string values") }
        }
        return entries
    }
}

func validateControls(_ rows: [[String: Any]], manifest: [String: Any], module: URL, localizations: LocalizationCheck) throws {
    let required: Set<String> = ["id", "kind", "default", "valueParam", "fixedParams", "bounds", "labelKey", "shortcutId"]
    let numericFields: Set<String> = ["meaning", "basis", "unit", "step", "neutral", "clear", "toggleId", "storageUnit", "precision", "rounding", "lock"]
    let units: [String: Set<String>] = ["relativeScale": ["factor", "percentage"], "cappedScale": ["factor", "percentage"], "coefficientOverride": ["factor", "percentage"], "absoluteProbability": ["percentage"], "addedPoints": ["percentage"], "count": ["count"], "time": ["seconds"], "rate": ["perSecond"]]
    func check(_ value: Bool, _ reason: String) throws { if !value { throw GenerationError(reason) } }
    func decimal(_ value: Any?, _ field: String) throws -> ExactNumericDecimal {
        try ExactNumericDecimal(literal(number(value, field)))
    }
    var definitions: [String: [String: Any]] = [:], labels = Set<String>()
    for row in rows {
        guard let controls = row["controls"] == nil ? [] : row["controls"] as? [[String: Any]] else { throw GenerationError("Controls must be an array") }
        for item in controls {
            let id = try text(item["id"], "id"), kind = try text(item["kind"], "kind")
            let fields = Set(item.keys), allowed = required.union(kind == "value" ? ["numeric"] : kind == "toggle" ? ["valueId"] : [])
            try check(fields.isSuperset(of: required) && fields.isSubset(of: allowed), "Invalid fields for \(id)")
            let param = try text(item["valueParam"], "valueParam")
            try check(!param.isEmpty, "Empty valueParam")
            for key in ["labelKey", "shortcutId"] {
                if !(item[key] is NSNull) { try check(!(try text(item[key], key)).isEmpty, "Empty \(key)") }
            }
            if let label = item["labelKey"] as? String { labels.insert(label) }
            if kind == "toggle" {
                _ = try bool(item["default"], "default")
                try check(item["bounds"] is NSNull, "Toggle cannot have bounds")
            } else {
                try check(kind == "value", "Unsupported control kind")
                let n = try number(item["default"], "default"), isInt = !floating(n)
                guard let bounds = item["bounds"] as? [Any], bounds.count == 2,
                      let numeric = item["numeric"] as? [String: Any], Set(numeric.keys) == numericFields else { throw GenerationError("\(id): explicit numeric declaration required") }
                let lo = try number(bounds[0], "lower bound"), hi = try number(bounds[1], "upper bound")
                if isInt {
                    guard !floating(lo), !floating(hi), let lower = Int64(lo.stringValue),
                          let upper = Int64(hi.stringValue), let value = Int64(n.stringValue) else {
                        throw GenerationError("\(id): integer bounds and default must fit Int64.")
                    }
                    try check(lower <= value && value <= upper, "\(id): default outside bounds")
                } else {
                    try check(lo.doubleValue <= n.doubleValue && n.doubleValue <= hi.doubleValue, "\(id): default outside bounds")
                }
                let meaning = try text(numeric["meaning"], "meaning"), unit = try text(numeric["unit"], "unit")
                try check(units[meaning]?.contains(unit) == true, "Invalid numeric meaning/unit")
                try check(numeric["storageUnit"] as? String == unit && numeric["precision"] as? String == (isInt ? "integer" : "roundTrip") && numeric["rounding"] as? String == "reject" && numeric["lock"] as? String == "unsupported", "Invalid numeric encoding")
                try check(!(try text(numeric["basis"], "basis")).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "Empty basis")
                try check(meaning != "count" || isInt, "Counts must be Int")
                if !(numeric["toggleId"] is NSNull) { try check(!(try text(numeric["toggleId"], "toggleId")).isEmpty, "Empty toggleId") }
                func scaled(_ number: NSNumber, _ field: String) throws -> ExactNumericDecimal {
                    let value = try decimal(number, field)
                    return unit == "factor" ? value.scaledFactor : value
                }
                let lower = try scaled(lo, "lower"), upper = try scaled(hi, "upper")
                let value = try scaled(n, "default")
                if meaning == "absoluteProbability" {
                    try check(lower >= .zero && upper <= .hundred, "Probability outside 0...100")
                }
                let step = numeric["step"] is NSNull ? nil : try decimal(numeric["step"], "step")
                if let step { try check(step > .zero, "Step must be positive") }
                if isInt {
                    let scale = try ExactNumericDecimal(unit == "factor" ? "100" : "1")
                    try check(step?.isOnGrid(start: .zero, step: scale) == true, "Integer step required")
                }
                let neutral = numeric["neutral"] is NSNull ? nil : try decimal(numeric["neutral"], "neutral")
                if let neutral { try check(lower <= neutral && neutral <= upper, "Neutral outside bounds") }
                if meaning == "relativeScale" { try check(neutral == .hundred, "Relative scale neutral must be 100") }
                if let step {
                    for point in [upper, value, neutral].compactMap({ $0 }) {
                        try check(point.isOnGrid(start: lower, step: step), "\(id): value not on step")
                    }
                }
                if percentMeanings.contains(meaning) {
                    for (field, number) in [("lower bound", lower), ("upper bound", upper), ("step", step), ("neutral", neutral)] {
                        if let number { try check(number.hasHostPrecision, "\(id): display \(field) precision is not representable as Decimal") }
                    }
                }
                let clear = try text(numeric["clear"], "clear")
                try check(clear == "reject" || (clear == "neutral" && neutral != nil), "Invalid clear behavior")
            }
            definitions[id] = item
        }
    }
    for (id, item) in definitions {
        if item["kind"] as? String == "value", let numeric = item["numeric"] as? [String: Any], let other = numeric["toggleId"] as? String {
            try check(definitions[other]?["valueId"] as? String == id, "Unpaired toggle \(id)")
        } else if let other = item["valueId"], !(other is NSNull) {
            let other = try text(other, "valueId")
            try check((definitions[other]?["numeric"] as? [String: Any])?["toggleId"] as? String == id, "Unpaired value \(id)")
        }
    }
    if localizations != .commandLabels || !labels.isEmpty {
        let id = try text(manifest["id"], "id")
        for language in ["zh-CN", "en"] {
            let name = "\(id).\(language).json"
            let files = MGTProductInputPaths.localizationResources(manifest, named: name)
            try check(files.count <= 1, "Duplicate localization file \(name).")
            guard let source = files.first?["source"] else {
                throw GenerationError("Missing localization file \(name).")
            }
            let path: URL
            if let file = MGTProductInputPaths.supportedBuildResource(source) {
                let build = manifest["supportedBuild"] as? [String: Any]
                let root = try MGTBuildManifest.resolved(module, build?["referenceDirectory"],
                                                         "supportedBuild.referenceDirectory", directory: true)
                path = try MGTBuildManifest.resolved(root, file, "supported localization \(name)")
            } else {
                path = module.appendingPathComponent(source).resolvingSymlinksInPath()
                try check(path.path.hasPrefix(module.resolvingSymlinksInPath().path + "/"), "Localization escapes module")
            }
            do {
                let entries = try localizations.entries(at: path)
                for label in labels { try check(!(try text(entries[label], label)).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "Empty localization") }
            } catch {
                throw GenerationError("Invalid localization file \(path.path). \(error)")
            }
        }
    }
}
