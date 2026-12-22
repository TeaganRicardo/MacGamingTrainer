import Foundation
#if os(Linux)
import Glibc
#else
import Darwin
#endif

// The fixture caller still owns its inputs, workspace lease and runtime.
// This driver only materializes and builds the selected native graph.
private struct Request: Decodable {
    struct Source: Decodable {
        let path: String?
        let name: String?
        let bytes: Data?
        func read() throws -> (String, Data) {
            if let path {
                let url = URL(fileURLWithPath: path)
                return (url.lastPathComponent, try Data(contentsOf: url))
            }
            guard let name, let bytes else { throw DriverError(message: "Missing fixture source bytes") }
            return (name, bytes)
        }
    }
    struct Target: Decodable {
        let name: String
        let dependencies: [String]
        let sources: [Source]
        let flags: [String]
        let kind: String
        let publishTo: String?
    }
    let swift: String
    let sdk: String
    let workspace: String
    let packageName: String
    let targets: [Target]
    let filter: String?
    let diagnostic: String?
    let workingDirectory: String?
}

private struct DriverError: Error { let message: String }
private struct ChildError: Error { let status: Int32 }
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
private func run(_ executable: URL, _ arguments: [String], cwd: String? = nil, capture: Bool = false) throws -> Data {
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
    if code != 0 { throw ChildError(status: code) }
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

private func stage(_ target: Request.Target, package: URL) throws -> [String] {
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

private func declaration(_ target: Request.Target, files: [String]) throws -> String {
    let name = literal(target.name)
    let common = ".\(target.kind)(name: \(name), dependencies: \(literals(target.dependencies)), path: \(name), sources: \(literals(files))"
    if target.kind == "testTarget" { return common + ")" }
    var swift: [String] = [], link: [String] = []
    var flags = target.flags.makeIterator()
    while let flag = flags.next() {
        if flag == "-Xlinker" {
            guard let next = flags.next() else { throw DriverError(message: "Missing fixture linker argument") }
            link.append(next)
        } else { swift.append(flag) }
    }
    let linker = link.isEmpty ? "" : ", linkerSettings: [.unsafeFlags(\(literals(link)))]"
    return common + ", swiftSettings: [.unsafeFlags(\(literals(swift)))]\(linker))"
}

private func platform(_ swiftc: URL, sdk: String) throws -> String {
    guard !sdk.isEmpty else { return "" }
    struct TargetInfo: Decodable {
        struct Triple: Decodable { let triple: String }
        let target: Triple
    }
    let info = try JSONDecoder().decode(TargetInfo.self, from: run(swiftc, ["-print-target-info"], capture: true))
    let regex = try NSRegularExpression(pattern: #"apple-macosx([\d.]+)"#)
    if let version = regex.firstMatch(in: info.target.triple, range: NSRange(info.target.triple.startIndex..., in: info.target.triple)),
       let range = Range(version.range(at: 1), in: info.target.triple) {
        return "platforms: [.macOS(\(literal(String(info.target.triple[range]))))], "
    }
    return ""
}

private func build(_ request: Request) throws {
    let root = URL(fileURLWithPath: request.workspace, isDirectory: true)
    let package = root.appendingPathComponent(request.packageName, isDirectory: true)
    try fm.createDirectory(at: package, withIntermediateDirectories: true)
    let swift = URL(fileURLWithPath: request.swift)
    let swiftc = swift.deletingLastPathComponent().appendingPathComponent("swiftc")
    let sdk = request.sdk.isEmpty ? [] : ["--sdk", request.sdk]
    let declarations = try request.targets.map { try declaration($0, files: stage($0, package: package)) }
    let executable = request.targets.filter { $0.kind == "executableTarget" }
    let products = executable.map { ".executable(name: \(literal($0.name)), targets: \(literals([$0.name])))" }
    let productList = request.filter == nil ? "products: [\(products.joined(separator: ", "))], " : ""
    let mac = try platform(swiftc, sdk: request.sdk)
    let manifest = "// swift-tools-version: 6.1\nimport PackageDescription\n"
        + "let package = Package(name: \(literal(request.packageName)), \(mac)\(productList)"
        + "targets: [\(declarations.joined(separator: ", "))], swiftLanguageModes: [.v5])\n"
    try write(Data(manifest.utf8), to: package.appendingPathComponent("Package.swift"))
    let base = ["--build-system", "native", "--package-path", package.path,
                "--scratch-path", root.appendingPathComponent("build").path]
    if let filter = request.filter {
        try run(swift, ["test"] + base + ["--manifest-cache", "none", "--filter", filter] + sdk, cwd: request.workingDirectory)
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
        try run(swiftc, sdkVerify + ["-package-name", package.lastPathComponent.lowercased(), "-typecheck"]
                + verifier + ["-I", built.appendingPathComponent("Modules").path, diagnostic], cwd: request.workingDirectory)
    }
    for target in executable {
        guard let output = target.publishTo else { throw DriverError(message: "Missing fixture output \(target.name)") }
        try run(URL(fileURLWithPath: "/bin/cp"), ["-p", built.appendingPathComponent(target.name).path, output])
    }
}

do {
    try build(JSONDecoder().decode(Request.self, from: FileHandle.standardInput.readDataToEndOfFile()))
} catch let child as ChildError {
    exit(child.status)
} catch {
    FileHandle.standardError.write(Data("SwiftPM fixture: \((error as? DriverError)?.message ?? String(describing: error))\n".utf8))
    exit(1)
}
