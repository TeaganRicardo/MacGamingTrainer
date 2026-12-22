import CoreFoundation
import Foundation

private let locale = Locale(identifier: "en_US_POSIX")
private let percentMeanings: Set<String> = ["relativeScale", "cappedScale", "coefficientOverride", "absoluteProbability", "addedPoints"]

func hostNumericLines(_ control: [String: Any]) throws -> [String] {
    guard let numeric = control["numeric"] as? [String: Any], let meaning = numeric["meaning"] as? String,
          percentMeanings.contains(meaning), let bounds = control["bounds"] as? [Any] else { return [] }
    let unit = try text(numeric["unit"], "unit")
    let basis = try text(numeric["basis"], "basis")
    let scale = Decimal(unit == "factor" ? 100 : 1)
    func decimal(_ raw: Any?) throws -> Decimal {
        let n = try number(raw, "numeric display value")
        guard let value = Decimal(string: literal(n), locale: locale), !value.isNaN else {
            throw GenerationError("Numeric display value is not representable as Decimal")
        }
        return value
    }
    func render(_ decimal: Decimal) throws -> String {
        var value = decimal, integer = Decimal()
        guard !value.isNaN else { throw GenerationError("Numeric display value is not representable as Decimal") }
        let str = NSDecimalString(&value, locale)
        NSDecimalRound(&integer, &value, 0, .plain)
        if value == integer, Decimal(Int64.min) <= value, value <= Decimal(Int64.max) { return str }
        return "Decimal(string: \(quote(str)), locale: Locale(identifier: \"en_US_POSIX\"))!"
    }
    let lower = try render(decimal(bounds[0]) * scale)
    let upper = try render(decimal(bounds[1]) * scale)
    let step = try numeric["step"] is NSNull ? "" : ", step: " + render(decimal(numeric["step"]))
    let reset = try numeric["clear"] as? String == "neutral" ? ", reset: " + render(decimal(numeric["neutral"])) : ""
    let toggle = (numeric["toggleId"] as? String).map { ", toggleID: \(quote($0))" } ?? ""
    return [
        "        static let percentField = TrainerPercentField(",
        "            .\(meaning), encodedAs: .\(unit), basis: \(quote(basis)),",
        "            percent: \(lower) ... \(upper)\(step)\(reset),",
        "            binding: .init(valueID: id\(toggle)))",
    ]
}

