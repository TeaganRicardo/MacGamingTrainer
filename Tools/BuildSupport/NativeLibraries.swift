import Foundation

// Build declared native artifacts only; no target process is opened by this tool.
enum BuildNative {
    static func run(_ command: String, _ arguments: [String]) throws -> Bool {
        guard command == "build-native" else { return false }
        try build(arguments, reportDeferredPath: { print($0) })
        return true
    }

    // The App shell consumes the deferred paths. Nested pack builds own their stdout.
    static func build(_ arguments: [String], reportDeferredPath: ((String) -> Void)? = nil) throws {
        guard arguments.count >= 3 else { throw BuildToolError("build-native MANIFEST MODULE STAGING [OPTIONS]") }
        let manifest = try BuildIO.json(arguments[0])
        let module = URL(fileURLWithPath: arguments[1]).standardizedFileURL.resolvingSymlinksInPath()
        let staging = URL(fileURLWithPath: arguments[2])
        var values: [String: String] = [:], architectures: [String] = [], timeWarp = false, deferred = false
        var index = 3
        while index < arguments.count {
            let option = arguments[index]; index += 1
            if option == "--process-time-warp" { timeWarp = true; continue }
            if option == "--defer-signing" { deferred = true; continue }
            if option == "--architectures" {
                while index < arguments.count && !arguments[index].hasPrefix("--") { architectures.append(arguments[index]); index += 1 }
                continue
            }
            guard index < arguments.count else { throw BuildToolError("Missing value for \(option)") }
            values[option] = arguments[index]; index += 1
        }
        guard let clang = values["--clang"], let sdk = values["--sdk"], let minimum = values["--minimum-macos"], !architectures.isEmpty else { throw BuildToolError("Missing native compiler settings") }
        var libraries = manifest["nativeLibraries"] as? [[String: Any]] ?? []
        let requirements = manifest["buildRequirements"] as? [String: Any] ?? [:]
        var includes = ["-I" + BuildIO.root.appendingPathComponent(MGTProductInputPaths.mailboxHeaders).path]
        if timeWarp {
            if requirements["processTimeWarp"] as? Bool != true { return }
            guard values["--output-dir"] != nil else { throw BuildToolError("Process Time Warp needs --output-dir") }
            architectures = []
            for selected in (manifest["modules"] as? [[String: Any]]) ?? [manifest] {
                let r = selected["buildRequirements"] as? [String: Any] ?? [:]
                if r["processTimeWarp"] as? Bool != true { continue }
                guard let supported = selected["supportedBuild"] as? [String: Any], let arch = supported["architecture"] as? String, ["arm64", "x86_64"].contains(arch) else { throw BuildToolError("Process Time Warp requires a supported target architecture") }
                if !architectures.contains(arch) { architectures.append(arch) }
            }
            guard !architectures.isEmpty else { throw BuildToolError("Process Time Warp has no selected target architecture") }
            libraries = [MGTProductInputPaths.timeWarpLibrary]
        } else if !libraries.isEmpty && requirements["processTimeWarp"] as? Bool == true {
            guard let helper = values["--process-time-warp-helper"], let supported = manifest["supportedBuild"] as? [String: Any], let arch = supported["architecture"] as? String else { throw BuildToolError("Build the Process Time Warp helper before native consumers") }
            let uuid = try nativeUUID(URL(fileURLWithPath: helper), arch: arch)
            let generated = staging.appendingPathComponent(module.lastPathComponent + "-native-include")
            try FileManager.default.createDirectory(at: generated, withIntermediateDirectories: true)
            try ("#define MGT_PROCESS_TIME_WARP_UUID_BYTES " + uuid.map { String(format: "0x%02x", $0) }.joined(separator: ", ") + "\n").write(to: generated.appendingPathComponent("ProcessTimeWarpIdentity.h"), atomically: true, encoding: .ascii)
            includes.append("-I" + generated.path)
        }
        let destinationRoot = values["--output-dir"].map { URL(fileURLWithPath: $0) } ?? module.appendingPathComponent("native")
        if libraries.isEmpty { return }
        // A Worker refuses a running game whose library UUID differs from its own.
        // The UUID covers the install name, which defaults to the temporary output
        // path. Name the sources instead: unchanged code keeps its UUID, and a
        // change to any of a game's libraries changes all of them.
        let declared = try libraries.flatMap { library -> [String] in
            let main = try MGTBuildManifest.relative(library["source"], "native source")
            return try [main] + (library["extraSources"] as? [String] ?? []).map {
                try MGTBuildManifest.relative($0, "extra native source")
            }
        }
        // Preserve existing install names for the native/ layout. Other
        // legal module-relative declarations do not require that directory.
        let conventional = !timeWarp && declared.allSatisfy { $0.hasPrefix("native/") }
        let directory = conventional ? module.appendingPathComponent("native") : module
        // Compile the same files we hash. Otherwise a quoted include can pick
        // up an untracked sibling even when it is absent from the digest.
        let snapshot = FileManager.default.temporaryDirectory.appendingPathComponent("mgt-native-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: snapshot) }
        let copied = conventional ? snapshot.appendingPathComponent("native") : snapshot
        let identity = try sourceIdentity(directory, copyTo: copied, declared: declared.map { module.appendingPathComponent($0) },
                                          list: staging.appendingPathComponent(module.lastPathComponent + "-native-sources"))
        for library in libraries {
            guard let source = library["source"] as? String, let name = library["filename"] as? String else { throw BuildToolError("Invalid native library declaration") }
            let sources = ([source] + (library["extraSources"] as? [String] ?? [])).map { snapshot.appendingPathComponent($0) }
            let license = library["license"] as? [String: String]
            for file in sources + (license?["source"].map { [module.appendingPathComponent($0)] } ?? []) {
                guard file.resolvingSymlinksInPath().path == file.standardizedFileURL.path,
                      (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { throw BuildToolError("Missing native source/license: \(file.path)") }
            }
            let localIncludes = try (library["includeDirectories"] as? [String] ?? []).map {
                "-I" + snapshot.appendingPathComponent(try MGTBuildManifest.relative($0, "native include directory")).path
            } + includes + ["-fmacro-prefix-map=" + snapshot.path + "=" + module.path]
            let frameworks = (library["frameworks"] as? [String] ?? []).flatMap { ["-framework", $0] }
            var outputs: [URL] = []
            let declaredArchitectures = library["architectures"] as? [String] ?? []
            for arch in declaredArchitectures.isEmpty ? architectures : declaredArchitectures {
                let output = staging.appendingPathComponent(module.lastPathComponent + "-" + name + "." + arch)
                try BuildIO.run([clang, "-dynamiclib", "-install_name", "@rpath/" + identity + "/" + name, "-isysroot", sdk, "-arch", arch, "-mmacosx-version-min=" + minimum, "-std=c11", "-Wall", "-Wextra", "-Os", "-fvisibility=hidden"] + localIncludes + sources.map(\.path) + frameworks + ["-o", output.path])
                outputs.append(output)
            }
            let destination = destinationRoot.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            if outputs.count == 1 { try BuildIO.run(["/bin/cp", "-p", outputs[0].path, destination.path]) }
            else { try BuildIO.run(["xcrun", "lipo", "-create"] + outputs.map(\.path) + ["-output", destination.path]) }
            if let license, let source = license["source"], let target = license["destination"] { try BuildIO.run(["/bin/cp", "-p", module.appendingPathComponent(source).path, destinationRoot.appendingPathComponent(target).path]) }
            if deferred { reportDeferredPath?(destination.path) }
            else {
                try BuildIO.run(["codesign", "--force", "--sign", "-", "--timestamp=none", destination.path])
                try BuildIO.run(["codesign", "--verify", "--strict", destination.path])
            }
        }
    }
    private static func sourceIdentity(_ directory: URL, copyTo snapshot: URL, declared: [URL], list: URL) throws -> String {
        guard directory.resolvingSymlinksInPath().path == directory.path else {
            throw BuildToolError("Native source directory must not be a symlink: \(directory.path)")
        }
        // Use indexed working files in a checkout and the regular-file
        // inventory in source exports. Do not silently omit a declared input.
        // A fixture may use a separate checkout. Its own index determines
        // membership, while the tool checkout still provides shared headers.
        var root = directory
        while root.path != "/", root.path != BuildIO.root.path,
              !FileManager.default.fileExists(atPath: root.appendingPathComponent(".git").path) {
            root.deleteLastPathComponent()
        }
        let inputs = try BuildIO.sourceFiles(root: root.path == "/" ? directory : root, directory: directory)
            .filter { $0.pathExtension == "c" || $0.pathExtension == "h" }
        let paths = Set(inputs.map(\.path))
        for source in declared where !paths.contains(source.standardizedFileURL.path) {
            throw BuildToolError("Missing or untracked native source: \(source.path)")
        }
        let sources = try inputs.map { source in
            let relative = source.path.dropFirst(directory.path.count + 1)
            let copy = snapshot.appendingPathComponent(String(relative))
            try FileManager.default.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(contentsOf: source).write(to: copy)
            return "\(try BuildDevelopmentWorkers.hash(copy))  \(relative)\n"
        }
        try Data(sources.joined().utf8).write(to: list)
        return try BuildDevelopmentWorkers.hash(list)
    }
    static func nativeUUID(_ url: URL, arch: String) throws -> [UInt8] {
        let bytes = [UInt8](try Data(contentsOf: url))
        guard let cpu = ["arm64": UInt64(0x0100000c), "x86_64": UInt64(0x01000007)][arch] else { throw BuildToolError("Unsupported Mach-O architecture") }
        func word(_ offset: Int, _ length: Int = 4, _ big: Bool = false) throws -> UInt64 {
            guard offset >= 0, offset <= bytes.count, length <= bytes.count - offset else { throw BuildToolError("Truncated Mach-O") }
            let slice = Array(bytes[offset..<(offset + length)])
            return (big ? slice : Array(slice.reversed())).reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        }
        var offset = 0, size = bytes.count
        let magic = try word(0, 4, true)
        if magic == 0xcafebabe || magic == 0xcafebabf {
            let count = try word(4, 4, true), width = magic == 0xcafebabe ? 20 : 32
            guard count > 0, count <= 16, 8 + Int(count) * width <= bytes.count else { throw BuildToolError("Invalid universal Mach-O") }
            var found = false
            for i in 0..<Int(count) {
                let base = 8 + i * width
                if try word(base, 4, true) != cpu { continue }
                let o = try word(base + 8, width == 20 ? 4 : 8, true)
                let s = try word(base + (width == 20 ? 12 : 16), width == 20 ? 4 : 8, true)
                guard o <= UInt64(bytes.count), s <= UInt64(bytes.count) - o else { throw BuildToolError("Truncated Mach-O slice") }
                offset = Int(o); size = Int(s); found = true; break
            }
            guard found else { throw BuildToolError("Required architecture absent") }
        }
        guard size >= 32, try word(offset) == 0xfeedfacf, try word(offset + 4) == cpu, try word(offset + 12) == 6 else { throw BuildToolError("Expected a 64-bit Mach-O dylib") }
        let count = try word(offset + 16), commandBytes = try word(offset + 20)
        guard commandBytes <= UInt64(size - 32) else { throw BuildToolError("Invalid Mach-O command region") }
        var cursor = 0
        for _ in 0..<count {
            if cursor + 8 > Int(commandBytes) { break }
            let command = try word(offset + 32 + cursor), length = try word(offset + 36 + cursor)
            guard length >= 8, length <= commandBytes - UInt64(cursor) else { break }
            if command == 0x1b && length == 24 { return Array(bytes[(offset + 40 + cursor)..<(offset + 56 + cursor)]) }
            cursor += Int(length)
        }
        throw BuildToolError("Mach-O slice has no LC_UUID")
    }
}
