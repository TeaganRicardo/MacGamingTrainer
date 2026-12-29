import Foundation

/// Read the two committed source trees, not an inferred dependency graph from
/// filenames. The union captures consumers of deleted and renamed inputs.
private final class ProductTree {
    struct Entry { let mode: String; let object: String }
    unowned let router: Router
    let files: [String: Entry]
    private var contents: [String: String] = [:]

    init(_ router: Router, ref: String) throws {
        self.router = router
        let sha = try router.git("rev-parse", "--verify", "--end-of-options", "\(ref)^{commit}")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let rows = try router.git("ls-tree", "-r", "-z", "--full-tree", sha).split(separator: "\0")
        var result: [String: Entry] = [:]
        for row in rows {
            guard let tab = row.firstIndex(of: "\t") else { throw RoutingFailure("invalid producer source tree") }
            let fields = row[..<tab].split(separator: " ")
            let path = String(row[row.index(after: tab)...])
            guard fields.count == 3, result[path] == nil else { throw RoutingFailure("invalid producer source path") }
            result[path] = Entry(mode: String(fields[0]), object: String(fields[2]))
        }
        files = result
    }

    /// One git process reads the known native source blobs in the tree.
    /// Headers outside the usual roots remain demand-loaded by exact object.
    func preloadNativeSources() throws {
        let paths = files.keys.filter { path in
            let native = path.hasPrefix("Native/") || path.hasPrefix("Modules/") && path.contains("/native/")
            let source = ["c", "h", "cc", "hh", "cpp", "hpp", "m", "mm", "inc", "modulemap"]
                .contains(URL(fileURLWithPath: path).pathExtension)
            return native && source || path.hasPrefix("Modules/") && path.hasSuffix("/module.json")
        }
        try preload(paths)
    }

    /// Static capability discovery shares this exact committed blob reader.
    /// One batch for module manifests and one for their declared workbenches.
    func preload(_ paths: [String]) throws {
        let candidates = Dictionary(uniqueKeysWithValues: Set(paths).compactMap { path -> (String, Entry)? in
            guard let entry = files[path], ["100644", "100755"].contains(entry.mode),
                  contents[path] == nil else { return nil }
            return (path, entry)
        })
        let objects = Set(candidates.values.map(\.object)).sorted()
        guard !objects.isEmpty else { return }
        let data = try router.command(["git", "cat-file", "--batch"], input: Data(objects.map { $0 + "\n" }.joined().utf8))
        var offset = data.startIndex, blobs: [String: String] = [:]
        for object in objects {
            guard offset < data.endIndex, let end = data[offset...].firstIndex(of: 10) else {
                throw RoutingFailure("missing tracked producer blob")
            }
            let header = String(decoding: data[offset..<end], as: UTF8.self).split(separator: " ")
            guard header.count == 3, header[0] == object, header[1] == "blob",
                  let size = Int(header[2]), size >= 0, size < data.endIndex - end - 1,
                  data[end + size + 1] == 10 else { throw RoutingFailure("malformed tracked producer blob") }
            if let text = String(data: data[(end + 1)..<(end + size + 1)], encoding: .utf8) { blobs[object] = text }
            offset = end + size + 2
        }
        guard offset == data.endIndex else { throw RoutingFailure("unexpected producer blob content") }
        for (path, entry) in candidates { contents[path] = blobs[entry.object] }
    }

    func read(_ path: String, symlink: Bool = false) throws -> String {
        guard let entry = files[path], symlink ? entry.mode == "120000" : ["100644", "100755"].contains(entry.mode)
            else { throw RoutingFailure("unsupported producer source \(path)") }
        if let value = contents[path] { return value }
        let result = try router.git("cat-file", "blob", entry.object)
        contents[path] = result
        return result
    }

    static func resolve(_ path: String, from directory: String) throws -> String {
        guard !path.hasPrefix("/"), !path.contains("\\"), !path.contains("\0") else {
            throw RoutingFailure("native include escapes source tree: \(path)")
        }
        var parts = directory.split(separator: "/").map(String.init)
        for part in path.split(separator: "/") {
            if part == "." { continue }
            if part == ".." {
                guard !parts.isEmpty else { throw RoutingFailure("native include escapes source tree: \(path)") }
                parts.removeLast()
            } else { parts.append(String(part)) }
        }
        return parts.joined(separator: "/")
    }

    static func parent(_ path: String) -> String {
        path.split(separator: "/").dropLast().joined(separator: "/")
    }

