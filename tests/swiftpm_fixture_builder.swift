import Foundation
#if os(Linux)
import Glibc
import MGTLinuxWorker
#else
import Darwin
import CryptoKit
#endif

// The fixture caller owns synthetic inputs and runtime watchdogs.
// This driver owns the complete private SwiftPM plan and build.
private struct GraphExecution {
    enum Source: Equatable {
        case path(String)
        case snapshot(String, Data)

        func read() throws -> (String, Data) {
            switch self {
            case .path(let path):
                let url = URL(fileURLWithPath: path)
                return (url.lastPathComponent, try Data(contentsOf: url))
            case .snapshot(let name, let bytes):
                return (name, bytes)
            }
        }
    }
    struct Target: Equatable {
        let name: String
        let dependencies: [String]
        let sources: [Source]
        let flags: [String]
        let kind: String
        let publishTo: String?
    }
    let swift: String
    let sdk: String
    let minimumMacOS: String
    let workspace: String
    let packageName: String
    let targets: [Target]
    let diagnostic: String?
    let workingDirectory: String?
    let methods: [String]?
    let testClass: String?
    let buildTestsOnly: Bool
    let testOutputDirectory: String?
}

private struct DriverError: Error { let message: String }
private struct ChildError: Error { let status: Int32; let output: Data }
private struct MissingCase: Error { let testClass: String; let method: String }
private let fm = FileManager.default

private func checkPOSIX(_ code: Int32, _ operation: String) throws {
    if code != 0 { throw DriverError(message: "\(operation): \(String(cString: strerror(code)))") }
}

private func withDirectory<Result>(_ cwd: String?, _ body: () throws -> Result) throws -> Result {
    guard let cwd else { return try body() }
    let previous = open(".", O_RDONLY | O_CLOEXEC)
    guard previous >= 0 else { throw DriverError(message: "Cannot save fixture working directory") }
    defer { close(previous) }
    if chdir(cwd) != 0 { try checkPOSIX(errno, "chdir \(cwd)") }
    defer { _ = fchdir(previous) }
    return try body()
}

@discardableResult
private func run(_ executable: URL, _ arguments: [String], cwd: String? = nil, capture: Bool = false, combine: Bool = false) throws -> Data {
    // Foundation Process creates a separate process group. Inherit the original
    // group instead so CI timeout/cancellation still reaches the compiler tree.
    #if os(Linux)
    var actions = posix_spawn_file_actions_t()
    #else
    var actions: posix_spawn_file_actions_t? = nil
    #endif
    try checkPOSIX(posix_spawn_file_actions_init(&actions), "spawn file actions")
    defer { posix_spawn_file_actions_destroy(&actions) }
    var descriptors: [Int32] = [-1, -1]
    if capture, pipe(&descriptors) != 0 { try checkPOSIX(errno, "pipe") }
    defer { for descriptor in descriptors where descriptor >= 0 { close(descriptor) } }
    if capture {
        try checkPOSIX(posix_spawn_file_actions_adddup2(&actions, descriptors[1], STDOUT_FILENO), "capture fixture stdout")
        if combine { try checkPOSIX(posix_spawn_file_actions_adddup2(&actions, descriptors[1], STDERR_FILENO), "capture fixture stderr") }
        for descriptor in descriptors {
            try checkPOSIX(posix_spawn_file_actions_addclose(&actions, descriptor), "close child pipe")
        }
    }
    var argv = ([executable.path] + arguments).map { strdup($0) }
    defer { for pointer in argv { free(pointer) } }
    guard argv.allSatisfy({ $0 != nil }) else { throw DriverError(message: "Cannot allocate fixture process arguments") }
    argv.append(nil)
    // Swift's Darwin module does not expose _NSGetEnviron on every SDK.
    // Build the POSIX environment vector from the inherited fixture environment.
    var envp = ProcessInfo.processInfo.environment.map { strdup("\($0.key)=\($0.value)") }
    defer { for pointer in envp { free(pointer) } }
    guard envp.allSatisfy({ $0 != nil }) else { throw DriverError(message: "Cannot allocate fixture process environment") }
    envp.append(nil)
    var pid: pid_t = 0
    try withDirectory(cwd) {
        try checkPOSIX(posix_spawn(&pid, executable.path, &actions, nil, &argv, &envp), executable.path)
    }
    var bytes = Data()
    if capture {
        close(descriptors[1]); descriptors[1] = -1
        bytes = FileHandle(fileDescriptor: descriptors[0], closeOnDealloc: false).readDataToEndOfFile()
    }
    var status: Int32 = 0
    while waitpid(pid, &status, 0) < 0 {
        if errno != EINTR { try checkPOSIX(errno, "wait for \(executable.path)") }
    }
    let signal = status & 0x7f
    let code = signal == 0 ? (status >> 8) & 0xff : 128 + signal
    if code != 0 { throw ChildError(status: code, output: bytes) }
    return bytes
}

