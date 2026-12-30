import Foundation
import CoreFoundation

struct GenerationError: Error, CustomStringConvertible {
    let description: String
    init(_ message: String) { description = message }
}
func object(_ url: URL) throws -> [String: Any] {
    guard let value = try MGTMetadataJSON.decode(Data(contentsOf: url)) as? [String: Any] else {
        throw GenerationError("Expected object: \(url.path)")
    }
    return value
}
func text(_ value: Any?, _ field: String) throws -> String {
    guard let value = value as? String else { throw GenerationError("Missing string: \(field)") }
    return value
}
func quote(_ value: String) -> String {
    // Match json.dumps(ensure_ascii=False), including control escapes, without
    // Foundation's optional slash escaping or a second interpolation grammar.
    var result = "\""
    for scalar in value.unicodeScalars {
        switch scalar.value {
        case 34: result += "\\\""
        case 92: result += "\\\\"
        case 8: result += "\\b"
        case 9: result += "\\t"
        case 10: result += "\\n"
        case 12: result += "\\f"
        case 13: result += "\\r"
        case 0..<32: result += String(format: "\\u%04x", scalar.value)
        default: result.unicodeScalars.append(scalar)
        }
    }
    return result + "\""
}
func number(_ value: Any?, _ field: String) throws -> NSNumber {
    guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), n.doubleValue.isFinite else {
        throw GenerationError("Expected finite number: \(field)")
    }
    return n
}
func bool(_ value: Any?, _ field: String) throws -> Bool {
    guard let n = value as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() else {
        throw GenerationError("Expected boolean: \(field)")
    }
    return n.boolValue
}
func floating(_ n: NSNumber) -> Bool { String(cString: n.objCType) == "d" || String(cString: n.objCType) == "f" }
func doubleLiteral(_ value: Double) -> String {
    let s = String(value)
    // Python uses fixed notation for exponents [-4, 15].
    if let e = s.firstIndex(of: "e"), let exponent = Int(s[s.index(after: e)...]), (-4..<16).contains(exponent) {
        let places = max(0, s[..<e].filter { $0.isNumber }.count - 1 - exponent)
        let fixed = String(format: "%.*f", locale: Locale(identifier: "en_US_POSIX"), places, value)
        return fixed.contains(".") ? fixed : fixed + ".0"
    }
    return s
}
func literal(_ n: NSNumber, forceDouble: Bool = false) -> String {
    floating(n) || forceDouble ? doubleLiteral(n.doubleValue) : n.stringValue
}
func swiftCase(_ name: String) -> String {
    let parts = name.components(separatedBy: "_")
    return parts[0] + parts.dropFirst().map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined()
}
func matches(_ value: String, _ pattern: String) -> Bool { value.range(of: pattern, options: .regularExpression) != nil }
/// Serialize the shared contract's normalized metadata in the established
/// binding field order. Defaults and validation belong to that contract.
/// The Worker reports its pack version as `backendVersion`, not in here.
func renderPublicMetadata(_ m: MGTModuleManifestContract.Object) -> String {
    let target = m["targetApplication"] as! MGTModuleManifestContract.Object
    var fields = ["\"processName\": " + quote(target["processName"] as! String),
                  "\"bundleIdentifier\": " + quote(target["bundleIdentifier"] as! String)]
    if let suffix = target["executablePathSuffix"] as? String { fields.append("\"executablePathSuffix\": " + quote(suffix)) }
    var result = ["\"id\": " + quote(m["id"] as! String),
                  "\"displayName\": " + quote(m["displayName"] as! String),
                  "\"protocolVersion\": " + String(m["protocolVersion"] as! Int),
                  "\"targetApplication\": {" + fields.joined(separator: ", ") + "}"]
    if let save = m["saveManagement"] as? MGTModuleManifestContract.Object {
        result.append("\"saveManagement\": {\"supported\": \(save["supported"] as! Bool), \"hotBackup\": \(save["hotBackup"] as! Bool), \"restorePolicy\": " + quote(save["restorePolicy"] as! String) + ", \"stagedRestore\": \(save["stagedRestore"] as! Bool)}")
    }
    return "{" + result.joined(separator: ", ") + "}"
}
let header = "// Generated from module manifests. Do not edit.\n"
func flagProperty(_ signature: String, _ matches: [String], total: Int, value: Bool) -> [String] {
    if matches.isEmpty || matches.count == total {
        return ["", "    \(signature) {", "        return \(matches.isEmpty ? !value : value)", "    }"]
    }
    return ["", "    \(signature) {", "        switch self {", "        case \(matches.joined(separator: ", ")): return \(value)", "        default: return \(!value)", "        }", "    }"]
}
/// The Worker and pack.json must use the same validated source rows.
func commands(_ url: URL, manifest: [String: Any], worker: Bool = true, localizations: LocalizationCheck = .commandLabels) throws
    -> (enumName: String, source: String, rows: [[String: Any]]) {
    guard let spec = manifest["commandContract"] as? [String: Any], spec["metadata"] as? String == "commands.json",
          let rows = try MGTMetadataJSON.decode(Data(contentsOf: url)) as? [[String: Any]], !rows.isEmpty else {
        throw GenerationError("Missing command contract: \(url.path)")
    }
    let allowed: Set<String> = ["metadata", "enumName", "defaultTimeoutSeconds", "portableNumericTest", "sharedNumericEditorInventory"]
    guard Set(spec.keys).isSubset(of: allowed) else { throw GenerationError("Unknown command contract fields") }
    if let test = spec["portableNumericTest"], !(test is NSNull) {
        guard matches(try text(test, "portableNumericTest"), #"\Atest_[A-Za-z0-9_]+\.py\z"#) else { throw GenerationError("Invalid portable numeric entry") }
    }
    guard url.resolvingSymlinksInPath() == url.standardizedFileURL else { throw GenerationError("Command metadata must not use symlinks") }
    try validateControls(rows, manifest: manifest, module: url.deletingLastPathComponent(), localizations: localizations)
    let frontend = manifest["frontend"] as? [String: Any] ?? [:]
    // A pack that declares its workbench has no Swift frontend to name.
    let defaultEnum: String
    if worker, manifest["frontend"] == nil { defaultEnum = "PackCommand" }
    else {
        let swiftModule = try text(frontend["swiftModule"], "frontend.swiftModule")
        guard matches(swiftModule, #"\A[A-Za-z_][A-Za-z0-9_]*\z"#) else {
            throw GenerationError("frontend.swiftModule must be a Swift module identifier.")
        }
        defaultEnum = swiftModule + "Command"
    }
    let enumName = try text(spec["enumName"] ?? defaultEnum, "enumName")
    guard matches(enumName, #"\A[A-Za-z_][A-Za-z0-9_]*\z"#) else { throw GenerationError("Invalid command enum") }
    let timeout = try number(spec["defaultTimeoutSeconds"] ?? 6.0, "defaultTimeoutSeconds").doubleValue
    guard MGTModuleManifestContract.isValidCommandTimeout(timeout) else { throw GenerationError("Invalid default timeout: expected 1 nanosecond through 24 hours") }
    var names: [String] = [], seen = Set<String>()
    for row in rows {
        let required: Set<String> = ["name", "timeoutSeconds", "requiresTrustedTarget", "requiresTargetOwnership", "supportsOfflineIntent"]
        guard Set(row.keys).isSuperset(of: required), Set(row.keys).isSubset(of: required.union(["controls", "pureObservation"])) else { throw GenerationError("Invalid command fields") }
        let name = try text(row["name"], "name"), key = swiftCase(name)
        guard matches(name, #"\A[a-z][a-z0-9]*(?:_[a-z0-9]+)*\z"#), seen.insert(key).inserted,
              try MGTModuleManifestContract.isValidCommandTimeout(number(row["timeoutSeconds"], "timeoutSeconds").doubleValue) else { throw GenerationError("Invalid command: \(name)") }
        for flag in ["requiresTrustedTarget", "requiresTargetOwnership", "supportsOfflineIntent"] { _ = try bool(row[flag], flag) }
        if try bool(row["supportsOfflineIntent"], "supportsOfflineIntent") && !bool(row["requiresTrustedTarget"], "requiresTrustedTarget") {
            throw GenerationError("Offline intent requires trusted target")
        }
        if try bool(row["supportsOfflineIntent"], "supportsOfflineIntent") && !bool(row["requiresTargetOwnership"], "requiresTargetOwnership") {
            throw GenerationError("Offline intent requires target ownership")
        }
        if let pure = row["pureObservation"], try bool(pure, "pureObservation") && bool(row["supportsOfflineIntent"], "supportsOfflineIntent") {
            throw GenerationError("Pure observation cannot support offline intent")
        }
        names.append(key)
    }
    var lines = ["// Generated from commands.json. Do not edit.", "import Foundation"]
    if !worker { lines.append("import TrainerCore") }
    lines += ["", "enum \(enumName): String" + (worker ? " {" : ", TrainerCommandContract {")]
    for (i, row) in rows.enumerated() { lines.append("    case \(names[i]) = \(quote(try text(row["name"], "name")))") }
    let cases = try rows.enumerated().filter { try number($0.element["timeoutSeconds"], "timeoutSeconds").doubleValue != timeout }
    lines += ["", "    var timeout: TimeInterval {"]
    if cases.isEmpty { lines.append("        return \(doubleLiteral(timeout))") }
    else {
        lines.append("        switch self {")
        for (i, row) in cases { lines.append("        case .\(names[i]): return \(doubleLiteral(try number(row["timeoutSeconds"], "timeoutSeconds").doubleValue))") }
        if cases.count < rows.count { lines.append("        default: return \(doubleLiteral(timeout))") }
        lines.append("        }")
    }
    lines.append("    }")
    for (signature, flag, value) in [("var supportsOfflineIntent: Bool", "supportsOfflineIntent", true), ("var pureObservation: Bool", "pureObservation", true), ("var requiresTargetOwnership: Bool", "requiresTargetOwnership", true), ("private var baseRequiresTrustedTarget: Bool", "requiresTrustedTarget", false)] {
        let selected = try rows.enumerated().filter { try ($0.element[flag].map { try bool($0, flag) } ?? false) == value }.map { "." + names[$0.offset] }
        lines += flagProperty(signature, selected, total: rows.count, value: value)
    }
    lines += ["", "    func offlineIntent(connected: Bool) -> Bool {", "        !connected && supportsOfflineIntent", "    }", "", "    func requiresTrustedTarget(connected: Bool) -> Bool {", "        baseRequiresTrustedTarget && !offlineIntent(connected: connected)", "    }"]
    var controlIDs = Set<String>(), shortcuts = Set<String>()
    for (i, row) in rows.enumerated() {
        for control in row["controls"] as? [[String: Any]] ?? [] {
            let id = try text(control["id"], "id"), name = id.prefix(1).uppercased() + id.dropFirst()
            guard matches(id, #"\A[A-Za-z][A-Za-z0-9_]*\z"#), controlIDs.insert(name).inserted else { throw GenerationError("Invalid control: \(id)") }
            let param = try text(control["valueParam"], "valueParam"), kind = try text(control["kind"], "kind")
            guard let fixed = control["fixedParams"] as? [String: String], fixed[param] == nil else { throw GenerationError("Invalid fixed params") }
            var type: String, defaultValue: String, bounds: String?
            if kind == "toggle" {
                type = "Bool"; defaultValue = String(try bool(control["default"], "default"))
            } else {
                let n = try number(control["default"], "default")
                type = floating(n) ? "Double" : "Int"; defaultValue = literal(n)
                guard let b = control["bounds"] as? [NSNumber], b.count == 2, b[0].doubleValue <= n.doubleValue, n.doubleValue <= b[1].doubleValue else { throw GenerationError("Invalid bounds") }
                bounds = "\(literal(b[0], forceDouble: type == "Double")) ... \(literal(b[1], forceDouble: type == "Double"))"
            }
            lines += ["", "    enum \(name) {", "        static let id = \(quote(id))", "        static let command = \(enumName).\(names[i])", "        static let valueParam = \(quote(param))", "        static let defaultValue = \(defaultValue)"]
            if let label = control["labelKey"] as? String { lines.append("        static let labelKey = \(quote(label))") }
            if let bounds {
                lines.append("        static let bounds = \(bounds)")
                if !worker { lines += try hostNumericLines(control) }
            }
            if let shortcut = control["shortcutId"] as? String {
                guard shortcuts.insert(shortcut).inserted else { throw GenerationError("Duplicate shortcut") }
                lines.append("        static let shortcutID = \(quote(shortcut))")
            }
            var fields = fixed.keys.sorted().map { quote($0) + ": " + quote(fixed[$0]!) }; fields.append("valueParam: value")
            lines += ["        static func params(_ value: \(type)) -> [String: Any] {", "            [\(fields.joined(separator: ", "))]", "        }", "    }"]
        }
    }
    lines += ["}", ""]
    return (enumName, lines.joined(separator: "\n"), rows)
}
enum WorkerBindingLayout {
    case flattened
    case swiftPM(planned: Bool)
}

func workerBinding(manifest: [String: Any], module: URL, layout: WorkerBindingLayout) throws -> String {
    let metadata = try MGTModuleManifestContract.publicMetadata(raw: manifest)
    let localizations: LocalizationCheck
    switch layout {
    case .flattened:
        localizations = .commandLabels
    case .swiftPM(let planned):
        // A declared Workbench requires both tables, even if neither is listed.
        if (manifest["hostCapabilities"] as? [String: Any])?["workbench"] != nil {
            localizations = planned ? .workbench : .workerTables
        } else {
            localizations = MGTProductInputPaths.swiftPMWorkerLocalizations(manifest).isEmpty ? .commandLabels : .workerTables
        }
    }
    let binding = try commands(module.appendingPathComponent("commands.json"), manifest: manifest, localizations: localizations)
    let configuration = binding.source + """

    typealias SelectedWorkerCommand = \(binding.enumName)
    enum WorkerConfiguration {
        static let manifestURL = URL(fileURLWithPath: CommandLine.arguments[1])
        static let identity = BackendProtocolExpectation(
            gameID: \(quote(metadata["id"] as! String)), hostProtocolVersion: \(MGTBuildManifest.hostProtocolVersion),
            moduleProtocolVersion: \(metadata["protocolVersion"] as! Int),
            hostProtocolRange: BackendHostProtocolRange(minimum: \(MGTBuildManifest.minimumHostProtocolVersion), maximum: \(MGTBuildManifest.hostProtocolVersion)))
        static let backendVersion = \(quote(metadata["packVersion"] as! String))
        static let gameJSON = \(quote(renderPublicMetadata(metadata)))
        static let displayName = \(quote(metadata["displayName"] as! String))
    }

    """
    guard case .swiftPM = layout else { return configuration }
    return configuration + """

    import TrainerBackendCore
    typealias BackendFiles = TrainerBackendCore.BackendFiles
    typealias BackendStorageError = TrainerBackendCore.BackendStorageError
    typealias TrainerJSON = TrainerBackendCore.TrainerJSON
    typealias LosslessJSONScalars = TrainerBackendCore.LosslessJSONScalars
    typealias BackendDiagnostic = TrainerBackendCore.BackendDiagnostic

    """
}

func generate(root: URL, target: URL, localizationInputs: [String]?) throws -> [String: Data] {
    guard target.lastPathComponent == "worker" else {
        throw GenerationError("Binding generation requires a Worker directory.")
    }
    let module = target.deletingLastPathComponent()
    let declaration = module.appendingPathComponent("module.json")
    let manifest: [String: Any]
    do { manifest = try object(declaration) }
    catch { throw GenerationError("Cannot read Worker declaration \(declaration.path). \(error)") }
    if let localizationInputs {
        // A cached native SwiftPM plan can retain obsolete file dependencies
        // after a manifest edit. Don't let a later translation edit go unseen.
        let sources = MGTProductInputPaths.swiftPMWorkerLocalizations(manifest)
        guard sources.elementsEqual(localizationInputs, by: { $0.utf8.elementsEqual($1.utf8) }) else {
            throw GenerationError("SwiftPM has stale localization inputs for \(module.lastPathComponent). Rebuild with --disable-build-manifest-caching.")
        }
    }
    let worker = try workerBinding(manifest: manifest, module: module, layout: .swiftPM(planned: localizationInputs != nil))
    var result = ["WorkerBinding.swift": Data(worker.utf8)]
    for source in try MGTProductInputPaths.swiftPMWorkerSources(root) {
        result[source.lastPathComponent] = try Data(contentsOf: source)
    }
    return result
}
let percentMeanings: Set<String> = ["relativeScale", "cappedScale", "coefficientOverride", "absoluteProbability", "addedPoints"]

func hostNumericLines(_ control: [String: Any]) throws -> [String] {
    guard let numeric = control["numeric"] as? [String: Any], let meaning = numeric["meaning"] as? String,
          percentMeanings.contains(meaning), let bounds = control["bounds"] as? [Any] else { return [] }
    let unit = try text(numeric["unit"], "unit")
    let basis = try text(numeric["basis"], "basis")
    func decimal(_ raw: Any?) throws -> ExactNumericDecimal {
        try ExactNumericDecimal(literal(number(raw, "numeric display value")))
    }
    func endpoint(_ raw: Any?) throws -> String {
        let value = try decimal(raw)
        return (unit == "factor" ? value.scaledFactor : value).swiftLiteral
    }
    let lower = try endpoint(bounds[0])
    let upper = try endpoint(bounds[1])
    let step = try numeric["step"] is NSNull ? "" : ", step: " + decimal(numeric["step"]).swiftLiteral
    let reset = try numeric["clear"] as? String == "neutral" ? ", reset: " + decimal(numeric["neutral"]).swiftLiteral : ""
    let toggle = (numeric["toggleId"] as? String).map { ", toggleID: \(quote($0))" } ?? ""
    return [
        "        static let percentField = TrainerPercentField(",
        "            .\(meaning), encodedAs: .\(unit), basis: \(quote(basis)),",
        "            percent: \(lower) ... \(upper)\(step)\(reset),",
        "            binding: .init(valueID: id\(toggle)))",
    ]
}