    /// BuildSupport compiles its top-level *.swift files for both products.
    /// Resolve the existing source symlinks so future edits to their targets
    /// cannot be mistaken for private Core UI.
    func sharedToolInputs() throws -> Set<String> {
        var result = Set<String>()
        for (path, entry) in files where Self.parent(path) == "Tools/BuildSupport" && path.hasSuffix(".swift") {
            var current = path, mode = entry.mode
            var seen = Set<String>()
            while mode == "120000" {
                guard seen.insert(current).inserted else { throw RoutingFailure("cyclic build source symlink") }
                current = try Self.resolve(read(current, symlink: true), from: Self.parent(current))
                guard let next = files[current] else { throw RoutingFailure("missing build source symlink target") }
                mode = next.mode
            }
            guard ["100644", "100755"].contains(mode) else { throw RoutingFailure("unsupported build source \(current)") }
            result.insert(current)
        }
        return result
    }

    // Includes in a closed source graph are followed across all conditional
    // branches (arm64/x86_64 and macro variants). An unsupported computed
    // include or missing quoted header is uncertainty, never proof of absence.
    private static let includeDirective = try! NSRegularExpression(pattern: #"(?m)^\s*#\s*(include(?:_next)?|import)\b([^\r\n]*)"#)
    private static let literalInclude = try! NSRegularExpression(pattern: #"^\s*(?:"([^"\r\n]+)"|<([^>\r\n]+)>)\s*$"#)
    private static let moduleHeader = try! NSRegularExpression(pattern: #"\b(?:umbrella\s+)?header\s+"([^"]+)""#)

    private static func cleaned(_ source: String) throws -> String {
        // C translation phases splice lines and replace comments with
        // whitespace, preserving physical newlines and quoted literals.
        var bytes = Array(source.replacingOccurrences(of: #"\\\r?\n"#, with: "", options: .regularExpression).utf8)
        var i = 0, quote: UInt8 = 0
        while i < bytes.count {
            let byte = bytes[i]
            if quote != 0 {
                if byte == 92 { i += 2; continue }
                if byte == quote { quote = 0 }
                i += 1; continue
            }
            if byte == 34 || byte == 39 { quote = byte; i += 1; continue }
            guard byte == 47, i + 1 < bytes.count else { i += 1; continue }
            if bytes[i + 1] == 47 {
                while i < bytes.count && bytes[i] != 10 { bytes[i] = 32; i += 1 }
            } else if bytes[i + 1] == 42 {
                bytes[i] = 32; bytes[i + 1] = 32; i += 2
                while i + 1 < bytes.count && !(bytes[i] == 42 && bytes[i + 1] == 47) {
                    if bytes[i] != 10 && bytes[i] != 13 { bytes[i] = 32 }
                    i += 1
                }
                guard i + 1 < bytes.count else { throw RoutingFailure("unterminated native source comment") }
                bytes[i] = 32; bytes[i + 1] = 32; i += 2
            } else { i += 1 }
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    func nativeClosure(roots: [String], includeDirectories: [String], generated: Set<String> = []) throws -> Set<String> {
        var found = Set<String>(), pending = roots
        while let path = pending.popLast() {
            guard found.insert(path).inserted else { continue }
            let source = try Self.cleaned(read(path))
            guard !source.contains("__has_include"), !source.contains("??="), !source.contains("%:include") else {
                throw RoutingFailure("conditional native include lookup in \(path)")
            }
            let text = source as NSString
            for directive in Self.includeDirective.matches(in: source, range: NSRange(location: 0, length: text.length)) {
                let kind = text.substring(with: directive.range(at: 1))
                let tail = text.substring(with: directive.range(at: 2))
                let tailText = tail as NSString
                guard kind != "include_next",
                      let literal = Self.literalInclude.firstMatch(in: tail, range: NSRange(location: 0, length: tailText.length))
                    else { throw RoutingFailure("dynamic native include in \(path)") }
                let quoted = literal.range(at: 1).location != NSNotFound
                let name = tailText.substring(with: literal.range(at: quoted ? 1 : 2))
                let directories = (quoted ? [Self.parent(path)] : []) + includeDirectories
                let candidates = try directories.map { try Self.resolve(name, from: $0) }
                if let input = candidates.first(where: { files[$0] != nil }) {
                    pending.append(input)
                } else if quoted && !generated.contains(name) {
                    throw RoutingFailure("unresolved native source include \(name) in \(path)")
                }
                // An angle-bracket include not in the source search directories
                // belongs to the toolchain SDK, whose identity is separate.
            }
        }
        return found
    }

    func workerHeaders() throws -> Set<String> {
        let directory = MGTProductInputPaths.macWorkerHeaders
        let map = directory + "/module.modulemap"
        guard files[map] != nil else {
            if files.keys.contains(where: { $0.hasPrefix(directory + "/") }) {
                throw RoutingFailure("missing SwiftClient module map")
            }
            // Older/test source trees can have no mailbox client at all.
            return []
        }
        let source = try Self.cleaned(read(map)), text = source as NSString
        let headers = try Self.moduleHeader.matches(in: source, range: NSRange(location: 0, length: text.length)).map {
            try Self.resolve(text.substring(with: $0.range(at: 1)), from: directory)
        }
        guard !headers.isEmpty, !source.contains("extern module"), !source.contains("umbrella \"") else {
            throw RoutingFailure("unsupported SwiftClient module map")
        }
        return try nativeClosure(roots: headers, includeDirectories: [directory]).union([map])
    }

    private func libraryInputs(_ raw: MGTBuildManifest.Object, directory: String, generated: Set<String>) throws -> Set<String> {
        let source = try MGTBuildManifest.relative(raw["source"], "native source")
        let sources = [source] + (try MGTBuildManifest.array(raw["extraSources"], "native extraSources").map {
            try MGTBuildManifest.relative($0, "native extraSource")
        })
        let includes = try MGTBuildManifest.array(raw["includeDirectories"], "native includeDirectories").map {
            directory + "/" + (try MGTBuildManifest.relative($0, "native includeDirectory"))
        } + [MGTProductInputPaths.mailboxHeaders]
        var result = try nativeClosure(roots: sources.map { directory + "/" + $0 }, includeDirectories: includes, generated: generated)
        if let license = raw["license"] {
            let declaration = try MGTBuildManifest.object(license, "native license")
            result.insert(directory + "/" + (try MGTBuildManifest.relative(declaration["source"], "license source")))
        }
        return result
    }

    /// The file-transform semantics live in Core, but the existing real
    /// mounted native journey belongs to Packs that actually declare it.
    /// Resolve the Workbench through its packaged resource destination, not
    /// a game name or a presumed filename.
    func workbenchPath(_ id: String) throws -> String? {
        let directory = "Modules/" + id
        let manifest = directory + "/module.json"
        guard files[manifest] != nil else { return nil }
        let raw = try MGTBuildManifest.object(MGTBuildManifest.decodeJSON(Data(read(manifest).utf8)), manifest)
        guard let capabilities = try MGTModuleManifestContract.hostCapabilities(raw: raw),
              let workbench = capabilities["workbench"] else {
            throw RoutingFailure("missing declared workbench for \(id)")
        }
        let destination = try MGTBuildManifest.relative(workbench, "workbench")
        let resources = try MGTBuildManifest.array(raw["appResources"], "appResources")
        let sources = try resources.compactMap { value -> String? in
            let row = try MGTBuildManifest.object(value, "appResources entry")
            guard try MGTBuildManifest.relative(row["destination"], "destination") == destination else { return nil }
            return try MGTBuildManifest.resourceSource(row["source"], build: raw["supportedBuild"] as? MGTBuildManifest.Object)
        }
        guard sources.count == 1 else { throw RoutingFailure("ambiguous workbench resource for \(id)") }
        return directory + "/" + sources[0]
    }

    func declaresFileTransform(_ id: String) throws -> Bool {
        guard let path = try workbenchPath(id) else { return false }
        let declaration = try MGTBuildManifest.object(MGTBuildManifest.decodeJSON(Data(read(path).utf8)), path)
        guard let management = declaration["management"] else { return false }
        return try MGTBuildManifest.object(management, "management")["fileTransform"] != nil
    }

    func nativePackInputs(_ id: String) throws -> Set<String> {
        let directory = "Modules/" + id
        let manifest = directory + "/module.json"
        guard files[manifest] != nil else { return [] }
        let raw = try MGTBuildManifest.object(MGTBuildManifest.decodeJSON(Data(read(manifest).utf8)), manifest)
        let requirements = try MGTBuildManifest.object(raw["buildRequirements"] ?? [:], "buildRequirements")
        let timeWarp = try MGTBuildManifest.bool(requirements["processTimeWarp"], false, "processTimeWarp")
        let libraries = try MGTBuildManifest.array(raw["nativeLibraries"], "nativeLibraries")
        var result = try workerHeaders()
        for library in libraries {
            let entry = try MGTBuildManifest.object(library, "native library")
            result.formUnion(try libraryInputs(entry, directory: directory,
                generated: timeWarp ? ["ProcessTimeWarpIdentity.h"] : []))
        }
        if timeWarp {
            let root = MGTProductInputPaths.timeWarpSources
            result.formUnion(try libraryInputs(MGTProductInputPaths.timeWarpLibrary, directory: root, generated: []))
            // BuildNative.sourceIdentity includes every C/header byte in that
            // helper tree in its install_name, even an unreferenced header.
            result.formUnion(files.keys.filter { $0.hasPrefix(root + "/") && ($0.hasSuffix(".c") || $0.hasSuffix(".h")) })
        }
        return result
    }
}

extension Router {
    /// Do not rebuild unchanged producers merely to exercise the existing
    /// native file-transform owner journey against changed shared Core code.
    /// Follow the actual capability across both committed declarations.
    func capabilityConsumerScopes(base: String, paths: [String]) throws -> Set<String> {
        let fileTransformInputs: Set<String> = [
            "Sources/Core/Pack/TrainerFileTransformWindow.swift",
            "Sources/Core/Pack/TrainerFileTransformEditor.swift",
            "Sources/Core/Input/TrainerFileTransformCatalog.swift",
        ]
        guard !fileTransformInputs.isDisjoint(with: paths) else { return [] }
        // When no module path changed, HEAD has the identical capability
        // declarations. Otherwise preserve old and new owners.
        let refs = paths.contains { $0.hasPrefix("Modules/") } ? [base, "HEAD"] : ["HEAD"]
        let trees = try refs.map { try ProductTree(self, ref: $0) }
        for tree in trees {
            try tree.preload(modules.map { "Modules/" + $0 + "/module.json" })
            try tree.preload(modules.compactMap { try? tree.workbenchPath($0) })
        }
        return Set(modules.filter { id in
            for tree in trees {
                // An incomplete/malformed declaration cannot prove absence
                // of this capability; retain that exact owner's tests.
                do { if try tree.declaresFileTransform(id) { return true } }
                catch { return true }
            }
            return false
        })
    }

    /// Which artifacts consume the changed source paths? Test ownership and
    /// mounted compatibility are distinct questions answered by the caller.
    func artifactProducers(base: String, paths: [String]) throws -> (app: Bool, packs: Set<String>) {
        var app = false, packs = Set<String>()
        var nativePaths = Set<String>(), corePaths = Set<String>()
        let inputs = MGTProductInputPaths.self
        for path in paths {
            if let id = owner(path) {
                packs.insert(id)
                // Independent modules normally do not share local headers;
                // nevertheless include any real cross-owner native consumer.
                if path.hasPrefix("Modules/\(id)/native/") ||
                    ["c", "h", "cc", "hh", "cpp", "hpp", "m", "mm", "inc"].contains(URL(fileURLWithPath: path).pathExtension) {
                    nativePaths.insert(path)
                }
            } else if path.hasPrefix(inputs.coreSources + "/") {
                app = true
                corePaths.insert(path)
                if inputs.workerCoreSources.contains(path) { packs.formUnion(modules) }
            } else if inputs.appSources.contains(path) || coreAppInput(path) ||
                        path.hasPrefix("Resources/Localization/") || path == "Tools/BuildSupport/AssetCatalog.swift" {
                app = true
            } else if path.hasPrefix(inputs.backendSources + "/") {
                packs.formUnion(modules)
            } else if path.hasPrefix(inputs.mailboxHeaders + "/") || path.hasPrefix(inputs.timeWarpSources + "/") {
                nativePaths.insert(path)
            } else if path == "Native/Package.swift" || path.hasPrefix(inputs.linuxWorkerHeaders + "/") {
                // Portable fixtures only, not an independently shipped Mach-O.
                continue
            } else {
                return (true, modules) // Unknown build input remains conservative.
            }
        }
        if !nativePaths.isEmpty || !corePaths.isEmpty {
            let old = try ProductTree(self, ref: base)
            let trees = base == "HEAD" ? [old] : try [old, ProductTree(self, ref: "HEAD")]
            if !nativePaths.isEmpty {
                for tree in trees { try tree.preloadNativeSources() }
            }
            if !corePaths.isEmpty && packs != modules {
                for tree in trees where !corePaths.isDisjoint(with: try tree.sharedToolInputs()) {
                    packs.formUnion(modules); break
                }
            }
            for id in modules.subtracting(packs) where !nativePaths.isEmpty {
                for tree in trees {
                    do {
                        if !nativePaths.isDisjoint(with: try tree.nativePackInputs(id)) {
                            packs.insert(id); break
                        }
                    } catch {
                        // The uncertainty belongs to this Pack's native recipe;
                        // do not speculate that a missing include is unrelated.
                        packs.insert(id); break
                    }
                }
            }
        }
        return (app, packs)
    }
}
