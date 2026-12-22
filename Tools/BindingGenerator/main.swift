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
func publicMetadata(_ m: [String: Any]) throws -> String {
    let target = m["targetApplication"] as? [String: Any] ?? [:]
    var fields = ["\"processName\": " + quote(try text(target["processName"], "processName").trimmingCharacters(in: .whitespacesAndNewlines)),
                  "\"bundleIdentifier\": " + quote((target["bundleIdentifier"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines))]
    let suffix = (target["executablePathSuffix"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    if !suffix.isEmpty { fields.append("\"executablePathSuffix\": " + quote(suffix)) }
    var result = ["\"id\": " + quote(try text(m["id"], "id")),
                  "\"displayName\": " + quote(try text(m["displayName"], "displayName").trimmingCharacters(in: .whitespacesAndNewlines)),
                  "\"protocolVersion\": " + (try number(m["protocolVersion"], "protocolVersion")).stringValue,
                  "\"targetApplication\": {" + fields.joined(separator: ", ") + "}"]
    if let save = m["saveManagement"] as? [String: Any] {
        let hot = try bool(save["hotBackup"] ?? true, "hotBackup")
        let staged = try bool(save["stagedRestore"] ?? false, "stagedRestore")
        result.append("\"saveManagement\": {\"supported\": true, \"hotBackup\": \(hot), \"restorePolicy\": " + quote(save["restorePolicy"] as? String ?? "hotPreferred") + ", \"stagedRestore\": \(staged)}")
    }
    return "{" + result.joined(separator: ", ") + "}"
}
let header = "// Generated from module manifests. Do not edit.\n"
func binding(_ m: [String: Any], swiftWorker: Bool = true) throws -> String {
    let f = m["frontend"] as? [String: Any] ?? [:], t = m["targetApplication"] as? [String: Any] ?? [:]
    let module = try text(f["moduleType"], "moduleType")
    return header + "import SwiftUI\nimport TrainerCore\n" + """
    extension \(module) {
        static let descriptor = GameModuleDescriptor(
            id: \(quote(try text(m["id"], "id"))),
            displayName: \(quote(try text(m["displayName"], "displayName").trimmingCharacters(in: .whitespacesAndNewlines))),
            targetProcessName: \(quote(try text(t["processName"], "processName").trimmingCharacters(in: .whitespacesAndNewlines))),
            targetBundleIdentifier: \(quote((t["bundleIdentifier"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines))),
            targetExecutablePathSuffix: \(quote((t["executablePathSuffix"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines))),
            expectedHostProtocolVersion: \(MGTBuildManifest.hostProtocolVersion),
            expectedModuleProtocolVersion: \(try number(m["protocolVersion"], "protocolVersion")),
            swiftWorker: \(swiftWorker),
            supportsSaveManagement: \(m["saveManagement"] is [String: Any])
        )
    }
    /// The App composes this game only through this binding; every other
    /// declaration of the game's Swift module stays internal to it.
    package enum \(module)Binding {
        package static var descriptor: GameModuleDescriptor { \(module).descriptor }

        @MainActor
        package static func makeContext() -> AnyTrainerGameContext {
            AnyTrainerGameContext(TrainerGameContext<\(module)>())
        }

        @MainActor @CommandsBuilder
        package static func makeManagementCommands(
            application: TrainerApplicationCoordinator,
            localization: TrainerLocalizationStore
        ) -> some Commands {
            if !application.terminationRequested && application.selectedGameID == \(module).descriptor.id,
               let context = application.context(id: \(module).descriptor.id)?.typed(as: \(module).self) {
                let groups = context.managementGroups(localization: localization)
                if !groups.isEmpty {
                    TrainerManagementCommandMenu(title: localization.localized("host.trainerMenu"), groups: groups)
                }
            }
        }
    }

    """
}
func catalog(_ manifests: [[String: Any]]) throws -> String {
    let frontends = manifests.map { $0["frontend"] as? [String: Any] ?? [:] }
    let names = try frontends.map { try text($0["moduleType"], "moduleType") + "Binding" }
    let imports = try frontends.map { "import " + (try text($0["swiftModule"], "swiftModule")) + "\n" }.joined()
    let contexts = names.map { "            \($0).makeContext()" }.joined(separator: ",\n")
    let commands = names.map { "        \($0).makeManagementCommands(application: application, localization: localization)\n" }.joined()
    return header + "import SwiftUI\nimport TrainerCore\n" + imports + """
    @MainActor
    enum TrainerGameCatalog {
        static let descriptors: [GameModuleDescriptor] = [\(names.map { $0 + ".descriptor" }.joined(separator: ", "))]
        static func makeContexts() -> [AnyTrainerGameContext] {
            [
    \(contexts)
            ]
        }
    }
    struct TrainerGameCatalogCommands: Commands {
        @ObservedObject var application: TrainerApplicationCoordinator
        @ObservedObject var localization: TrainerLocalizationStore
        var body: some Commands {
    \(commands)    }
    }

    """
}
func flagProperty(_ signature: String, _ matches: [String], total: Int, value: Bool) -> [String] {
    if matches.isEmpty || matches.count == total {
        return ["", "    \(signature) {", "        return \(matches.isEmpty ? !value : value)", "    }"]
    }
    return ["", "    \(signature) {", "        switch self {", "        case \(matches.joined(separator: ", ")): return \(value)", "        default: return \(!value)", "        }", "    }"]
}
func commands(_ url: URL, manifest: [String: Any], worker: Bool = true) throws -> (String, String) {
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
    try validateControls(rows, manifest: manifest, module: url.deletingLastPathComponent())
    let frontend = manifest["frontend"] as? [String: Any] ?? [:]
    let swiftModule = try text(frontend["swiftModule"], "frontend.swiftModule")
    guard matches(swiftModule, #"\A[A-Za-z_][A-Za-z0-9_]*\z"#) else {
        throw GenerationError("frontend.swiftModule must be a Swift module identifier.")
    }
    let enumName = try text(spec["enumName"] ?? swiftModule + "Command", "enumName")
    guard matches(enumName, #"\A[A-Za-z_][A-Za-z0-9_]*\z"#) else { throw GenerationError("Invalid command enum") }
    let timeout = try number(spec["defaultTimeoutSeconds"] ?? 6.0, "defaultTimeoutSeconds").doubleValue
    guard timeout > 0 else { throw GenerationError("Invalid default timeout") }
    var names: [String] = [], seen = Set<String>()
    for row in rows {
        let required: Set<String> = ["name", "timeoutSeconds", "requiresTrustedTarget", "requiresTargetOwnership", "supportsOfflineIntent"]
        guard Set(row.keys).isSuperset(of: required), Set(row.keys).isSubset(of: required.union(["controls"])) else { throw GenerationError("Invalid command fields") }
        let name = try text(row["name"], "name"), key = swiftCase(name)
        guard matches(name, #"\A[a-z][a-z0-9]*(?:_[a-z0-9]+)*\z"#), seen.insert(key).inserted,
              try number(row["timeoutSeconds"], "timeoutSeconds").doubleValue > 0 else { throw GenerationError("Invalid command: \(name)") }
        for flag in ["requiresTrustedTarget", "requiresTargetOwnership", "supportsOfflineIntent"] { _ = try bool(row[flag], flag) }
        if try bool(row["supportsOfflineIntent"], "supportsOfflineIntent") && !bool(row["requiresTrustedTarget"], "requiresTrustedTarget") {
            throw GenerationError("Offline intent requires trusted target")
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
    for (signature, flag, value) in [("var supportsOfflineIntent: Bool", "supportsOfflineIntent", true), ("var requiresTargetOwnership: Bool", "requiresTargetOwnership", true), ("private var baseRequiresTrustedTarget: Bool", "requiresTrustedTarget", false)] {
        let selected = try rows.enumerated().filter { try bool($0.element[flag], flag) == value }.map { "." + names[$0.offset] }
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
    return (enumName, lines.joined(separator: "\n"))
}
func sharedSources(_ root: URL) throws -> [URL] {
    let fm = FileManager.default, backend = root.appendingPathComponent("Sources/Backend")
    let files: [URL]
    if fm.fileExists(atPath: root.appendingPathComponent(".git").path) {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["git", "-C", root.path, "--literal-pathspecs", "ls-files", "-z", "--", "Sources/Backend"]
        process.standardOutput = pipe
        try process.run()
        let bytes = pipe.fileHandleForReading.readDataToEndOfFile(); process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw GenerationError("Cannot list indexed backend sources") }
        files = String(decoding: bytes, as: UTF8.self).split(separator: "\0").map { root.appendingPathComponent(String($0)) }
    } else {
        files = (fm.enumerator(at: backend, includingPropertiesForKeys: [.isDirectoryKey])?.allObjects as? [URL] ?? []).filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) != true }
    }
    let initial = ["Sources/Core/Runtime/BackendWire.swift", "Sources/Core/Runtime/TrainerTargetExecutable.swift", "Sources/Core/Save/TrainerSaveRequest.swift"].map { root.appendingPathComponent($0) }
    return try initial + files.filter { $0.pathExtension == "swift" && $0.lastPathComponent != "BackendFiles.swift" }.sorted { $0.path < $1.path }.map {
        guard $0.resolvingSymlinksInPath().standardizedFileURL == $0.standardizedFileURL else { throw GenerationError("Symlink runtime input: \($0.path)") }
        return $0
    }
}
func generate(root: URL, name: String, target: URL, games: [String], scriptedFixturePeer: Bool = false) throws -> [String: Data] {
    if scriptedFixturePeer && (name == "TrainerApp" || name == "TrainerBackendCore" || target.lastPathComponent == "worker" || !games.isEmpty) {
        throw GenerationError("A scripted fixture peer requires a single frontend target")
    }
    if name == "TrainerBackendCore" { return ["TrainerJSON.swift": try Data(contentsOf: root.appendingPathComponent("Sources/Core/Runtime/TrainerJSON.swift"))] }
    if name == "TrainerApp" {
        let m = try games.map { id in
            _ = try MGTBuildManifest.loadModule(root: root, id: id)
            return try object(root.appendingPathComponent("Modules/\(id)/module.json"))
        }
        return ["TrainerGameCatalog.generated.swift": Data(try catalog(m).utf8)]
    }
    let module = target.deletingLastPathComponent(), manifest = try object(module.appendingPathComponent("module.json"))
    if target.lastPathComponent != "worker" {
        _ = try MGTBuildManifest.loadModule(root: root, id: module.lastPathComponent)
        return ["GameBinding.generated.swift": Data(try binding(manifest, swiftWorker: !scriptedFixturePeer).utf8)]
    }
    _ = try MGTBuildManifest.publicMetadata(raw: manifest)
    let (enumName, contract) = try commands(module.appendingPathComponent("commands.json"), manifest: manifest)
    let plist = (try? Data(contentsOf: root.appendingPathComponent("Info.plist")))
        .flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any] }
    let candidate = plist?["CFBundleShortVersionString"] as? String ?? ""
    let parts = candidate.components(separatedBy: ".")
    let version = parts.count == 3 && parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isNumber) }) ? candidate : "0.0.0"
    let worker = contract + """

    typealias SelectedWorkerCommand = \(enumName)
    enum WorkerConfiguration {
        static let manifestURL = URL(fileURLWithPath: CommandLine.arguments[1])
        static let identity = BackendProtocolExpectation(
            gameID: \(quote(try text(manifest["id"], "id"))), hostProtocolVersion: \(MGTBuildManifest.hostProtocolVersion),
            moduleProtocolVersion: \(try number(manifest["protocolVersion"], "protocolVersion")))
        static let backendVersion = \(quote(version))
        static let gameJSON = \(quote(try publicMetadata(manifest)))
        static let displayName = \(quote(try text(manifest["displayName"], "displayName").trimmingCharacters(in: .whitespacesAndNewlines)))
    }

    import TrainerBackendCore
    typealias BackendFiles = TrainerBackendCore.BackendFiles
    typealias BackendStorageError = TrainerBackendCore.BackendStorageError
    typealias TrainerJSON = TrainerBackendCore.TrainerJSON
    typealias BackendDiagnostic = TrainerBackendCore.BackendDiagnostic

    """
    var result = ["WorkerBinding.swift": Data(worker.utf8)]
    for source in try sharedSources(root) {
        guard result[source.lastPathComponent] == nil else { throw GenerationError("Duplicate Swift worker filename: \(source.lastPathComponent)") }
        result[source.lastPathComponent] = try Data(contentsOf: source)
    }
    return result
}
do {
    let args = CommandLine.arguments
    if args.count >= 3, args[1] == "--command-contract" {
        do {
            let root = URL(fileURLWithPath: args[2]).resolvingSymlinksInPath()
            try NumericGate.run(root: root, arguments: Array(args.dropFirst(3)))
        } catch {
            FileHandle.standardError.write(Data("\(error)\n".utf8))
            exit(2)
        }
        exit(0)
    }
    if args.count >= 3, args[1] == "--validate-source" {
        do {
            let root = URL(fileURLWithPath: args[2]).resolvingSymlinksInPath()
            try BuildManifest.validate(Array(args.dropFirst(3)), root: root) { declaration, manifest in
                _ = try commands(declaration.deletingLastPathComponent().appendingPathComponent("commands.json"), manifest: manifest)
            }
        } catch {
            FileHandle.standardError.write(Data("\(error)\n".utf8))
            exit(2)
        }
        exit(0)
    }
    if args.count >= 4, args[1] == "--fixture-layout" {
        try FixtureLayout.run(root: URL(fileURLWithPath: args[2]), destination: args[3], ids: Array(args.dropFirst(4)))
        exit(0)
    }
    guard args.count >= 5 else { throw GenerationError("Usage: BindingGenerator root destination target-name target-path [game ... | --scripted-fixture-peer]") }
    let root = URL(fileURLWithPath: args[1]).resolvingSymlinksInPath(), output = URL(fileURLWithPath: args[2])
    let target = URL(fileURLWithPath: args[4]).resolvingSymlinksInPath()
    let sources: [String: Data]
    if args[3] == "--command-fixture" {
        let manifest = try object(target.appendingPathComponent("module.json"))
        let (name, contract) = try commands(target.appendingPathComponent("commands.json"), manifest: manifest)
        sources = ["SelectedCommand.swift": Data((contract + "\ntypealias SelectedWorkerCommand = \(name)\n").utf8)]
    } else {
        let inputs = Array(args.dropFirst(5))
        let scriptedFixturePeer = inputs == ["--scripted-fixture-peer"]
        sources = try generate(root: root, name: args[3], target: target,
                               games: scriptedFixturePeer ? [] : inputs, scriptedFixturePeer: scriptedFixturePeer)
    }
    let fm = FileManager.default
    try fm.createDirectory(at: output, withIntermediateDirectories: true)
    for previous in try fm.contentsOfDirectory(at: output, includingPropertiesForKeys: nil) where previous.pathExtension == "swift" && sources[previous.lastPathComponent] == nil { try fm.removeItem(at: previous) }
    for (filename, bytes) in sources {
        let path = output.appendingPathComponent(filename)
        if (try? Data(contentsOf: path)) != bytes { try bytes.write(to: path, options: .atomic) }
    }
} catch {
    FileHandle.standardError.write(Data("\(error)\n".utf8)); exit(1)
}