enum NumericGate {
    private static let components: Set<String> = [
        "TrainerPercentField", "TrainerNumberField", "TrainerTimeWarpRow", "TrainerMappedSlider",
        "TrainerPercentageSettingRow", "TrainerVitalMetricCard", "TrainerAmountMetricCard",
        "TrainerCounterMetricCard", "TrainerStatMetricCard", "TrainerMultiplierMetricCard",
        "TrainerCheatMultiplierCard", "TrainerCheatMultiplierRow",
    ]
    private static let node = try! NSRegularExpression(pattern:
        #"^\((?:[a-z_]+=)?(?:unresolved_(?:decl_ref|dot|member)_expr|type_(?:un)?qualified_ident) [^\n]*?\b(?:name|field|id)="([^"]+)""#)

    private typealias Inventory = [String: [String: Int]]

    static func run(root: URL, arguments: [String]) throws {
        var scope: String?, plan: URL?, all = false, check = false, requireCoverage = false
        var positionals: [String] = []
        var args = arguments.makeIterator()
        while let arg = args.next() {
            switch arg {
            case "--check": check = true
            case "--all": all = true
            case "--scope":
                guard let value = args.next(), !value.hasPrefix("--") else { throw GenerationError("--scope requires an ID") }
                scope = value
            case "--require-portable-numeric": requireCoverage = true
            case "--portable-plan":
                guard let value = args.next(), !value.hasPrefix("--") else { throw GenerationError("--portable-plan requires a path") }
                plan = URL(fileURLWithPath: value)
            default:
                guard !arg.hasPrefix("--") else { throw GenerationError("Unknown command contract option: \(arg)") }
                positionals.append(arg)
            }
        }
        if let scope {
            guard check, !all, positionals.isEmpty, requireCoverage == (plan != nil) else {
                throw GenerationError("--scope requires --check; --require-portable-numeric also requires the selected --portable-plan.")
            }
            let paths = try plan.map { Set(try String(contentsOf: $0, encoding: .utf8).split(whereSeparator: \.isNewline).map(String.init)) }
            let declarations = try selected(root: root, scope: scope)
            for (id, path) in declarations {
                do {
                    try render(root: root, id: id, declaration: path, check: true, portable: paths)
                } catch {
                    throw GenerationError("\(id): \(error)")
                }
            }
            print("Checked command and numeric declarations: \(declarations.map(\.0).joined(separator: ", "))")
            return
        }
        guard plan == nil, !requireCoverage else { throw GenerationError("Portable coverage is a scoped check.") }
        if all || check {
            guard positionals.isEmpty else { throw GenerationError("--all/--check cannot be combined with positional arguments.") }
            let declarations = try inventory(root).filter { try object($0.1)["commandContract"] != nil }
            guard !declarations.isEmpty else { throw GenerationError("No game modules declare commandContract.") }
            for (id, path) in declarations { try render(root: root, id: id, declaration: path, check: check) }
            return
        }
        guard let id = positionals.first, positionals.count <= 2, MGTBuildManifest.matches(id, MGTBuildManifest.idPattern) else {
            throw GenerationError("Provide <game_id> [output] or --all.")
        }
        let path = root.appendingPathComponent("Modules/\(id)/module.json")
        let output = positionals.count == 2 ? URL(fileURLWithPath: positionals[1]) : nil
        try render(root: root, id: id, declaration: path, check: false, output: output)
    }

    static func selected(root: URL, scope: String) throws -> [(String, URL)] {
        var declarations: [(String, URL)] = []
        if scope == "core" || scope == "all" {
            declarations.append(("reference_fixture", root.appendingPathComponent("ContractFixtures/reference_module/module.json")))
        }
        if scope != "core" {
            let discovered = try inventory(root)
            if scope == "all" { declarations += discovered }
            else if let declaration = discovered.first(where: { $0.0 == scope }) { declarations.append(declaration) }
            else { throw GenerationError("Unknown command check scope: '\(scope)'.") }
        }
        return declarations
    }

    private static func inventory(_ root: URL) throws -> [(String, URL)] {
        let moduleRoot = root.appendingPathComponent("Modules")
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: moduleRoot.path, isDirectory: &isDir), isDir.boolValue,
              let files = FileManager.default.enumerator(atPath: moduleRoot.path) else {
            throw GenerationError("Module directory is missing: \(moduleRoot.path)")
        }
        var result: [(String, URL)] = []
        for case let file as String in files where file.split(separator: "/").last == "module.json" {
            let path = moduleRoot.appendingPathComponent(file)
            let parts = file.split(separator: "/")
            guard parts.count == 2, path.path == path.resolvingSymlinksInPath().path else {
                throw GenerationError("\(file): module manifest must live directly below Modules/<id> without symlinks.")
            }
            let id = try text(object(path)["id"], "module id")
            guard MGTBuildManifest.matches(id, MGTBuildManifest.idPattern), id == parts[0] else {
                throw GenerationError("\(file): module id must match directory '\(parts[0])'.")
            }
            result.append((id, path))
        }
        guard !result.isEmpty else { throw GenerationError("No game module manifests found.") }
        return result.sorted { $0.0 < $1.0 }
    }