private func literal(_ value: String) -> String {
    let escaped = value.replacingOccurrences(of: "\\", with: "\\\\")
        .replacingOccurrences(of: "\"", with: "\\\"")
        .replacingOccurrences(of: "\n", with: "\\n").replacingOccurrences(of: "\r", with: "\\r")
        .replacingOccurrences(of: "\t", with: "\\t")
    return "\"\(escaped)\""
}

private func literals(_ values: [String]) -> String { "[" + values.map(literal).joined(separator: ", ") + "]" }

private func write(_ bytes: Data, to path: URL) throws {
    // Do not invalidate SwiftPM's incremental inputs for byte-identical files.
    if (try? Data(contentsOf: path)) != bytes { try bytes.write(to: path) }
}

private func stage(_ target: GraphExecution.Target, package: URL) throws -> [String] {
    let folder = package.appendingPathComponent(target.name, isDirectory: true)
    try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    let imports = target.kind == "target" ? [] : target.dependencies
    let prelude = Data(imports.map { "@testable import \($0)\n" }.joined().utf8)
    var order: [String] = [], names = Set<String>()
    for source in target.sources {
        let (basename, content) = try source.read()
        var name = basename, count = 0
        while !names.insert(name).inserted { count += 1; name = "\(count)_\(basename)" }
        order.append(name)
        try write(prelude + content, to: folder.appendingPathComponent(name))
    }
    for old in try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        where old.pathExtension == "swift" && !names.contains(old.lastPathComponent) {
        try fm.removeItem(at: old)
    }
    return order
}

private func splitFlags(_ rawFlags: [String]) throws -> (swift: [String], link: [String]) {
    var swift: [String] = [], link: [String] = []
    var flags = rawFlags.makeIterator()
    while let flag = flags.next() {
        if flag == "-Xlinker" {
            guard let next = flags.next() else { throw DriverError(message: "Missing fixture linker argument") }
            link.append(next)
        } else { swift.append(flag) }
    }
    return (swift, link)
}

private func testHostFlags(_ rawFlags: [String]) throws -> [String] {
    var result: [String] = []
    var flags = rawFlags.makeIterator()
    while let flag = flags.next() {
        switch flag {
        case "-I", "-F", "-L":
            guard let next = flags.next() else { throw DriverError(message: "Missing fixture search path argument for \(flag)") }
            result.append(contentsOf: ["-Xswiftc", flag, "-Xswiftc", next])
        case "-Xlinker":
            guard let next = flags.next() else { throw DriverError(message: "Missing fixture linker argument") }
            result.append(contentsOf: ["-Xlinker", next])
        default:
            if flag.hasPrefix("-I") || flag.hasPrefix("-F") || flag.hasPrefix("-L") || flag.hasPrefix("-l") {
                result.append(contentsOf: ["-Xswiftc", flag])
            }
        }
    }
    return result
}

