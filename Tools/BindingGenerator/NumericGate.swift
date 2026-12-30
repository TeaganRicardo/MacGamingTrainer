import Foundation

enum NumericGate {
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
                    try render(root: root, id: id, declaration: path, portable: paths)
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
            for (id, path) in declarations { try render(root: root, id: id, declaration: path) }
            return
        }
        guard let id = positionals.first, positionals.count <= 2, MGTBuildManifest.matches(id, MGTBuildManifest.idPattern) else {
            throw GenerationError("Provide <game_id> [output] or --all.")
        }
        let path = root.appendingPathComponent("Modules/\(id)/module.json")
        let output = positionals.count == 2 ? URL(fileURLWithPath: positionals[1]) : nil
        try render(root: root, id: id, declaration: path, output: output)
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

    private static func render(root: URL, id: String, declaration: URL, output: URL? = nil, portable: Set<String>? = nil) throws {
        let module = declaration.deletingLastPathComponent()
        let manifest = try object(declaration)
        guard manifest["id"] as? String == id, declaration.path == declaration.resolvingSymlinksInPath().path,
              let contract = manifest["commandContract"] as? [String: Any] else {
            throw GenerationError("\(declaration.path): expected manifest ID '\(id)' and commandContract.")
        }
        let metadata = module.appendingPathComponent("commands.json")
        guard manifest["frontend"] == nil else { throw GenerationError("Standalone Packs cannot declare a Swift frontend.") }
        guard let capabilities = try MGTBuildManifest.hostCapabilities(raw: manifest) else {
            throw GenerationError("A standalone pack requires hostCapabilities.")
        }
        let binding = try commands(metadata, manifest: manifest)
        if let output {
            try FileManager.default.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(binding.source.utf8).write(to: output, options: .atomic)
        }
        if let portable {
            let isCore = relative(declaration, to: root) == "ContractFixtures/reference_module/module.json"
            try checkCoverage(root: root, scope: isCore ? "core" : id, contract: contract, rows: binding.rows,
                              declaresWorkbench: capabilities["workbench"] != nil, portable: portable)
        }
    }

    private static func checkCoverage(root: URL, scope: String, contract: [String: Any], rows: [[String: Any]],
                                      declaresWorkbench: Bool, portable: Set<String>) throws {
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
        } else {
            let ids = rows.flatMap { $0["controls"] as? [[String: Any]] ?? [] }
                .filter { $0["kind"] as? String == "value" }.compactMap { $0["id"] as? String }
            if !ids.isEmpty {
                throw GenerationError("\(ids.joined(separator: ", ")): expected commandContract.portableNumericTest, got no portable numeric fixture.")
            }
            if declaresWorkbench {
                throw GenerationError("A declared workbench requires commandContract.portableNumericTest in its module scope.")
            }
            guard contract["portableNumericTest"] is NSNull else {
                throw GenerationError("numeric scope: expected commandContract.portableNumericTest, got no declaration; use an explicit null only for a module without editable numeric controls.")
            }
        }
    }

    private static func tracked(root: URL, path: String) throws -> [String] {
        let (out, status) = try runBindingCommand(root: root, args: ["git", "--literal-pathspecs", "ls-files", "-z", "--", path])
        guard status == 0 else { throw GenerationError("Cannot enumerate tracked Swift sources: \(path)") }
        return out.split(separator: "\0").map(String.init)
    }

    private static func relative(_ path: URL, to root: URL) -> String {
        let prefix = root.path + "/"
        return path.path.hasPrefix(prefix) ? String(path.path.dropFirst(prefix.count)) : path.path
    }
}