    private static func render(root: URL, id: String, declaration: URL, check: Bool, output: URL? = nil, portable: Set<String>? = nil) throws {
        let module = declaration.deletingLastPathComponent()
        let manifest = try object(declaration)
        guard manifest["id"] as? String == id, declaration.path == declaration.resolvingSymlinksInPath().path,
              let contract = manifest["commandContract"] as? [String: Any] else {
            throw GenerationError("\(declaration.path): expected manifest ID '\(id)' and commandContract.")
        }
        guard let frontend = manifest["frontend"] as? [String: Any],
              let source = frontend["sourceDirectory"] as? String, !source.hasPrefix("/") else {
            throw GenerationError("frontend.sourceDirectory must be a relative path.")
        }
        let folder = module.appendingPathComponent(source).resolvingSymlinksInPath()
        var isDir: ObjCBool = false
        guard MGTBuildManifest.within(folder, module), FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDir), isDir.boolValue else {
            throw GenerationError("frontend.sourceDirectory must exist inside the module.")
        }
        let metadata = module.appendingPathComponent("commands.json")
        let (enumName, rendered) = try commands(metadata, manifest: manifest, worker: false)
        let generated = output ?? folder.appendingPathComponent("Generated/\(enumName).generated.swift")
        if check {
            let actual = try? Data(contentsOf: generated)
            guard Data(rendered.utf8) == actual else {
                let want = rendered.split(separator: "\n", omittingEmptySubsequences: false)
                let got = actual.flatMap { String(data: $0, encoding: .utf8) }?
                    .split(separator: "\n", omittingEmptySubsequences: false) ?? []
                for i in 0..<max(want.count, got.count) {
                    let expected = i < want.count ? String(want[i]) : "<end of file>"
                    let observed = i < got.count ? String(got[i]) : "<end of file>"
                    if !expected.utf8.elementsEqual(observed.utf8) {
                        throw GenerationError("\(relative(generated, to: root)):\(i + 1): generated binding mismatch; expected \(String(reflecting: expected)), got \(String(reflecting: observed)).")
                    }
                }
                throw GenerationError("\(relative(generated, to: root)): generated binding mismatch.")
            }
        } else {
            try FileManager.default.createDirectory(at: generated.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(rendered.utf8).write(to: generated, options: .atomic)
        }
        if let portable {
            let isCore = relative(declaration, to: root) == "ContractFixtures/reference_module/module.json"
            try checkCoverage(root: root, scope: isCore ? "core" : id, contract: contract, metadata: metadata,
                              generated: generated, portable: portable)
        }
    }

    private static func checkCoverage(root: URL, scope: String, contract: [String: Any], metadata: URL,
                                      generated: URL, portable: Set<String>) throws {
        let actual: Inventory
        if let filename = contract["portableNumericTest"] as? String {
            let parent = scope == "core" ? "tests" : "Modules/\(scope)/tests"
            let test = parent + "/" + filename
            let files = try tracked(root: root, path: test)
            guard files.contains(test) else {
                throw GenerationError("\(test): expected a tracked portable numeric test in \(scope), got no tracked entry point.")
            }
            guard portable.contains(test) else {
                throw GenerationError("\(test): expected a portable numeric test, got platform 'macos' (excluded from the Linux plan).")
            }
            actual = try sourceInventory(root: root, generated: generated)
        } else {
            let rows = try MGTMetadataJSON.decode(Data(contentsOf: metadata)) as? [[String: Any]] ?? []
            let ids = rows.flatMap { $0["controls"] as? [[String: Any]] ?? [] }
                .filter { $0["kind"] as? String == "value" }.compactMap { $0["id"] as? String }
            if !ids.isEmpty {
                throw GenerationError("\(ids.joined(separator: ", ")): expected commandContract.portableNumericTest, got no portable numeric fixture.")
            }
            actual = try sourceInventory(root: root, generated: generated)
            if let path = actual.keys.sorted().first, let kind = actual[path]?.keys.sorted().first {
                let frontend = generated.deletingLastPathComponent().deletingLastPathComponent()
                let filename = relative(frontend.appendingPathComponent(path), to: root)
                throw GenerationError("\(filename): \(kind): expected commandContract.portableNumericTest for a custom numeric editor, got none.")
            }
            guard contract["portableNumericTest"] is NSNull else {
                throw GenerationError("numeric scope: expected commandContract.portableNumericTest, got no declaration; use an explicit null only for a module without editable numeric controls.")
            }
        }

        let key = "sharedNumericEditorInventory"
        let raw = contract[key, default: [:]]
        guard let table = raw as? [String: [String: Any]] else {
            throw GenerationError("commandContract.\(key): expected a map of frontend files to shared references.")
        }
        var expected: Inventory = [:]
        for (path, values) in table {
            guard !values.isEmpty else { throw GenerationError("\(path): expected positive counts of known shared numeric references.") }
            for (kind, value) in values {
                guard components.contains(kind), let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
                      !floating(n), n.intValue > 0, n.compare(NSNumber(value: Int.max)) != .orderedDescending else {
                    throw GenerationError("\(path): expected positive counts of known shared numeric references.")
                }
                expected[path, default: [:]][kind] = n.intValue
            }
        }
        for path in Set(expected.keys).union(actual.keys).sorted() {
            let want = expected[path] ?? [:], got = actual[path] ?? [:]
            for kind in Set(want.keys).union(got.keys).sorted() where want[kind, default: 0] != got[kind, default: 0] {
                throw GenerationError("\(path): \(kind): shared numeric editor inventory expected \(want[kind, default: 0]), got \(got[kind, default: 0]). Update commandContract.\(key) and the independent field coverage in the scoped fixture.")
            }
        }
    }