private func declaration(_ target: GraphExecution.Target, files: [String]) throws -> String {
    let name = literal(target.name)
    let common = ".\(target.kind)(name: \(name), dependencies: \(literals(target.dependencies)), path: \(name), sources: \(literals(files))"
    if target.kind == "testTarget" {
        // Test target flags are passed on the swift test / swift build --build-tests
        // CLI so Linux's synthesized *PackageDiscoveredTests target and test
        // binary linker receive the same module search paths and linker flags.
        return common + ")"
    }
    let (swift, link) = try splitFlags(target.flags)
    let linker = link.isEmpty ? "" : ", linkerSettings: [.unsafeFlags(\(literals(link)))]"
    return common + ", swiftSettings: [.unsafeFlags(\(literals(swift)))]\(linker))"
}

private func build(_ request: GraphExecution) throws {
    let root = URL(fileURLWithPath: request.workspace, isDirectory: true)
    let package = root.appendingPathComponent(request.packageName, isDirectory: true)
    try fm.createDirectory(at: package, withIntermediateDirectories: true)
    let swift = URL(fileURLWithPath: request.swift)
    let swiftc = swift.deletingLastPathComponent().appendingPathComponent("swiftc")
    let sdk = request.sdk.isEmpty ? [] : ["--sdk", request.sdk]
    let declarations = try request.targets.map { try declaration($0, files: stage($0, package: package)) }
    let executable = request.targets.filter { $0.kind == "executableTarget" }
    let products = executable.map { ".executable(name: \(literal($0.name)), targets: \(literals([$0.name])))" }
    let productList = request.methods == nil && !request.buildTestsOnly ? "products: [\(products.joined(separator: ", "))], " : ""
    let mac = request.sdk.isEmpty ? "" : "platforms: [.macOS(\(literal(request.minimumMacOS)))], "
    let manifest = "// swift-tools-version: 6.1\nimport PackageDescription\n"
        + "let package = Package(name: \(literal(request.packageName)), \(mac)\(productList)"
        + "targets: [\(declarations.joined(separator: ", "))], swiftLanguageModes: [.v5])\n"
    try write(Data(manifest.utf8), to: package.appendingPathComponent("Package.swift"))
    let base = ["--build-system", "native", "--package-path", package.path,
                "--scratch-path", root.appendingPathComponent("build").path]
    let testFlags = try request.targets
        .filter { $0.kind == "testTarget" }
        .flatMap { try testHostFlags($0.flags) }
    if request.buildTestsOnly {
        let command = ["build"] + base + ["--manifest-cache", "local", "--build-tests"] + testFlags + sdk
        try run(swift, command, cwd: request.workingDirectory)
        let bin = try run(swift, ["build"] + base + ["--manifest-cache", "local", "--show-bin-path"] + sdk, cwd: request.workingDirectory, capture: true)
        let binaries = URL(fileURLWithPath: String(decoding: bin, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines), isDirectory: true)
        let aggregate = binaries.appendingPathComponent("\(request.packageName)PackageTests.xctest")
        let targetBundle = binaries.appendingPathComponent("OfflineFixtureTests.xctest")
        #if os(macOS)
        let candidates = [targetBundle, aggregate].filter {
            var isDir: ObjCBool = false
            return fm.fileExists(atPath: $0.path, isDirectory: &isDir) && isDir.boolValue
        }
        guard candidates.count == 1 else {
            throw DriverError(message: "Expected one XCTest bundle in \(binaries.path), found \(candidates.count)")
        }
        let artifact = candidates[0]
        #else
        guard fm.fileExists(atPath: aggregate.path) else {
            throw DriverError(message: "XCTest executable was not built: \(aggregate.path)")
        }
        let artifact = aggregate
        #endif
        guard let output = request.testOutputDirectory else {
            throw DriverError(message: "Specify the caller-owned XCTest artifact directory")
        }
        let directory = URL(fileURLWithPath: output, isDirectory: true)
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let destination = directory.appendingPathComponent(artifact.lastPathComponent)
        // Publish while the workspace and its lease still exist. The caller
        // runs the artifact after the driver returns, including with no cache.
        try fm.copyItem(at: artifact, to: destination)
        FileHandle.standardOutput.write(Data((destination.path + "\n").utf8))
        return
    }
    if let methods = request.methods {
        let testClass = request.testClass ?? "FixtureContracts"
        let escapedClass = NSRegularExpression.escapedPattern(for: testClass)
        let filter = methods.isEmpty ? "(?:^|\\.)\(escapedClass)/.+$"
            : "\(escapedClass)/(" + methods.map(NSRegularExpression.escapedPattern(for:)).joined(separator: "|") + ")$"
        let command = ["test"] + base + ["--manifest-cache", "none", "--filter", filter] + testFlags + sdk
        let result = try run(swift, command, cwd: request.workingDirectory, capture: true, combine: true)
        FileHandle.standardOutput.write(result)
        let transcript = String(decoding: result, as: UTF8.self)
        if methods.isEmpty {
            let pattern = #"Test Case '[^'\n]*\b"# + escapedClass + #"[. ]test[^\s'\]]+\]?' passed"#
            guard transcript.range(of: pattern, options: .regularExpression) != nil else {
                throw MissingCase(testClass: testClass, method: "<any test>")
            }
        } else {
            for method in methods {
                let pattern = #"Test Case '[^'\n]*\b"# + NSRegularExpression.escapedPattern(for: method) + #"\]?' passed"#
                guard transcript.range(of: pattern, options: .regularExpression) != nil else {
                    throw MissingCase(testClass: testClass, method: method)
                }
            }
        }
        return
    }
    let command = ["build"] + base + ["--manifest-cache", "local", "--configuration", "debug", "--disable-index-store"] + sdk
    let select = executable.count == 1 ? ["--product", executable[0].name] : []
    try run(swift, command + select, cwd: request.workingDirectory)
    let bin = try run(swift, command + select + ["--show-bin-path"], cwd: request.workingDirectory, capture: true)
    let built = URL(fileURLWithPath: String(decoding: bin, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
    if let diagnostic = request.diagnostic {
        let sdkVerify = sdk.isEmpty ? [] : ["-sdk", request.sdk]
        let verifier = ["-Xfrontend", "-verify"] + (sdk.isEmpty ? [] : ["-Xfrontend", "-verify-ignore-unrelated"])
        #if arch(arm64)
        let architecture = "arm64"
        #else
        let architecture = "x86_64"
        #endif
        let target = sdk.isEmpty ? [] : ["-target", "\(architecture)-apple-macosx\(request.minimumMacOS)"]
        try run(swiftc, sdkVerify + target + ["-package-name", package.lastPathComponent.lowercased(), "-typecheck"]
                + verifier + ["-I", built.appendingPathComponent("Modules").path, diagnostic], cwd: request.workingDirectory)
    }
    for target in executable {
        guard let output = target.publishTo else { throw DriverError(message: "Missing fixture output \(target.name)") }
        try run(URL(fileURLWithPath: "/bin/cp"), ["-p", built.appendingPathComponent(target.name).path, output])
    }
}

private struct Recipe: Decodable {
    struct Module: Decodable {
        let name: String
        let dependencies: [String]
        let sources: [String]
        let isPrivate: Bool
    }
    struct Executable: Decodable {
        let output: String
        let sources: [String]
        let modules: [Module]
        let flags: [String]
    }
    let kind: String
    let profile: String
    let swift: String
    let sdk: String
    let developerDirectory: String
    let platform: String
    let minimumMacOS: String
    let packageName: String
    let cache: String
    let cacheEnabled: Bool
    let forcePrivate: Bool
    let workingDirectory: String?
    let diagnostic: String?
    let output: String?
    let modules: [Module]
    let sources: [String]
    let flags: [String]
    let supportFlags: [String]?
    let methods: [String]
    let testClass: String?
    let executables: [Executable]
}

private struct Graph {
    let key: String
    let isPrivate: Bool
    let targets: [GraphExecution.Target]
    let testMethods: [String]?
    let testClass: String?
    let buildTestsOnly: Bool
}

private func jsonLiteral(_ value: String) -> String {
    // Keep existing fixture workspace and runner names, including non-ASCII
    // path and profile values encoded by the previous planner.
    var quoted = "\""
    for scalar in value.unicodeScalars {
        switch scalar.value {
        case 8: quoted += "\\b"
        case 9: quoted += "\\t"
        case 10: quoted += "\\n"
        case 12: quoted += "\\f"
        case 13: quoted += "\\r"
        case 34: quoted += "\\\""
        case 92: quoted += "\\\\"
        case 32..<127: quoted.unicodeScalars.append(scalar)
        case 0...0xffff: quoted += String(format: "\\u%04x", scalar.value)
        default:
            let value = scalar.value - 0x10000
            quoted += String(format: "\\u%04x\\u%04x", 0xd800 + (value >> 10), 0xdc00 + (value & 0x3ff))
        }
    }
    return quoted + "\""
}

private func identityJSON(_ value: Any) -> String {
    if let list = value as? [Any] { return "[" + list.map(identityJSON).joined(separator: ", ") + "]" }
    if let text = value as? String { return jsonLiteral(text) }
    if let number = value as? Int { return String(number) }
    preconditionFailure("Fixture identities contain only ordered arrays, strings and integers")
}

private func digest(_ data: Data) throws -> String {
    #if os(Linux)
    var bytes = [UInt8](repeating: 0, count: 32)
    var length: UInt32 = 0
    let status = data.withUnsafeBytes {
        EVP_Digest($0.baseAddress, $0.count, &bytes, &length, EVP_sha256(), nil)
    }
    guard status == 1, length == 32 else { throw DriverError(message: "Cannot digest fixture inputs") }
    #else
    let bytes = SHA256.hash(data: data)
    #endif
    return bytes.map { String(format: "%02x", $0) }.joined()
}

private func identity(_ elements: [Any], length: Int) throws -> String {
    String(try digest(Data(identityJSON(elements).utf8)).prefix(length))
}

private let wholeModule = ["-whole-module-optimization", "-num-threads", String(max(1, min(ProcessInfo.processInfo.processorCount, 8)))]
private func supportFlags(_ flags: [String]) -> [String] {
    var remaining = flags.makeIterator(), kept: [String] = []
    while let flag = remaining.next() {
        if ["-num-threads", "-package-name", "-module-name"].contains(flag) { _ = remaining.next() }
        else if !["-parse-as-library", "-whole-module-optimization", "-enable-testing"].contains(flag) { kept.append(flag) }
    }
    return ["-parse-as-library"] + wholeModule + ["-enable-testing"] + kept
}
private func runnerFlags(_ flags: [String], count: Int) -> [String] {
    flags.filter { $0 != "-whole-module-optimization" } + (count > 1 ? wholeModule : [])
}

private func pathSource(_ path: String) -> GraphExecution.Source { .path(path) }
private func frozenSources(_ paths: [String]) throws -> [GraphExecution.Source] {
    try paths.map {
        let (name, bytes) = try pathSource($0).read()
        return .snapshot(name, bytes)
    }
}
private func fingerprints(_ sources: [GraphExecution.Source]) throws -> [[String]] {
    try sources.map { let (name, content) = try $0.read(); return [name, try digest(content)] }
}

// Linux has no deployment minimum. Keep its existing graph keys unchanged;
// macOS cache identity separates every declared deployment floor.
private func deploymentKey(_ recipe: Recipe) -> [Any] {
    recipe.minimumMacOS.isEmpty ? [] : [recipe.minimumMacOS]
}

private func supportKey(_ recipe: Recipe, _ modules: [Recipe.Module], _ flags: [String]) throws -> String {
    let primary: [[Any]] = modules.prefix(1).map { module in
        [module.name, module.dependencies, module.sources.map { URL(fileURLWithPath: $0).lastPathComponent }]
    }
    return try identity([recipe.swift, recipe.developerDirectory, recipe.sdk, recipe.platform, primary,
                         flags, primary.isEmpty ? recipe.profile : ""] + deploymentKey(recipe), length: 20)
}
private func runnerName(_ profile: String, slot: Int = 0) throws -> String {
    "TrainerTestHarness" + (try identity([profile, slot], length: 16))
}

private func stagePlan(_ recipe: Recipe) throws -> Graph {
    switch recipe.kind {
    case "single":
        guard let output = recipe.output else { throw DriverError(message: "Specify the fixture executable output") }
        let flags = supportFlags(recipe.supportFlags ?? recipe.flags)
        var targets = recipe.modules.map {
            GraphExecution.Target(name: $0.name, dependencies: $0.dependencies, sources: $0.sources.map(pathSource),
                           flags: flags, kind: "target", publishTo: nil)
        }
        targets.append(GraphExecution.Target(name: try runnerName(recipe.profile), dependencies: targets.map(\.name),
                                      sources: recipe.sources.map(pathSource), flags: runnerFlags(recipe.flags, count: recipe.sources.count),
                                      kind: "executableTarget", publishTo: output))
        return Graph(key: try supportKey(recipe, recipe.modules, flags),
                     isPrivate: recipe.forcePrivate || recipe.modules.contains(where: \.isPrivate), targets: targets,
                     testMethods: nil, testClass: nil, buildTestsOnly: false)
    case "xctest", "xctest-build":
        let buildOnly = recipe.kind == "xctest-build"
        if buildOnly {
            guard recipe.output != nil else { throw DriverError(message: "Specify the caller-owned XCTest artifact directory") }
        } else {
            guard !recipe.methods.isEmpty || recipe.testClass != nil else { throw DriverError(message: "Specify the XCTest class or methods to run") }
        }
        let flags = supportFlags(recipe.flags)
        var targets = try recipe.modules.map {
            GraphExecution.Target(name: $0.name, dependencies: $0.dependencies, sources: try frozenSources($0.sources),
                           flags: flags, kind: "target", publishTo: nil)
        }
        let snapshots: [[Any]] = try targets.map { [$0.name, $0.dependencies, try fingerprints($0.sources)] }
        let sources = try frozenSources(recipe.sources)
        let testClassKey: [Any] = (recipe.testClass == nil || recipe.testClass == "FixtureContracts") ? [] : [recipe.testClass!]
        let key = try identity([recipe.swift, recipe.sdk, recipe.developerDirectory, recipe.platform, recipe.profile,
                                snapshots, try fingerprints(sources), recipe.flags] + deploymentKey(recipe) + testClassKey, length: 20)
        targets.append(GraphExecution.Target(name: "OfflineFixtureTests", dependencies: targets.map(\.name), sources: sources,
                                      flags: recipe.flags, kind: "testTarget", publishTo: nil))
        let prefix = buildOnly ? "xctest-build-" : "xctest-"
        return Graph(key: prefix + key, isPrivate: recipe.modules.contains(where: \.isPrivate), targets: targets,
                     testMethods: buildOnly ? nil : recipe.methods, testClass: recipe.testClass, buildTestsOnly: buildOnly)
    case "batch":
        guard !recipe.executables.isEmpty else { throw DriverError(message: "Specify the offline executable products to build") }
        var libraries: [GraphExecution.Target] = [], runners: [GraphExecution.Target] = [], workspaces = Set<String>(), isPrivate = false
        let names = try recipe.executables.indices.map { try runnerName(recipe.profile, slot: $0 + 1) }
        for (index, executable) in recipe.executables.enumerated() {
            let flags = supportFlags(executable.flags)
            if !executable.modules.isEmpty { workspaces.insert(try supportKey(recipe, executable.modules, flags)) }
            for module in executable.modules {
                isPrivate = isPrivate || module.isPrivate
                guard !names.contains(module.name) else { throw DriverError(message: "Fixture support name is reserved: \(module.name)") }
                let target = GraphExecution.Target(name: module.name, dependencies: module.dependencies, sources: try frozenSources(module.sources),
                                            flags: flags, kind: "target", publishTo: nil)
                if let other = libraries.first(where: { $0.name == module.name }) {
                    guard other == target else { throw DriverError(message: "Incompatible support module in fixture batch: \(module.name)") }
                } else { libraries.append(target) }
            }
            runners.append(GraphExecution.Target(name: names[index], dependencies: executable.modules.map(\.name),
                                          sources: try frozenSources(executable.sources), flags: runnerFlags(executable.flags, count: executable.sources.count),
                                          kind: "executableTarget", publishTo: executable.output))
        }
        let key: String
        if workspaces.count == 1, let shared = workspaces.first { key = shared }
        else {
            func inputs(_ targets: [GraphExecution.Target]) throws -> [[Any]] {
                try targets.map { [$0.name, $0.dependencies, try fingerprints($0.sources), $0.flags] }
            }
            key = "batch-" + (try identity([recipe.profile, recipe.swift, recipe.developerDirectory, recipe.sdk, recipe.platform,
                                            try inputs(libraries), try inputs(runners)] + deploymentKey(recipe), length: 20))
        }
        return Graph(key: key, isPrivate: isPrivate, targets: libraries + runners,
                     testMethods: nil, testClass: nil, buildTestsOnly: false)
    default: throw DriverError(message: "Unknown SwiftPM fixture recipe: \(recipe.kind)")
    }
}

private func withWorkspace(_ recipe: Recipe, graph: Graph, _ use: (URL) throws -> Void) throws {
    if graph.isPrivate || !recipe.cacheEnabled {
        var pattern = fm.temporaryDirectory.appendingPathComponent("mgt-offline-swiftpm-XXXXXX").path.utf8CString
        let directory = try pattern.withUnsafeMutableBufferPointer { ptr -> String in
            guard let result = mkdtemp(ptr.baseAddress!) else { throw DriverError(message: "Cannot create a private fixture workspace") }
            return String(cString: result)
        }
        let path = URL(fileURLWithPath: directory, isDirectory: true)
        defer { try? fm.removeItem(at: path) }
        try use(path)
        return
    }
    let root = URL(fileURLWithPath: recipe.cache, isDirectory: true).appendingPathComponent(graph.key, isDirectory: true)
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    let fd = open(root.appendingPathComponent(".stage.lock").path, O_CREAT | O_WRONLY | O_CLOEXEC, mode_t(0o666))
    guard fd >= 0 else { throw DriverError(message: "Cannot open the fixture staging lease") }
    defer { close(fd) }
    if ProcessInfo.processInfo.environment["MGT_FIXTURE_TRACE_LEASE"] == "1" {
        FileHandle.standardOutput.write(Data("fixture_waiting_for_lease \(graph.key)\n".utf8))
    }
    while flock(fd, LOCK_EX) != 0 {
        if errno != EINTR { try checkPOSIX(errno, "acquire fixture staging lease") }
    }
    try use(root)
}

private func execute(_ recipe: Recipe) throws {
    let graph = try stagePlan(recipe)
    try withWorkspace(recipe, graph: graph) { root in
        try build(GraphExecution(swift: recipe.swift, sdk: recipe.sdk, minimumMacOS: recipe.minimumMacOS,
                          workspace: root.path, packageName: recipe.packageName,
                          targets: graph.targets, diagnostic: recipe.diagnostic,
                          workingDirectory: recipe.workingDirectory, methods: graph.testMethods,
                          testClass: graph.testClass, buildTestsOnly: graph.buildTestsOnly, testOutputDirectory: recipe.output))
    }
}

do {
    let data = FileHandle.standardInput.readDataToEndOfFile()
    let decoder = JSONDecoder()
    if CommandLine.arguments.last == "--graph-keys" {
        let plans = try decoder.decode([Recipe].self, from: data).map { try stagePlan($0).key }
        FileHandle.standardOutput.write(try JSONEncoder().encode(plans))
    } else {
        try execute(decoder.decode(Recipe.self, from: data))
    }
} catch let child as ChildError {
    FileHandle.standardOutput.write(child.output)
    exit(child.status)
} catch let missing as MissingCase {
    FileHandle.standardError.write(Data("XCTest did not report a passing \(missing.testClass).\(missing.method)\n".utf8))
    exit(86)
} catch {
    FileHandle.standardError.write(Data("SwiftPM fixture: \((error as? DriverError)?.message ?? String(describing: error))\n".utf8))
    exit(1)
}
