import Foundation

private struct DiscoveryError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

private let root = URL(fileURLWithPath: #filePath).resolvingSymlinksInPath().deletingLastPathComponent().deletingLastPathComponent()
private let files = FileManager.default
private let usage = "usage: test_platform.sh <linux|macos> [--scope SCOPE] [--exclude PATH] [--shard K/N] [--only FILE] [--native-numeric-coverage]"

private struct Options {
    let platform: String
    var scope = ProcessInfo.processInfo.environment["MGT_CI_SCOPE"].flatMap { $0.isEmpty ? nil : $0 } ?? "all"
    var exclusions = Set<String>()
    var shard: (Int, Int)?
    var only: String?
    var coverage = false

    init(_ arguments: [String]) throws {
        guard let platform = arguments.first, ["linux", "macos"].contains(platform) else {
            throw DiscoveryError(usage)
        }
        self.platform = platform
        var tail = arguments.dropFirst().makeIterator()
        func value(_ option: String) throws -> String {
            guard let next = tail.next(), !next.hasPrefix("--") else { throw DiscoveryError("\(option) needs a value") }
            return next
        }
        while let option = tail.next() {
            switch option {
            case "--scope": scope = try value(option)
            case "--exclude": exclusions.insert(try value(option))
            case "--only": only = try value(option)
            case "--native-numeric-coverage": coverage = true
            case "--shard":
                let request = try value(option)
                let parts = request.split(separator: "/", omittingEmptySubsequences: false)
                guard parts.count == 2, parts.allSatisfy({ $0.range(of: #"\A[1-9][0-9]*\z"#, options: .regularExpression) != nil }),
                      let part = Int(parts[0]), let total = Int(parts[1]), part <= total else {
                    throw DiscoveryError("expected K/N with 1 <= K <= N")
                }
                shard = (part, total)
            default: throw DiscoveryError("unknown option \(option)")
            }
        }
        if coverage && (platform != "macos" || !exclusions.isEmpty || shard != nil || only != nil) {
            throw DiscoveryError("--native-numeric-coverage requires an unfiltered macOS scope")
        }
        if scope != "all", scope != "core" {
            guard scope.range(of: #"\A[A-Za-z0-9_-]+\z"#, options: .regularExpression) != nil,
                  (try? root.appendingPathComponent("Modules/\(scope)/module.json")
                    .resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
                throw DiscoveryError("Unknown test scope: \(scope)")
            }
        }
    }
}

private struct Entrypoint {
    let path: String
    let platform: String
    let native: (journey: String, completion: String)?

    init(_ path: String) throws {
        self.path = path
        let source = try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
        let lines = source.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        let index = (lines.first?.hasPrefix("#!") == true) ? 1 : 0
        if lines.indices.contains(index), lines[index].hasPrefix("# mgt-test:") {
            let fields = lines[index].dropFirst("# mgt-test:".count).split(whereSeparator: \.isWhitespace)
            guard [1, 3].contains(fields.count), ["macos", "both"].contains(fields[0]),
                  fields.dropFirst().allSatisfy({ $0.range(of: #"\A[A-Za-z0-9_.-]+\z"#, options: .regularExpression) != nil }) else {
                throw DiscoveryError("\(path): expected # mgt-test: macos|both [journey completion_marker]")
            }
            platform = String(fields[0])
            native = fields.count == 3 ? (String(fields[1]), String(fields[2])) : nil
        } else {
            platform = "linux"
            native = nil
        }
    }
}

private func tracked(_ scope: String) throws -> [Entrypoint] {
    let globs: [String]
    switch scope {
    case "all": globs = [":(glob)tests/test_*.py", ":(glob)Modules/*/tests/test_*.py"]
    case "core": globs = [":(glob)tests/test_*.py"]
    default: globs = [":(glob)Modules/\(scope)/tests/test_*.py"]
    }
    let git = Process(), output = Pipe()
    git.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    git.arguments = ["git", "ls-files", "-z", "--"] + globs
    git.currentDirectoryURL = root
    git.standardOutput = output
    try git.run()
    let data = output.fileHandleForReading.readDataToEndOfFile()
    git.waitUntilExit()
    guard git.terminationStatus == 0, let paths = String(data: data, encoding: .utf8) else {
        throw DiscoveryError("cannot read tracked test paths")
    }
    return try paths.split(separator: "\0").map { try Entrypoint(String($0)) }
}

private func moduleScopes() throws -> [String] {
    let modules = root.appendingPathComponent("Modules", isDirectory: true)
    let manifestPaths = files.enumerator(at: modules, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey])
    struct Module: Decodable { let id: String }
    var ids: [String] = []
    for case let path as URL in manifestPaths?.allObjects ?? [] where path.lastPathComponent == "module.json" {
        let directory = path.deletingLastPathComponent()
        let mode = try path.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard mode.isRegularFile == true, mode.isSymbolicLink != true, directory.deletingLastPathComponent().path == modules.path else {
            throw DiscoveryError("\(path.path): expected an ordinary module manifest directly below Modules/<id>")
        }
        let manifest = try JSONDecoder().decode(Module.self, from: Data(contentsOf: path))
        guard manifest.id == directory.lastPathComponent,
              manifest.id.range(of: #"\A[a-z][a-z0-9_]{0,63}\z"#, options: .regularExpression) != nil else {
            throw DiscoveryError("\(path.path): module id must match its lowercase source directory")
        }
        ids.append(manifest.id)
    }
    guard !ids.isEmpty else { throw DiscoveryError("no game module manifests found") }
    return ["core"] + ids.sorted()
}

private func hostedWeights() throws -> [String: Int] {
    let data = try Data(contentsOf: root.appendingPathComponent("Tools/test_platform_weights.json"))
    return try JSONDecoder().decode([String: Int].self, from: data)
}

private func macOSWeights(scopes: [String]) throws -> String {
    let weights = try hostedWeights()
    var totals: [String: Int] = [:]
    for scope in scopes {
        let options = try Options(["macos", "--scope", scope])
        let paths = try tracked(options.scope).filter { $0.platform != "linux" }
        if !paths.isEmpty { totals[scope] = paths.reduce(0) { $0 + (weights[$1.path] ?? 5) } }
    }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    return String(decoding: try encoder.encode(totals), as: UTF8.self)
}

private func run(_ options: Options) throws -> [String] {
    if options.coverage {
        return try (options.scope == "all" ? moduleScopes() : [options.scope]).flatMap { scope in
            let requirements = try tracked(scope).compactMap { test -> String? in
                guard test.platform != "linux", let native = test.native else { return nil }
                return [test.path, native.journey, native.completion].joined(separator: "\t")
            }
            guard !requirements.isEmpty else {
                throw DiscoveryError("\(scope): no tracked macOS test declares required numeric coverage; register a native fixture journey and completion marker")
            }
            return requirements
        }
    }
    let only = try options.only.map { Set(try String(contentsOfFile: $0, encoding: .utf8).split(whereSeparator: \.isNewline).map(String.init)) }
    let selected = try tracked(options.scope).filter { test in
        (test.platform == options.platform || test.platform == "both") && !options.exclusions.contains(test.path)
            && (only?.contains(test.path) ?? true)
    }.map(\.path)
    guard let (part, total) = options.shard, total != 1, !selected.isEmpty, part <= selected.count else {
        return options.shard.map { $0.0 > selected.count ? [] : selected } ?? selected
    }
    let weights = try hostedWeights()
    func weight(_ path: String) -> Int { weights[path] ?? 5 }
    var loads = Array(repeating: 0, count: min(total, selected.count)), members = Set<String>()
    for path in selected.sorted(by: { weight($0) == weight($1) ? $0 < $1 : weight($0) > weight($1) }) {
        let lightest = loads.indices.min(by: { loads[$0] < loads[$1] })!
        loads[lightest] += weight(path)
        if lightest == part - 1 { members.insert(path) }
    }
    return selected.filter { members.contains($0) }
}

let arguments = Array(CommandLine.arguments.dropFirst())
if arguments.contains("--help") || arguments.contains("-h") {
    print(usage)
    exit(0)
}
do {
    if arguments.first == "--macos-weights" {
        print(try macOSWeights(scopes: Array(arguments.dropFirst())))
    } else {
        for line in try run(Options(arguments)) { print(line) }
    }
} catch {
    FileHandle.standardError.write(Data("Test discovery failed: \(error)\n".utf8))
    exit(2)
}