    private static func process(root: URL, args: [String]) throws -> (String, Int32) {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = args
        process.currentDirectoryURL = root
        process.standardOutput = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (String(decoding: data, as: UTF8.self), process.terminationStatus)
    }

    private static func tracked(root: URL, path: String) throws -> [String] {
        let (out, status) = try process(root: root, args: ["git", "--literal-pathspecs", "ls-files", "-z", "--", path])
        guard status == 0 else { throw GenerationError("Cannot enumerate tracked Swift sources: \(path)") }
        return out.split(separator: "\0").map(String.init)
    }

    private static func relative(_ path: URL, to root: URL) -> String {
        let prefix = root.path + "/"
        return path.path.hasPrefix(prefix) ? String(path.path.dropFirst(prefix.count)) : path.path
    }

    private static func sourceInventory(root: URL, generated: URL) throws -> Inventory {
        let frontend = generated.deletingLastPathComponent().deletingLastPathComponent()
        var inventory: Inventory = [:]
        for name in try tracked(root: root, path: relative(frontend, to: root)) {
            let file = root.appendingPathComponent(name)
            guard file.path != generated.path, file.pathExtension == "swift",
                  FileManager.default.fileExists(atPath: file.path) else { continue }
            let source = try String(contentsOf: file, encoding: .utf8)
            guard components.contains(where: source.contains) else { continue }
            let (parse, status) = try process(root: root, args: ["swiftc", "-frontend", "-dump-parse", file.path])
            guard status == 0 else { throw GenerationError("\(name): cannot parse numeric editor uses.") }
            var counts: [String: Int] = [:]
            var processed: Int?
            for line in parse.split(separator: "\n", omittingEmptySubsequences: false) {
                let stripped = String(line.drop(while: \.isWhitespace)), indent = line.count - stripped.count
                if let processed, indent > processed { continue }
                processed = nil
                if stripped.hasPrefix("(processed_init=") { processed = indent; continue }
                if let match = node.firstMatch(in: stripped, range: NSRange(stripped.startIndex..., in: stripped)),
                   let range = Range(match.range(at: 1), in: stripped) {
                    let kind = String(stripped[range])
                    if components.contains(kind) { counts[kind, default: 0] += 1 }
                }
            }
            if !counts.isEmpty { inventory[relative(file, to: frontend)] = counts }
        }
        return inventory
    }
}
