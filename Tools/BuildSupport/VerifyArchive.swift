import Foundation
import Dispatch
import CoreFoundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Acceptance of the packaged files; does not connect to a game or send a game command.
enum BuildVerify {
    struct Failure: Error, CustomStringConvertible { let description: String }
    static let fm = FileManager.default
    static func check(_ condition: Bool, _ message: String) throws {
        if !condition { throw Failure(description: message) }
    }
    static func dictionary(_ value: Any?) throws -> [String: Any] {
        guard let value = value as? [String: Any] else { throw Failure(description: "Expected object") }
        return value
    }
    static func string(_ value: Any?) throws -> String {
        guard let value = value as? String else { throw Failure(description: "Expected string") }
        return value
    }
    static func json(_ path: URL) throws -> [String: Any] {
        try MGTBuildManifest.json(path)
    }
    static func children(_ path: URL) throws -> [URL] { try fm.contentsOfDirectory(at: path, includingPropertiesForKeys: nil) }
    static func attrs(_ path: URL) throws -> [FileAttributeKey: Any] { try fm.attributesOfItem(atPath: path.path) }
    static func regular(_ path: URL) throws {
        try check(try attrs(path)[.type] as? FileAttributeType == .typeRegular, "Expected regular file: \(path.path)")
    }
    static func directory(_ path: URL) throws {
        try check(try attrs(path)[.type] as? FileAttributeType == .typeDirectory, "Expected directory: \(path.path)")
    }
    static func equalFile(_ a: URL, _ b: URL) throws {
        try regular(a); try regular(b)
        try check(try Data(contentsOf: a) == Data(contentsOf: b), "Packaged file differs from source: \(b.path)")
    }
    static func walk(_ root: URL) throws -> [URL] {
        var result: [URL] = []
        for path in try children(root).sorted(by: { $0.path < $1.path }) {
            result.append(path)
            if try attrs(path)[.type] as? FileAttributeType == .typeDirectory { result += try walk(path) }
        }
        return result
    }
    static func relative(_ path: URL, _ root: URL) -> String { String(path.standardizedFileURL.path.dropFirst(root.standardizedFileURL.path.count + 1)) }
    static func temp(_ prefix: String) throws -> URL {
        let path = fm.temporaryDirectory.appendingPathComponent(prefix + UUID().uuidString)
        try fm.createDirectory(at: path, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return path
    }
    /// Subscribe before launch so short-lived tools cannot outrun the waiter.
    private static func launch(_ process: Process) throws -> DispatchSemaphore {
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        try process.run()
        return exited
    }

    private static func stop(_ process: Process, exited: DispatchSemaphore) {
        guard process.isRunning else { return }
        process.terminate()
        if exited.wait(timeout: .now() + .milliseconds(100)) == .timedOut, process.isRunning {
            kill(process.processIdentifier, SIGKILL)
            _ = exited.wait(timeout: .now() + .seconds(2))
        }
    }

    /// File-backed output avoids deadlocking when tools emit more than a pipe buffer.
    static func runTool(_ args: [String], input: Data? = nil, timeout: Double = 120,
                        environment: [String: String]? = nil, cwd: URL? = nil) throws -> (Data, Data) {
        let scratch = try temp("mgt-verify-command-"); defer { try? fm.removeItem(at: scratch) }
        let out = scratch.appendingPathComponent("stdout"), err = scratch.appendingPathComponent("stderr")
        fm.createFile(atPath: out.path, contents: nil); fm.createFile(atPath: err.path, contents: nil)
        let stdout = try FileHandle(forWritingTo: out), stderr = try FileHandle(forWritingTo: err)
        defer { try? stdout.close(); try? stderr.close() }
        let process = Process(); process.executableURL = URL(fileURLWithPath: "/usr/bin/env"); process.arguments = args
        process.standardOutput = stdout; process.standardError = stderr; process.environment = environment
        process.currentDirectoryURL = cwd
        if let input {
            let file = scratch.appendingPathComponent("stdin"); try input.write(to: file)
            process.standardInput = try FileHandle(forReadingFrom: file)
        } else { process.standardInput = FileHandle.nullDevice }
        let exited = try launch(process)
        if exited.wait(timeout: .now() + timeout) == .timedOut, process.isRunning {
            stop(process, exited: exited)
            throw Failure(description: "Command timed out: \(args)")
        }
        let o = try Data(contentsOf: out), e = try Data(contentsOf: err)
        try check(process.terminationStatus == 0, "Command failed: \(args)\n\(String(decoding: e, as: UTF8.self))")
        return (o, e)
    }
    static func matches(_ text: String, _ pattern: String) throws -> [NSTextCheckingResult] {
        try NSRegularExpression(pattern: pattern).matches(in: text, range: NSRange(text.startIndex..., in: text))
    }
    static func group(_ match: NSTextCheckingResult, _ index: Int, _ text: String) -> String {
        guard let range = Range(match.range(at: index), in: text) else { return "" }; return String(text[range])
    }
    static let pythonPattern = #"(?i)(?:^|/)(?:libpython[^/]*|python(?:[23]\d*(?:\.\d+)*)?(?:\.framework|\.zip)?)(?=/|$)"#
    static let lldbPattern = #"(?i)(?:^|/)(?:liblldb[\w.+-]*\.(?:dylib|a|so(?:\.\d+)*|dll)|(?:lldb|lldbrpc|debuggerlldbservice)\.framework|_lldb(?:\.cpython-[a-z0-9]+-darwin|\.abi3)?\.so|lldb(?:\.py[co]?|-(?:argdumper|dap|mcp|mi|rpc-server|server|vscode))?|debugserver)(?=/|$)"#
    static func machoShape(_ file: URL) throws -> (Bool, Int)? {
        let handle = try FileHandle(forReadingFrom: file); defer { try? handle.close() }
        let bytes = [UInt8](try handle.read(upToCount: 8) ?? Data())
        guard bytes.count >= 4 else { return nil }
        let magic = bytes.prefix(4).map { String(format: "%02x", $0) }.joined()
        if ["feedface", "cefaedfe", "feedfacf", "cffaedfe"].contains(magic) { return (false, 1) }
        guard ["cafebabe", "bebafeca", "cafebabf", "bfbafeca"].contains(magic) else { return nil }
        try check(bytes.count == 8, "Truncated Mach-O: \(file.path)")
        let tail = Array(bytes[4..<8]); let big = magic == "cafebabe" || magic == "cafebabf"
        let count = (big ? tail : Array(tail.reversed())).reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        let size = (try attrs(file)[.size] as? NSNumber)?.uint64Value ?? 0
        let entry: UInt64 = magic == "cafebabf" || magic == "bfbafeca" ? 32 : 20
        try check(size >= 8 && count > 0 && count <= (size - 8) / entry, "Invalid Mach-O architecture table: \(file.path)")
        return (true, Int(count))
    }
    static func verifyLinkage(_ file: URL, shape: (Bool, Int), python: Bool, lldb: Bool) throws {
        let (out, err) = try runTool(["xcrun", "otool", "-arch", "all", "-L", file.path])
        try check(String(decoding: err, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "Cannot inspect Mach-O linkage: \(file.path)")
        try verifyLinkageOutput(String(decoding: out, as: UTF8.self), file: file, shape: shape, python: python, lldb: lldb)
    }
    static func verifyLinkageOutput(_ text: String, file: URL, shape: (Bool, Int), python: Bool, lldb: Bool) throws {
        var lines: [String] = []
        text.enumerateLines { line, _ in lines.append(line) }
        var seen = Set<String>()
        for line in lines {
            let pattern = "^" + NSRegularExpression.escapedPattern(for: file.path) + (shape.0 ? #" \(architecture ([\w.+-]+)\):$"# : ":$")
            if let header = try matches(line, pattern).first {
                let name = shape.0 ? group(header, 1, line) : "thin"
                if seen.insert(name).inserted { continue }
            }
            guard let dependency = try matches(line, #"^\t(.+) \(compatibility version \d+(?:\.\d+)*, current version \d+(?:\.\d+)*(?:, [^()]*)?\)$"#).first, !seen.isEmpty else { throw Failure(description: "Unexpected Mach-O linkage output: \(line)") }
            let library = group(dependency, 1, line)
            if python { try check(try matches(library, pythonPattern).isEmpty, "Unexpected Python linkage: \(library)") }
            if lldb { try check(try matches(library, lldbPattern).isEmpty, "Unexpected LLDB linkage: \(library)") }
        }
        try check(seen.count == shape.1, "Incomplete Mach-O linkage output: \(file.path)")
    }
    static func architectures(_ file: URL, _ arches: [String]) throws {
        try check(!arches.isEmpty, "No declared architectures: \(file.path)")
        for arch in arches { _ = try runTool(["xcrun", "lipo", file.path, "-verify_arch", arch]) }
    }
    static func version(_ text: String) -> [Int] { Array((text.split(separator: ".").compactMap { Int($0) } + [0, 0, 0]).prefix(3)) }
    static func buildVersion(_ file: URL, _ arches: [String], minimum: String, sdk: String?) throws {
        guard let sdk else { return }
        for arch in arches {
            let text = String(decoding: try runTool(["xcrun", "vtool", "-arch", arch, "-show-build", file.path]).0, as: UTF8.self)
            guard let m = try matches(text, #"(?m)^\s*cmd LC_BUILD_VERSION\s*\n\s*cmdsize \d+\s*\n\s*platform MACOS\s*\n\s*minos ([\d.]+)\s*\n\s*sdk ([\d.]+)\s*$"#).first else { throw Failure(description: "Missing macOS build version: \(file.path)") }
            let actualMinimum = group(m, 1, text), actualSDK = group(m, 2, text)
            try check(version(actualMinimum) == version(minimum) && version(actualSDK) == version(sdk),
                      "Linked SDK/minimum mismatch: \(file.path) (\(arch)); observed minimum \(actualMinimum), SDK \(actualSDK); expected minimum \(minimum), SDK \(sdk)")
        }
    }
    static func plist(_ path: URL) throws -> NSDictionary { try dictionary(PropertyListSerialization.propertyList(from: Data(contentsOf: path), format: nil)) as NSDictionary }
    static func entitlements(_ data: Data) throws -> NSDictionary {
        if String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return NSDictionary() }
        return try dictionary(PropertyListSerialization.propertyList(from: data, format: nil)) as NSDictionary
    }
    static func verifyWorker(_ file: URL, module: [String: Any], selection: [String: Any], root: URL, sdk: String?) throws {
        let frontend = try dictionary(selection["frontend"])
        let requirements = try dictionary(module["buildRequirements"])
        let entitlementPath = requirements["entitlements"] as? String ?? ""
        let expected: NSDictionary = entitlementPath.isEmpty ? [:] : try plist(root.appendingPathComponent(entitlementPath))
        try verifySignedWorker(file, arches: frontend["architectures"] as? [String] ?? [],
                               identifier: BuildSigning.workerIdentifier(module), expected: expected,
                               minimum: string(frontend["minimumMacOS"]), sdk: sdk)
    }
    static func verifySignedWorker(_ file: URL, arches: [String], identifier: String,
                                   expected: NSDictionary, minimum: String, sdk: String?) throws {
        try regular(file); try check(fm.isExecutableFile(atPath: file.path), "Worker is not executable: \(file.path)")
        try architectures(file, arches)
        _ = try runTool(["codesign", "--verify", "--strict", "--all-architectures", file.path])
        for arch in arches {
            let (out, err) = try runTool(["codesign", "--display", "--verbose=2", "--architecture", arch, "--entitlements", "-", "--xml", file.path])
            try check(String(decoding: err, as: UTF8.self).split(separator: "\n").contains(Substring("Identifier=\(identifier)")), "Worker signature identity mismatch: \(file.path)")
            let actual = try entitlements(out)
            try check(actual == expected, "Worker entitlement mismatch: \(file.path)")
        }
        try buildVersion(file, arches, minimum: minimum, sdk: sdk)
    }
    static func luaSyntax(_ file: URL) throws {
        let env = ProcessInfo.processInfo.environment
        let override = env["MGT_LUA52"]
        var candidates = override.map { [($0 as NSString).expandingTildeInPath] } ?? []
        if override == nil {
            candidates += (env["PATH"] ?? "").split(separator: ":").map { "\($0)/lua5.2" }
            candidates += ["/opt/homebrew/opt/lua@5.2/bin/lua5.2", "/usr/local/opt/lua@5.2/bin/lua5.2", "/usr/local/bin/lua5.2", "/usr/bin/lua5.2"]
        }
        for candidate in candidates where fm.isExecutableFile(atPath: candidate) {
            guard let result = try? runTool([candidate, "-e", "io.write(_VERSION)"]), String(decoding: result.0, as: UTF8.self) == "Lua 5.2" else { continue }
            _ = try runTool([candidate, "-", file.path], input: Data("local f,e=loadfile(arg[1]); if not f then error(e) end".utf8)); return
        }
        throw Failure(description: "Lua 5.2 is required to verify shipped runtime syntax; set MGT_LUA52.")
    }
    static func verify(app: URL, selection: [String: Any], root: URL, sdk: String?, python: Bool, lldb: Bool) throws {
        try directory(app)
        let contents = app.appendingPathComponent("Contents"), resources = contents.appendingPathComponent("Resources")
        let spec = try dictionary(selection["app"]), frontend = try dictionary(selection["frontend"])
        let info = try plist(contents.appendingPathComponent("Info.plist"))
        for (key, value) in [("CFBundleIdentifier", "bundleIdentifier"), ("CFBundleName", "displayName"), ("CFBundleDisplayName", "displayName"), ("CFBundleExecutable", "executable")] {
            try check(info[key] as? String == string(spec[value]), "\(key) mismatch")
        }
        let executable = contents.appendingPathComponent("MacOS").appendingPathComponent(try string(spec["executable"]))
        try regular(executable)
        for (dir, allowed) in [(app, Set(["Contents"])), (contents, Set(["Info.plist", "MacOS", "Resources", "Helpers", "_CodeSignature"])), (executable.deletingLastPathComponent(), Set([executable.lastPathComponent]))] {
            try directory(dir); try check(Set(try children(dir).map(\.lastPathComponent)).isSubset(of: allowed), "Unexpected App paths in \(dir.path)")
        }
        try buildVersion(executable, frontend["architectures"] as? [String] ?? [], minimum: try string(frontend["minimumMacOS"]), sdk: sdk)
        let id = try string(selection["id"]), ids = selection["moduleIDs"] as? [String] ?? []
        if id == "core-only" {
            let arches = try MGTBuildManifest.arches(frontend["architectures"], "core-only architectures", nonempty: true)
            let actual = String(decoding: try runTool(["xcrun", "lipo", "-archs", executable.path]).0, as: UTF8.self)
                .split(whereSeparator: \.isWhitespace).map(String.init)
            try check(Set(actual) == Set(arches), "Core-only Host architectures differ from selection")
            // Verify the sealed App, not an isolated copy of its main
            // executable. Per-architecture display still checks main-code entitlements.
            _ = try runTool(["codesign", "--verify", "--strict", "--all-architectures", app.path])
            for arch in arches {
                let (out, _) = try runTool(["codesign", "--display", "--architecture", arch, "--entitlements", "-", "--xml", app.path])
                try check(try entitlements(out).count == 0, "Core-only Host must not have entitlements: \(arch)")
            }
        }
        try check(try String(contentsOf: resources.appendingPathComponent("ACTIVE_GAME_ID"), encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines) == id, "Selection marker mismatch")
        if ["all", "core-only"].contains(id) { try check(try JSONSerialization.jsonObject(with: Data(contentsOf: resources.appendingPathComponent("GAME_MODULES.json"))) as? [String] == ids, "Packaged module set mismatch") }
        let modulesDir = resources.appendingPathComponent("Modules"), helpers = contents.appendingPathComponent("Helpers")
        try directory(modulesDir); try directory(helpers)
        try check(Set(try children(modulesDir).map(\.lastPathComponent)) == Set(ids), "Module directories differ from selection")
        let workerIDs = selection["swiftWorkerIDs"] as? [String] ?? []
        try check(Set(try children(helpers).map(\.lastPathComponent)) == Set(workerIDs.map { $0 + "-worker" }), "Workers differ from selection")
        var images = Set([executable.standardizedFileURL.path])
        let modules = selection["modules"] as? [[String: Any]] ?? []
        for module in modules {
            let moduleID = try string(module["id"]), moduleDir = modulesDir.appendingPathComponent(moduleID)
            try equalFile(root.appendingPathComponent(try string(module["manifestPath"])), moduleDir.appendingPathComponent("module.json"))
            let worker = helpers.appendingPathComponent(moduleID + "-worker")
            if workerIDs.contains(moduleID) { try verifyWorker(worker, module: module, selection: selection, root: root, sdk: sdk); images.insert(worker.standardizedFileURL.path) }
            let libraries = module["nativeLibraries"] as? [[String: Any]] ?? [], appResources = module["appResources"] as? [[String: Any]] ?? []
            let requirements = try dictionary(module["buildRequirements"])
            let supported = module["supportedBuild"] as? [String: Any] ?? [:]
            var expected = Set(["module.json"])
            if requirements["processTimeWarp"] as? Bool == true {
                expected.insert("native/libMGTTimeWarp.dylib")
                expected.insert("native/LICENSE.fishhook")
                let helper = moduleDir.appendingPathComponent("native/libMGTTimeWarp.dylib"); try regular(helper)
                images.insert(helper.standardizedFileURL.path)
                try equalFile(root.appendingPathComponent("Native/ProcessTimeWarp/vendor/fishhook/LICENSE"), moduleDir.appendingPathComponent("native/LICENSE.fishhook"))
                if let arch = supported["architecture"] as? String {
                    try architectures(helper, [arch])
                }
            }
            for library in libraries {
                let path = "native/" + (try string(library["filename"])); expected.insert(path)
                let binary = moduleDir.appendingPathComponent(path); try regular(binary); images.insert(binary.standardizedFileURL.path)
                let arches = library["architectures"] as? [String] ?? (supported["architecture"] as? String).map { [$0] } ?? []
                try architectures(binary, arches)
            }
            for resource in appResources {
                let path = try string(resource["destination"]); expected.insert(path)
                try equalFile(root.appendingPathComponent(try string(resource["source"])), moduleDir.appendingPathComponent(path))
            }
            var actual = Set<String>()
            for path in try walk(moduleDir) {
                let a = try attrs(path), kind = a[.type] as? FileAttributeType
                try check(kind != .typeSymbolicLink, "Unexpected module symlink: \(path.path)")
                if kind == .typeRegular {
                    actual.insert(relative(path, moduleDir)); try check((a[.posixPermissions] as? NSNumber)?.intValue == 0o644, "Module file mode must be 0644: \(path.path)")
                }
            }
            try check(expected == actual, "Module file inventory differs: \(moduleID): missing \(expected.subtracting(actual)), extra \(actual.subtracting(expected))")
            let sourceDir = root.appendingPathComponent(try string(module["moduleDirectory"]))
            try directory(sourceDir); try directory(moduleDir)
            try check(try attrs(sourceDir)[.posixPermissions] as? NSNumber == attrs(moduleDir)[.posixPermissions] as? NSNumber, "Module directory mode differs: \(moduleID)")
            for relative in requirements["luaScripts"] as? [String] ?? [] { try luaSyntax(moduleDir.appendingPathComponent(relative)) }
        }
        let backend = resources.appendingPathComponent("Backend")
        try check(!fm.fileExists(atPath: backend.path) && (try? attrs(backend)) == nil, "Unexpected Backend directory")
        let allowed = Set(["ACTIVE_GAME_ID", "GAME_MODULES.json", "Assets.car", "AppIcon.icns", "Modules", "en.lproj", "zh-CN.lproj"])
        try check(Set(try children(resources).map(\.lastPathComponent)).isSubset(of: allowed), "Unexpected resource root")
        for path in try walk(app) {
            let rel = relative(path, app)
            if python { try check(!["py", "pyc", "pyo", "pyw", "pyz", "pyzw"].contains(path.pathExtension.lowercased()) && matches(rel, pythonPattern).isEmpty, "Unexpected Python payload: \(rel)") }
            if lldb { try check(try matches(rel, lldbPattern).isEmpty, "Unexpected LLDB payload: \(rel)") }
            if (python || lldb), try attrs(path)[.type] as? FileAttributeType == .typeRegular, let shape = try machoShape(path) {
                try verifyLinkage(path, shape: shape, python: python, lldb: lldb); images.remove(path.standardizedFileURL.path)
            }
        }
        if python || lldb { try check(images.isEmpty, "Expected Mach-O images missing: \(images)") }
    }
    static func integer(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        #if canImport(Darwin)
        guard !CFNumberIsFloatType(number) else { return nil }
        #else
        guard !["f", "d"].contains(String(cString: number.objCType)) else { return nil }
        #endif
        return Int(exactly: number)
    }

    static func hello(_ app: URL, selection: [String: Any]) throws {
        for module in selection["modules"] as? [[String: Any]] ?? [] {
            let id = try string(module["id"])
            guard let host = integer(module["hostProtocolVersion"]), let proto = integer(module["protocolVersion"]) else {
                throw Failure(description: "Missing Worker protocol identity: \(id)")
            }
            var expected: [String: Any] = [:]
            for key in ["id", "displayName", "protocolVersion", "targetApplication", "saveManagement"] {
                if let value = module[key] { expected[key] = value }
            }
            try probeHello(executable: app.appendingPathComponent("Contents/Helpers/\(id)-worker"),
                           manifest: app.appendingPathComponent("Contents/Resources/Modules/\(id)/module.json"),
                           id: id, hostProtocolVersion: host, moduleProtocolVersion: proto, expected: expected)
            print("\(id) (Swift, local slice): extracted worker hello and shutdown verified")
        }
    }

    /// The App and standalone pack acceptance use the same local-only probe.
    /// This sends exactly hello, closes stdin and waits for clean shutdown.
    static func probeHello(executable: URL, manifest: URL, id: String, hostProtocolVersion: Int,
                           moduleProtocolVersion: Int, expected: [String: Any],
                           backendVersion: String? = nil, hostRange: GamePackManifest.ProtocolRange? = nil,
                           expectedWorkerRange: GamePackManifest.ProtocolRange? = nil) throws {
        let home = try temp("mgt-hello-"); defer { try? fm.removeItem(at: home) }
        let session = home.appendingPathComponent("mgt-ipc-" + UUID().uuidString)
        try fm.createDirectory(at: session, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        var sessionConfig: [String: Any] = ["version": 1, "inlineBytes": 4096, "hostPID": getpid()]
        if let hostRange {
            sessionConfig["hostProtocolRange"] = ["minimum": hostRange.minimum, "maximum": hostRange.maximum]
        }
        try JSONSerialization.data(withJSONObject: sessionConfig).write(to: session.appendingPathComponent("session.json"))
        let stdin = Pipe(), stdout = Pipe(), process = Process()
        let errors = session.appendingPathComponent("stderr"); fm.createFile(atPath: errors.path, contents: nil)
        let errorHandle = try FileHandle(forWritingTo: errors); defer { try? errorHandle.close() }
        process.executableURL = executable
        process.arguments = [manifest.path, "--game", id]
        process.currentDirectoryURL = home
        process.environment = ["HOME": home.path, "CFFIXED_USER_HOME": home.path, "TMPDIR": session.path, "PATH": "/usr/bin:/bin", "MGT_JSONL_SESSION_V1": session.path]
        process.standardInput = stdin; process.standardOutput = stdout; process.standardError = errorHandle
        let exited = try launch(process)
        defer {
            try? stdin.fileHandleForWriting.close(); try? stdout.fileHandleForReading.close()
            stop(process, exited: exited)
        }
        try stdin.fileHandleForWriting.write(contentsOf: Data("{\"id\":\"hello\",\"command\":\"hello\"}\n".utf8))
        let fd = stdout.fileHandleForReading.fileDescriptor
        var bytes = Data(); let deadline = DispatchTime.now() + .seconds(6)
        while bytes.last != 10 {
            let now = DispatchTime.now()
            try check(now < deadline, "Worker hello deadline exceeded: \(id)")
            let remaining = deadline.uptimeNanoseconds - now.uptimeNanoseconds
            var pollFD = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let status = poll(&pollFD, 1, Int32((remaining + 999_999) / 1_000_000))
            if status < 0 && errno == EINTR { continue }
            try check(status > 0, "Worker hello did not reply: \(id)")
            var buffer = [UInt8](repeating: 0, count: 4096)
            let readCount = read(fd, &buffer, buffer.count)
            if readCount < 0 && errno == EINTR { continue }
            try check(readCount > 0, "Worker closed stdout before hello: \(id)")
            bytes.append(contentsOf: buffer.prefix(readCount))
            try check(bytes.count <= 4096 && !bytes.dropLast().contains(10), "Invalid Worker JSONL control frame")
        }
        var reply = try dictionary(JSONSerialization.jsonObject(with: bytes))
        if reply["type"] as? String == "mgt.file" {
            let name = try string(reply["file"])
            try check(Set(reply.keys) == Set(["id", "type", "file", "bytes"]) && reply["id"] as? String == "hello", "Invalid Worker file envelope")
            try check(try !matches(name, #"^payload-[0-9a-f]{32}\.json$"#).isEmpty, "Invalid Worker payload name")
            guard let count = integer(reply["bytes"]), count >= 4096 else { throw Failure(description: "Invalid payload size") }
            let payload = session.appendingPathComponent(name); try regular(payload)
            let data = try Data(contentsOf: payload)
            try check(data.count == count, "Worker payload size mismatch")
            reply = try dictionary(JSONSerialization.jsonObject(with: data)); try fm.removeItem(at: payload)
        }
        try check(reply["type"] as? String == "result" && reply["id"] as? String == "hello" && reply["gameID"] as? String == id && integer(reply["protocolVersion"]) == hostProtocolVersion && integer(reply["moduleProtocolVersion"]) == moduleProtocolVersion, "Worker hello identity mismatch: \(id)")
        guard let ok = reply["ok"] as? NSNumber, CFGetTypeID(ok) == CFBooleanGetTypeID(), ok.boolValue, reply["error"] == nil else { throw Failure(description: "Worker hello failed: \(id)") }
        let result = try dictionary(reply["result"]), game = try dictionary(result["game"])
        try check(integer(game["protocolVersion"]) == moduleProtocolVersion &&
                  (game as NSDictionary) == (expected as NSDictionary) &&
                  integer(result["hostProtocolVersion"]) == hostProtocolVersion, "Worker hello metadata mismatch: \(id)")
        if let backendVersion {
            try check(result["backendVersion"] as? String == backendVersion, "Worker backendVersion mismatch: \(id)")
        }
        if let expectedWorkerRange {
            let range = try dictionary(result["hostProtocolRange"])
            try check(integer(range["minimum"]) == expectedWorkerRange.minimum &&
                      integer(range["maximum"]) == expectedWorkerRange.maximum, "Worker hostProtocolRange mismatch: \(id)")
        }
        try stdin.fileHandleForWriting.close()
        let shutdown = exited.wait(timeout: .now() + .seconds(2))
        try check(shutdown == .success || !process.isRunning, "Worker did not shut down on EOF: \(id)")
        try check(process.terminationStatus == 0, "Worker exit status \(process.terminationStatus): \(id)")
    }
    static func linkedModules(_ app: URL, selection: [String: Any]) throws {
        let frontend = try dictionary(selection["frontend"]), swift = try dictionary(frontend["swift"]), spec = try dictionary(selection["app"])
        let modules = swift["modules"] as? [[String: Any]] ?? []
        let expected = Set(modules.filter { $0["role"] as? String == "game" }.compactMap { $0["name"] as? String })
        let executable = app.appendingPathComponent("Contents/MacOS/" + (try string(spec["executable"])))
        for arch in frontend["architectures"] as? [String] ?? [] {
            let symbols = try runTool(["xcrun", "nm", "-arch", arch, "-gUj", executable.path]).0
            let names = String(decoding: try runTool(["xcrun", "swift-demangle", "--compact"], input: symbols).0, as: UTF8.self)
            let actual = Set(try matches(names, #"(?m)^nominal type descriptor for ([A-Za-z_][A-Za-z0-9_]*)\.[A-Za-z0-9_]*GameModuleBinding$"#).map { group($0, 1, names) })
            try check(actual == expected, "Host linked modules mismatch (\(arch)): expected \(expected), got \(actual)")
        }
    }
    /// Publish only the ZIP whose fresh extraction passed its product verifier.
    static func archiveDirectory(_ directory: URL, to destination: URL, verify: (URL) throws -> Void) throws {
        let old = try? attrs(destination)
        if let old { try check(old[.type] as? FileAttributeType == .typeRegular, "ZIP destination must be a regular file") }
        let staging = destination.deletingLastPathComponent().appendingPathComponent(".mgt-archive-" + UUID().uuidString)
        try fm.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700]); defer { try? fm.removeItem(at: staging) }
        // Keep the ZIP beside its destination for atomic replacement. File
        // providers can add Finder metadata to an extracted bundle in that
        // folder, so check the delivered bytes in a private temporary home.
        let candidate = staging.appendingPathComponent(destination.lastPathComponent)
        let extraction = try temp("mgt-verify-extraction-")
        defer { try? fm.removeItem(at: extraction) }
        _ = try runTool(["ditto", "-c", "-k", "--sequesterRsrc", "--keepParent", directory.path, candidate.path])
        _ = try runTool(["ditto", "-x", "-k", candidate.path, extraction.path])
        let delivered = extraction.appendingPathComponent(directory.lastPathComponent)
        try verify(delivered)
        if let current = try? attrs(destination) { try check(current[.type] as? FileAttributeType == .typeRegular, "ZIP destination changed type"); if let mode = current[.posixPermissions] { try fm.setAttributes([.posixPermissions: mode], ofItemAtPath: candidate.path) } }
        try check(rename(candidate.path, destination.path) == 0, "Cannot publish verified ZIP: \(String(cString: strerror(errno)))")
    }

    static func run(_ command: String, _ args: [String]) throws -> Bool {
        guard command == "verify-module-build" else { return false }
        var selectionID: String?, manifest: String?, dist = "dist", archive: String?, sdk: String?, worker: String?
        var python = false, lldb = false, probe = false, hostSelection = false
        var i = 0
        while i < args.count {
            let arg = args[i]
            func value() throws -> String { i += 1; try check(i < args.count, "Missing value for \(arg)"); return args[i] }
            switch arg {
            case "--manifest": manifest = try value()
            case "--dist-dir": dist = try value()
            case "--archive": archive = try value()
            case "--linked-sdk": sdk = try value()
            case "--swift-worker": worker = try value()
            case "--require-python-free": python = true
            case "--require-lldb-free": lldb = true
            case "--probe-local-workers", "--probe-local-swift-workers": probe = true
            case "--verify-host-selection": hostSelection = true
            default: try check(!arg.hasPrefix("-") && selectionID == nil, "Unknown argument: \(arg)"); selectionID = arg
            }
            i += 1
        }
        guard let selectionID else { throw Failure(description: "Usage: verify-module-build SELECTION [--manifest JSON] [--archive ZIP]") }
        try check(archive != nil || (!probe && !hostSelection), "Archive required for worker probe or Host selection verification")
        if let sdk { try check(try !matches(sdk, #"^[0-9]+(?:\.[0-9]+){1,2}$"#).isEmpty, "Invalid linked SDK") }
        let root = URL(fileURLWithPath: ProcessInfo.processInfo.environment["MGT_BUILD_ROOT"] ?? fm.currentDirectoryPath).standardizedFileURL
        // The build selector (:core) and packaged identity (core-only) designate
        // the same explicit empty product. Never treat either as a module ID.
        let selectionInput = selectionID == "core-only" ? ":core" : selectionID
        let expectedID: String
        if selectionInput == ":core" {
            expectedID = "core-only"
        } else if selectionInput == "all" {
            // The source product owns whether "all" is the legacy bundled
            // App or the empty Core. Even an explicit normalized manifest
            // cannot redefine this identity.
            let product = try MGTBuildManifest.json(root.appendingPathComponent("app.json"))
            try MGTBuildManifest.validateProductSchema(product)
            expectedID = try BuildIO.strings(product["modules"]).isEmpty ? "core-only" : "all"
        } else {
            expectedID = selectionID
        }
        let selection = try manifest.map { try json(URL(fileURLWithPath: $0)) } ?? MGTBuildManifest.normalizedSelection(root: root, selection: selectionInput, swiftWorker: worker)
        try check(selection["id"] as? String == expectedID, "Selection mismatch")
        try check(selection["pythonModuleIDs"] == nil, "Retired Python module inventory is not supported")
        let ids = try BuildIO.strings(selection["moduleIDs"])
        let workerIDs = try BuildIO.strings(selection["swiftWorkerIDs"])
        try check(ids == workerIDs, "Every selected module requires a Swift worker")
        if expectedID == "core-only" {
            // An explicit normalized manifest must actually declare the empty
            // product; absent or nonempty inventories cannot stand in for it.
            try check(worker == nil, "A core-only product has no Swift worker")
            for key in ["moduleIDs", "swiftWorkerIDs", "modules", "appResources"] {
                try check((selection[key] as? [Any])?.isEmpty == true, "Invalid core-only inventory: \(key)")
            }
            let requirements = try dictionary(selection["buildRequirements"])
            let timeWarp = try MGTBuildManifest.bool(requirements["processTimeWarp"], true, "processTimeWarp")
            let debugger = try MGTBuildManifest.bool(requirements["debuggerEntitlement"], true, "debuggerEntitlement")
            try check(!timeWarp && !debugger && (requirements["entitlements"] as? [String])?.isEmpty == true, "Invalid core-only build requirements")
            let frontend = try dictionary(selection["frontend"]), swift = try dictionary(frontend["swift"])
            _ = try MGTBuildManifest.arches(frontend["architectures"], "core-only architectures", nonempty: true)
            let layout = swift["modules"] as? [[String: Any]] ?? []
            let roles: [String] = layout.compactMap { module in
                guard let role = module["role"] as? String, let name = module["name"] as? String else { return nil }
                return "\(role):\(name)"
            }
            try check(layout.count == 2 && Set(roles) == Set(["core:TrainerCore", "app:TrainerApp"]), "Invalid core-only frontend layout")
        }
        let appSpec = try dictionary(selection["app"])
        let appName = try string(appSpec["displayName"]) + ".app"
        let app = URL(fileURLWithPath: dist).standardizedFileURL.appendingPathComponent(appName)
        if let archive {
            let destination = URL(fileURLWithPath: archive).standardizedFileURL
            try archiveDirectory(app, to: destination) { delivered in
                try verify(app: delivered, selection: selection, root: root, sdk: sdk, python: python, lldb: lldb)
                _ = try runTool(["codesign", "--verify", "--deep", "--strict", delivered.path])
                if hostSelection { try linkedModules(delivered, selection: selection) }
                if probe { try hello(delivered, selection: selection) }
            }
            print("\(selectionID): verified \(destination.path)")
        } else {
            try verify(app: app, selection: selection, root: root, sdk: sdk, python: python, lldb: lldb)
            print("\(selectionID): verified \(app.path)")
        }
        return true
    }
}
