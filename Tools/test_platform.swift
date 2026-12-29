import Foundation

private struct DiscoveryError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

private let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true).resolvingSymlinksInPath()
private let files = FileManager.default
private let usage = "usage: test_platform.sh <linux|macos> [--scope SCOPE] [--native-numeric-coverage]"

// A Pack ID cannot start with @. Top-level suites with these prefixes
// have an independent owner, even if a future Pack is called "tool".
private let shared = ["@native", "@sdk", "@tool"]
private func ownerGlob(_ scope: String) -> String { "tests/test_\(scope.dropFirst())_*.py" }

private struct Options {
    let platform: String
    var scope = ProcessInfo.processInfo.environment["MGT_CI_SCOPE"].flatMap { $0.isEmpty ? nil : $0 } ?? "all"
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
            case "--native-numeric-coverage": coverage = true
            default: throw DiscoveryError("unknown option \(option)")
            }
        }
        if coverage && platform != "macos" {
            throw DiscoveryError("--native-numeric-coverage requires a macOS scope")
        }
        if scope != "all", scope != "core", !shared.contains(scope) {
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
    case "core":
        globs = [":(glob)tests/test_*.py"] + shared.map { ":(exclude,glob)" + ownerGlob($0) }
    case let owner where shared.contains(owner): globs = [":(glob)" + ownerGlob(owner)]
    default: globs = [":(glob)Modules/\(scope)/tests/test_*.py"]
    }
    return try trackedPaths(globs).map(Entrypoint.init)
}

private func trackedPaths(_ globs: [String]) throws -> [String] {
    let git = Process(), output = Pipe()
    git.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    git.arguments = ["git", "ls-files", "-z", "--"] + globs
    git.currentDirectoryURL = root
    git.standardOutput = output
    let done = DispatchSemaphore(value: 0)
    git.terminationHandler = { _ in done.signal() }
    try git.run()
    let data = output.fileHandleForReading.readDataToEndOfFile()
    done.wait()
    guard git.terminationStatus == 0, let paths = String(data: data, encoding: .utf8) else {
        throw DiscoveryError("cannot read tracked test paths")
    }
    return paths.split(separator: "\0").map(String.init)
}

/// Declared packs prove their native controls in the existing verified-pack
/// candidate job. This is a coverage registration, not another test entry.
private func packParityRequirement(_ scope: String) throws -> String? {
    guard scope != "core" else { return nil }
    struct Module: Decodable {
        struct Frontend: Decodable {}
        struct Capabilities: Decodable { let workbench: String? }
        let frontend: Frontend?
        let hostCapabilities: Capabilities?
    }
    let manifest = try JSONDecoder().decode(Module.self,
        from: Data(contentsOf: root.appendingPathComponent("Modules/\(scope)/module.json")))
    guard manifest.frontend == nil, manifest.hostCapabilities?.workbench != nil else { return nil }
    let owners = try trackedPaths([":(glob)Modules/\(scope)/tests/pack_parity/*PackParity.swift"])
    let driver = "tests/stage5_pack_parity.py"
    let shared = [driver, "tests/fixtures/swift/pack_parity/MountedPackParity.swift"]
    guard owners.count == 1, try trackedPaths(shared).count == shared.count,
          (owners + shared).allSatisfy({
              (try? root.appendingPathComponent($0).resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]))
                  .map { $0.isRegularFile == true && $0.isSymbolicLink != true } == true
          }) else {
        throw DiscoveryError("\(scope): no unique tracked native Pack parity owner and mounted driver")
    }
    return [driver, "native.stage5_pack_parity.\(scope)", "stage5_pack_parity_scope_ok_\(scope)"].joined(separator: "\t")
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

private func macOSWeights(scopes: [String]) throws -> String {
    let data = try Data(contentsOf: root.appendingPathComponent("Tools/test_platform_weights.json"))
    let weights = try JSONDecoder().decode([String: Int].self, from: data)
    var totals: [String: Int] = [:]
    for scope in scopes {
        let options = try Options(["macos", "--scope", scope])
        let paths = try tracked(options.scope).filter { $0.platform != "linux" }
        if !paths.isEmpty { totals[scope] = weights[scope] ?? paths.reduce(0) { $0 + (weights[$1.path] ?? 5) } }
    }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    return String(decoding: try encoder.encode(totals), as: UTF8.self)
}

private func run(_ options: Options) throws -> [String] {
    if options.coverage {
        if shared.contains(options.scope) { return [] }
        return try (options.scope == "all" ? moduleScopes() : [options.scope]).flatMap { scope in
            var requirements = try tracked(scope).compactMap { test -> String? in
                guard test.platform != "linux", let native = test.native else { return nil }
                return [test.path, native.journey, native.completion].joined(separator: "\t")
            }
            if let pack = try packParityRequirement(scope) { requirements.append(pack) }
            guard !requirements.isEmpty else {
                throw DiscoveryError("\(scope): no tracked macOS test declares required numeric coverage; register a native fixture journey and completion marker")
            }
            return requirements
        }
    }
    return try tracked(options.scope).filter { [options.platform, "both"].contains($0.platform) }.map(\.path)
}

let arguments = Array(CommandLine.arguments.dropFirst(2))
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
