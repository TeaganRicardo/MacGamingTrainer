import Foundation
import CoreFoundation

/// Source-tree build validation extends the same metadata contract compiled into Core.
typealias MGTBuildManifest = MGTModuleManifestContract

/// Source roots shared by the production recipes and the CI producer plan.
/// Keep recipe facts here, not a separate CI-specific list of game IDs.
extension MGTProductInputPaths {
    static let coreSources = "Sources/Core"
    static let appSources = ["Sources/App.swift", "Sources/ProductMigrations.swift"]
    static let mailboxHeaders = "Native/CommandMailbox"
    static let macWorkerHeaders = mailboxHeaders + "/SwiftClient"
    static let linuxWorkerHeaders = "Native/LinuxWorker"
    static let timeWarpSources = "Native/ProcessTimeWarp"
    static let timeWarpLibrary: [String: Any] = [
        "source": "ProcessTimeWarp.c", "extraSources": ["vendor/fishhook/fishhook.c"],
        "includeDirectories": ["vendor/fishhook"], "frameworks": ["QuartzCore"],
        "filename": "libMGTTimeWarp.dylib",
        "license": ["source": "vendor/fishhook/LICENSE", "destination": "LICENSE.fishhook"],
    ]
}

extension MGTModuleManifestContract {
    static let swiftPattern = "[A-Za-z_][A-Za-z0-9_]*"
    static let macPattern = "[0-9]{1,2}(?:\\.[0-9]{1,2}){1,2}"
    static let fm = FileManager.default

    static func json(_ path: URL) throws -> Object {
        try object(decodeJSON(Data(contentsOf: path)), path.path)
    }
    static func decodeJSON(_ data: Data) throws -> Any {
        try MGTMetadataJSON.decode(data)
    }
    static func validateProductSchema(_ raw: Object) throws {
        // Python's json number/boolean comparison to 1 is exact, not integer truncation.
        try check((raw["schemaVersion"] as? NSNumber)?.doubleValue == 1, "app.json schemaVersion must be 1.")
    }
    static func within(_ child: URL, _ parent: URL) -> Bool {
        child.resolvingSymlinksInPath().standardizedFileURL.path.hasPrefix(parent.resolvingSymlinksInPath().standardizedFileURL.path + "/")
    }
    static func resolved(_ base: URL, _ value: Any?, _ field: String, directory: Bool = false) throws -> URL {
        let rel = try relative(value, field)
        let path = base.appendingPathComponent(rel).resolvingSymlinksInPath().standardizedFileURL
        var isDir: ObjCBool = false
        try check(within(path, base) && fm.fileExists(atPath: path.path, isDirectory: &isDir) && isDir.boolValue == directory, "\(field) must exist inside its module.")
        return path
    }
    static func repoRelative(_ path: URL, _ root: URL) -> String {
        String(path.path.dropFirst(root.path.count + 1))
    }
    static func arches(_ value: Any?, _ field: String, nonempty: Bool = false) throws -> [String] {
        let values = try array(value, field, defaultEmpty: !nonempty)
        guard let result = values as? [String] else { throw MGTManifestError("\(field) must contain unique arm64/x86_64 values.") }
        try check((!nonempty || !result.isEmpty) && Set(result).count == result.count && result.allSatisfy { ["arm64", "x86_64"].contains($0) }, "\(field) must contain unique arm64/x86_64 values.")
        return result
    }
    static func version(_ value: Any?, _ field: String) throws -> String {
        let result = try string(value, field)
        try check(matches(result, macPattern), "\(field) must be a macOS version.")
        return result
    }
    /// A bundled frontend owns its legacy build platform; a pure source pack
    /// owns the Worker platform directly. There cannot be two declarations.
    /// Missing architectures mean the native build host, as before.
    struct WorkerPlatform {
        let minimumMacOS: String
        let architectures: [String]

        func resolvedMinimum(_ requested: String?) throws -> String {
            if let requested, !requested.isEmpty { return try MGTBuildManifest.version(requested, "minimum-macos") }
            return minimumMacOS
        }

        func resolvedArchitectures(_ requested: [String]) throws -> [String] {
            #if arch(arm64)
            let host = "arm64"
            #else
            let host = "x86_64"
            #endif
            let selected = requested.isEmpty ? (architectures.isEmpty ? [host] : architectures) : requested
            return try MGTBuildManifest.arches(selected, "Worker architectures", nonempty: true)
        }
    }

    static func workerPlatform(_ raw: Object) throws -> WorkerPlatform {
        let requirements = try object(raw["buildRequirements"] ?? Object(), "buildRequirements")
        let owner: Object, name: String
        if let frontend = raw["frontend"] {
            try check(requirements["minimumMacOS"] == nil && requirements["architectures"] == nil,
                      "Worker platform cannot be declared in both frontend and buildRequirements.")
            owner = try object(frontend, "frontend"); name = "frontend"
        } else {
            owner = requirements; name = "buildRequirements"
        }
        return WorkerPlatform(minimumMacOS: try version(owner["minimumMacOS"] ?? "26.0", name + ".minimumMacOS"),
                              architectures: try arches(owner["architectures"], name + ".architectures"))
    }

    static func app(_ raw: Object, id: String, displayName: String, executable: String) throws -> Object {
        let a = try object(raw["app"] ?? Object(), "app")
        try check(a["executable"] == nil, "app.executable is owned by Info.plist CFBundleExecutable.")
        let bundle = try string(a["bundleIdentifier"] ?? "com.gao.macgamingtrainer.\(id.replacingOccurrences(of: "_", with: "-"))", "app.bundleIdentifier")
        try check(matches(bundle, "[A-Za-z0-9-]+(?:\\.[A-Za-z0-9-]+)+"), "app.bundleIdentifier must be a reverse-DNS identifier.")
        let cleaned = trimmed(String(displayName.unicodeScalars.map { "/:".unicodeScalars.contains($0) || $0.value < 32 ? "-" : String($0) }.joined().prefix(80)))
        let name = try string(a["displayName"] ?? "Mac Gaming Trainer - \(cleaned.isEmpty ? id : cleaned)", "app.displayName")
        try safeFilename(name, "app.displayName")
        return ["bundleIdentifier": bundle, "displayName": trimmed(name), "executable": executable]
    }
    static func safeFilename(_ value: String, _ field: String) throws {
        try check(!trimmed(value).isEmpty && ![".", ".."].contains(trimmed(value)) && !value.contains(where: { "/:\\".contains($0) }) && !value.unicodeScalars.contains(where: { $0.value < 32 }), "\(field) must be a safe non-empty filename.")
    }
    static func resourceSource(_ value: Any?, build: Object?) throws -> String {
        let s = try string(value, "appResources.source")
        let prefix = "@supportedBuild/"
        if s.hasPrefix(prefix) {
            return try relative(build?["referenceDirectory"], "supportedBuild.referenceDirectory") + "/" + relative(String(s.dropFirst(prefix.count)), "supported resource")
        }
        return try relative(s, "appResources.source")
    }
    static func folded(_ value: String) -> String {
        value.precomposedStringWithCanonicalMapping.folding(options: [.caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }
    static func validateDestinations(_ paths: [String]) throws {
        var owners: [String: String] = [:]
        var directories: [String: String] = [:]
        for path in paths {
            let key = folded(path)
            try check(owners[key] == nil, "Packaged module path conflict: \(path).")
            let parts = path.split(separator: "/").map(String.init)
            try check(!parts.contains { ["__pycache__", ".ds_store"].contains(folded($0)) }, "Reserved packaged module path: \(path).")
            for count in 1..<parts.count {
                let parent = parts.prefix(count).joined(separator: "/"), pkey = folded(parent)
                try check(directories[pkey] == nil || directories[pkey] == parent, "Packaged module directory spelling conflict: \(parent).")
                directories[pkey] = parent
            }
            owners[key] = path
        }
        for key in owners.keys {
            let p = key.split(separator: "/")
            for count in 1..<p.count { try check(owners[p.prefix(count).joined(separator: "/")] == nil, "Overlapping packaged module path: \(key).") }
        }
    }
    static func discoverModuleIDs(root input: URL) throws -> [String] {
        let root = input.resolvingSymlinksInPath().standardizedFileURL
        let modules = root.appendingPathComponent("Modules")
        var directory: ObjCBool = false
        try check(fm.fileExists(atPath: modules.path, isDirectory: &directory) && directory.boolValue,
                  "Module directory is missing: \(modules.path)")
        // Use relative enumerator names so framework aliases (/private/tmp vs /tmp)
        // cannot be mistaken for an extra level of module nesting.
        let entries = fm.enumerator(atPath: modules.path)
        var ids = [String]()
        while let entry = entries?.nextObject() as? String {
            let parts = entry.split(separator: "/")
            if parts.last != "module.json" { continue }
            let path = modules.appendingPathComponent(entry)
            try check(path.path == path.resolvingSymlinksInPath().path,
                      "\(path.path): module manifest path must not use symlinks")
            try check(parts.count == 2, "\(path.path): module manifest must live directly under Modules/<id>/")
            let id = try string(json(path)["id"], "id")
            try check(matches(id, idPattern) && parts[0] == id,
                      "\(path.path): module id must match its directory")
            ids.append(id)
        }
        try check(!ids.isEmpty, "No game module manifests found.")
        return ids.sorted()
    }
    static func appExecutable(_ root: URL) throws -> String {
        let plist = try object(PropertyListSerialization.propertyList(from: Data(contentsOf: root.appendingPathComponent("Info.plist")), format: nil), "Info.plist")
        try check(Set(plist.keys).isDisjoint(with: ["CFBundleDisplayName", "CFBundleName", "CFBundleIdentifier", "LSMinimumSystemVersion"]), "Info.plist declares build-owned keys.")
        let executable = try string(plist["CFBundleExecutable"], "CFBundleExecutable")
        try safeFilename(executable, "CFBundleExecutable")
        return executable
    }
    static func loadModule(root input: URL, id: String) throws -> Object {
        let root = input.resolvingSymlinksInPath().standardizedFileURL
        try check(matches(id, idPattern), "Invalid game module id: \(id)")
        let module = root.appendingPathComponent("Modules/\(id)")
        let path = module.appendingPathComponent("module.json")
        try check(path.path == path.resolvingSymlinksInPath().path, "Module manifest path must not use symlinks.")
        let raw = try json(path)
        var result = try publicMetadata(raw: raw)
        try check(result["id"] as? String == id, "Module id must match its directory.")
        let executable = try appExecutable(root)
        let platform = try workerPlatform(raw)
        var defaultEnum = "PackCommand"
        if let frontend = raw["frontend"] {
            let f = try object(frontend, "frontend")
            let source = try resolved(module, f["sourceDirectory"], "frontend.sourceDirectory", directory: true)
            let swift = try string(f["swiftModule"], "frontend.swiftModule"), type = try string(f["moduleType"], "frontend.moduleType")
            try check(matches(swift, swiftPattern) && matches(type, swiftPattern) && swift != type && !["trainercore", "trainerapp"].contains(swift.lowercased()), "Invalid or reserved frontend Swift module/type.")
            _ = try version(f["minimumMacOS"], "frontend.minimumMacOS")
            result["frontend"] = ["sourceDirectory": repoRelative(source, root), "swiftModule": swift, "moduleType": type, "architectures": platform.architectures, "minimumMacOS": platform.minimumMacOS]
            defaultEnum = swift + "Command"
        } else {
            try check(try hostCapabilities(raw: raw) != nil && raw["commandContract"] != nil,
                      "A module without a frontend must declare hostCapabilities and commandContract for a standalone pack.")
        }
        result["app"] = try app(raw, id: id, displayName: result["displayName"] as! String, executable: executable)
        let req = try object(raw["buildRequirements"], "buildRequirements")
        try check(try bool(req["swiftWorker"], false, "swiftWorker"), "buildRequirements.swiftWorker must be true.")
        try check(req["lldbPython"] == nil, "buildRequirements.lldbPython is no longer supported.")
        let debug = try bool(req["debuggerEntitlement"], false, "debuggerEntitlement")
        let timewarp = try bool(req["processTimeWarp"], false, "processTimeWarp")
        let entitlement = try string(req["entitlements"] ?? "", "entitlements")
        try check(!debug || !entitlement.isEmpty, "debuggerEntitlement requires an entitlements file.")
        var buildReq: Object = ["swiftWorker": true, "debuggerEntitlement": debug, "processTimeWarp": timewarp, "entitlements": entitlement.isEmpty ? "" : try repoRelative(resolved(module, entitlement, "entitlements"), root)]
        if raw["frontend"] == nil {
            buildReq["architectures"] = platform.architectures
            buildReq["minimumMacOS"] = platform.minimumMacOS
        }
        var prereqs = Set<String>()
        for item in try array(req["testPrerequisites"], "testPrerequisites") {
            let name = try string(item, "testPrerequisite")
            try check(matches(name, "[a-z0-9_][a-z0-9_-]*") && prereqs.insert(name).inserted && fm.fileExists(atPath: root.appendingPathComponent("Tools/ci_prerequisites/\(name).sh").path), "Invalid test prerequisite: \(name).")
        }
        let supported = raw["supportedBuild"] as? Object
        var resources: [Object] = [], destinations = ["module.json"], resourceSources: [String: String] = [:]
        for item in try array(raw["appResources"], "appResources") {
            let r = try object(item, "appResource")
            try check(Set(r.keys) == ["source", "destination"], "appResource must contain exactly source and destination.")
            let source = try resourceSource(r["source"], build: supported), destination = try relative(r["destination"], "resource destination")
            let path = try resolved(module, source, "appResource source")
            resources.append(["source": repoRelative(path, root), "destination": destination])
            destinations.append(destination); resourceSources[destination] = source
        }
        var lua: [String] = []
        for item in try array(req["luaScripts"], "luaScripts") {
            let rel = try relative(item, "luaScripts")
            try check(rel.hasSuffix(".lua") && !lua.contains(rel), "luaScripts must contain unique Lua destinations.")
            guard let source = resourceSources[rel] else { throw MGTManifestError("Lua script must name an appResources destination.") }
            let file = module.appendingPathComponent(source)
            try check(file.path == file.resolvingSymlinksInPath().path && file.pathExtension == "lua" && !source.split(separator: "/").contains("__pycache__"), "Lua resource must be a tracked Lua build input.")
            try check(try tracked(root: root, path: repoRelative(file, root)), "Lua resource must be a tracked Lua build input.")
            lua.append(rel)
        }
        if !lua.isEmpty { buildReq["luaScripts"] = lua }
        let natives = try normalizedNativeLibraries(raw, module: module)
        let nativePaths = nativeResourceDestinations(natives, processTimeWarp: timewarp)
        destinations += nativePaths
        try validateDestinations(destinations)
        if let c = raw["commandContract"] {
            let c = try object(c, "commandContract")
            try check(Set(c.keys).isSubset(of: ["metadata", "enumName", "defaultTimeoutSeconds", "portableNumericTest", "sharedNumericEditorInventory"]) && c["metadata"] as? String == "commands.json", "Invalid commandContract fields.")
            let e = try string(c["enumName"] ?? defaultEnum, "enumName")
            let n = c["defaultTimeoutSeconds"] as? NSNumber ?? (c["defaultTimeoutSeconds"] == nil ? NSNumber(value: 6.0) : NSNumber(value: Double.nan))
            try check(matches(e, swiftPattern) && CFGetTypeID(n) != CFBooleanGetTypeID() && isValidCommandTimeout(n.doubleValue), "Invalid commandContract enum or timeout.")
            if let p = c["portableNumericTest"], !(p is NSNull) { try check(matches(try string(p, "portableNumericTest"), "test_[A-Za-z0-9_]+\\.py"), "Invalid portableNumericTest.") }
            result["commandContract"] = ["metadata": "commands.json", "enumName": e, "defaultTimeoutSeconds": n.doubleValue]
        }
        try validateSupportedBuild(raw, module: module)
        if let b = raw["supportedBuild"] { result["supportedBuild"] = b }
        if let capabilities = try hostCapabilities(raw: raw) {
            if let icon = capabilities["sidebarIconResource"] as? String {
                try check(resourceSources[icon] != nil, "hostCapabilities.sidebarIconResource must name an appResources destination.")
            }
            if let workbench = capabilities["workbench"] as? String {
                try check(resourceSources[workbench] != nil, "hostCapabilities.workbench must name an appResources destination.")
            }
            try validateResidentResources(capabilities, resources: Set(resourceSources.keys).union(nativePaths))
            result["hostCapabilities"] = capabilities
        }
        result["hostProtocolVersion"] = hostProtocolVersion
        result["moduleDirectory"] = "Modules/\(id)"; result["manifestPath"] = "Modules/\(id)/module.json"
        result["appResources"] = resources; result["nativeLibraries"] = natives; result["buildRequirements"] = buildReq
        return result
    }
    // Both standalone pack and bundled product builds accept the same source
    // declarations. BuildNative's extra internal helper inputs are not a
    // supported module manifest surface.
    static func normalizedNativeLibraries(_ raw: Object, module: URL) throws -> [Object] {
        var natives: [Object] = [], nativeNames = Set<String>()
        for item in try array(raw["nativeLibraries"], "nativeLibraries") {
            let lib = try object(item, "nativeLibrary")
            try check(Set(lib.keys).isSuperset(of: ["source", "filename"]) && Set(lib.keys).isSubset(of: ["source", "filename", "architectures"]), "Invalid nativeLibrary fields.")
            let src = try relative(lib["source"], "native source"), name = try string(lib["filename"], "native filename")
            let file = try resolved(module, src, "native source")
            try check(file.pathExtension == "c" && matches(name, "lib[A-Za-z0-9_]+\\.dylib") && nativeNames.insert(name).inserted, "Invalid native library source or filename.")
            let arch = try arches(lib["architectures"], "native architectures")
            var out: Object = ["source": try string(lib["source"], "native source"), "filename": name]
            if !arch.isEmpty { out["architectures"] = arch }
            natives.append(out)
        }
        return natives
    }
    static func validateResidentResources(_ capabilities: Object, resources: Set<String>) throws {
        let paths = capabilities["residentResources"] as? [String] ?? []
        let distinct = Set(paths)
        try check(distinct.count == paths.count && distinct.isSubset(of: resources),
                  "hostCapabilities.residentResources must name declared resources once.")
    }

    /// Runtime paths produced by the module native build, shared by the
    /// standalone builder and manifest emitter. They remain ordinary hashed
    /// resources; Core does not need to know any module's library names.
    static func nativeResourceDestinations(_ libraries: [Object], processTimeWarp: Bool) -> [String] {
        var paths = libraries.map { "native/" + ($0["filename"] as! String) }
        if processTimeWarp { paths += ["native/libMGTTimeWarp.dylib", "native/LICENSE.fishhook"] }
        return paths
    }

    static func tracked(root: URL, path: String) throws -> Bool {
        if !fm.fileExists(atPath: root.appendingPathComponent(".git").path) { return true }
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/env"); p.arguments = ["git", "-C", root.path, "ls-files", "--error-unmatch", "--", path]
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        try p.run(); p.waitUntilExit(); return p.terminationStatus == 0
    }

    /// The signed App contains Core and its entry point. Packs bring their own
    /// Workers and UI declarations when installed, never a Swift frontend.
    static func requireCoreApp(_ selection: Object) throws -> [Object] {
        try check(selection["id"] as? String == "core-only" && selection["pythonModuleIDs"] == nil,
                  "Expected a Core-only App selection.")
        for key in ["moduleIDs", "swiftWorkerIDs", "modules", "appResources"] {
            try check((selection[key] as? [Any])?.isEmpty == true, "Invalid core-only inventory: \(key)")
        }
        let requirements = try object(selection["buildRequirements"], "buildRequirements")
        let timeWarp = try bool(requirements["processTimeWarp"], true, "processTimeWarp")
        let debugger = try bool(requirements["debuggerEntitlement"], true, "debuggerEntitlement")
        try check(!timeWarp && !debugger && (requirements["entitlements"] as? [String])?.isEmpty == true,
                  "Invalid core-only build requirements")
        let frontend = try object(selection["frontend"], "frontend")
        _ = try arches(frontend["architectures"], "core-only architectures", nonempty: true)
        _ = try version(frontend["minimumMacOS"], "core-only minimumMacOS")
        let swift = try object(frontend["swift"], "frontend.swift")
        let layout = swift["modules"] as? [Object] ?? []
        func matches(_ item: Object, _ name: String, _ role: String, _ inputs: [String], _ dependencies: [String]) -> Bool {
            item.count == 4 && item["name"] as? String == name && item["role"] as? String == role &&
                item["sources"] as? [String] == inputs && item["dependencies"] as? [String] == dependencies
        }
        guard layout.count == 2, swift["packageName"] as? String == "MacGamingTrainer",
              matches(layout[0], "TrainerCore", "core", [MGTProductInputPaths.coreSources], []),
              matches(layout[1], "TrainerApp", "app", MGTProductInputPaths.appSources, ["TrainerCore"])
        else { throw MGTManifestError("Invalid core-only frontend layout") }
        return layout
    }

    static func validateSwiftOwnership(_ layout: [Object], root: URL) throws {
        var names = Set<String>(), paths: [(String, URL)] = []
        for module in layout {
            let name = try string(module["name"], "Swift module name")
            try check(matches(name, swiftPattern) && names.insert(folded(name)).inserted,
                      "Invalid or duplicate Swift module name: \(name).")
            for relative in try array(module["sources"], "Swift module sources") {
                let rel = try string(relative, "Swift source")
                let path = root.appendingPathComponent(rel).resolvingSymlinksInPath()
                try check(within(path, root), "Swift source outside checkout.")
                for (owner, other) in paths {
                    try check(owner == name || !(path == other || within(path, other) || within(other, path)),
                              "Overlapping Swift source ownership.")
                }
                paths.append((name, path))
            }
        }
    }

    static func normalizedSelection(root input: URL, selection: String = "all", swiftWorker: String? = nil) throws -> Object {
        let root = input.resolvingSymlinksInPath().standardizedFileURL
        let product = ["all", "--all", ":core"].contains(selection) || selection.contains(",")
        let raw = product ? try json(root.appendingPathComponent("app.json")) : Object()
        if product { try validateProductSchema(raw) }
        let ids: [String]
        if selection == ":core" { ids = [] }
        else if selection.contains(",") { ids = selection.components(separatedBy: ",") }
        else if product { guard let v = raw["modules"] as? [String] else { throw MGTManifestError("app.json modules must be an array of unique game IDs.") }; ids = v }
        else { ids = [selection] }
        // An empty bundled product is the one Core-only selection. Explicit
        // diagnostic/list selections must still name actual modules.
        try check((product && !selection.contains(",") || !ids.isEmpty) && Set(ids).count == ids.count,
                  "Selection modules must be unique.")
        let modules = try ids.map { try loadModule(root: root, id: $0) }
        if let swiftWorker { try check(ids.contains(swiftWorker), "Swift worker is not in the selected App: \(swiftWorker)") }
        let fronts = try modules.map { module -> Object in
            guard let frontend = module["frontend"] as? Object else {
                throw MGTManifestError("\(module["id"]!): standalone pack has no bundled App frontend.")
            }
            return frontend
        }
        let gameNames = fronts.map { $0["swiftModule"] as! String }, types = fronts.map { $0["moduleType"] as! String }, dirs = fronts.map { $0["sourceDirectory"] as! String }
        try check(Set(gameNames.map { $0.lowercased() }).count == gameNames.count, "Duplicate Swift module name.")
        try check(Set(types).count == types.count && Set(dirs).count == dirs.count, "Product modules must have distinct frontend types and directories.")
        var layout: [Object] = [["name": "TrainerCore", "role": "core", "sources": [MGTProductInputPaths.coreSources], "dependencies": [String]()]]
        for (i, id) in ids.enumerated() { layout.append(["name": gameNames[i], "role": "game", "gameID": id, "sources": [dirs[i]], "dependencies": ["TrainerCore"]]) }
        layout.append(["name": "TrainerApp", "role": "app", "sources": MGTProductInputPaths.appSources, "dependencies": ["TrainerCore"] + gameNames])
        try validateSwiftOwnership(layout, root: root)
        let application = product ? try app(raw, id: "product", displayName: "Product", executable: appExecutable(root)) : modules[0]["app"] as! Object
        var minimum = product ? try version(raw["minimumMacOS"], "app.json minimumMacOS") : fronts[0]["minimumMacOS"] as! String
        for f in fronts {
            let candidate = f["minimumMacOS"] as! String
            let lhs = minimum.split(separator: ".").map { Int($0)! }, rhs = candidate.split(separator: ".").map { Int($0)! }
            if lhs.lexicographicallyPrecedes(rhs) { minimum = candidate }
        }
        var architectures = product ? try arches(raw["architectures"], "app.json architectures", nonempty: true) : fronts[0]["architectures"] as! [String]
        if architectures.isEmpty {
            #if arch(arm64)
            architectures = ["arm64"]
            #else
            architectures = ["x86_64"]
            #endif
        }
        var resources: [Object] = [], entitlements: [String] = [], debug = false, timewarp = false
        for m in modules {
            let req = m["buildRequirements"] as! Object
            debug = debug || req["debuggerEntitlement"] as! Bool; timewarp = timewarp || req["processTimeWarp"] as! Bool
            let ent = req["entitlements"] as! String
            if !ent.isEmpty && !entitlements.contains(ent) { entitlements.append(ent) }
            for r in m["appResources"] as! [Object] { resources.append(["source": r["source"]!, "destination": "Modules/\(m["id"]!)/\(r["destination"]!)"]) }
        }
        return ["id": ids.isEmpty ? "core-only" : product ? "all" : ids[0], "moduleIDs": ids, "swiftWorkerIDs": ids, "modules": modules, "app": application, "frontend": ["architectures": architectures, "minimumMacOS": minimum, "swift": ["packageName": "MacGamingTrainer", "modules": layout]], "buildRequirements": ["processTimeWarp": timewarp, "debuggerEntitlement": debug, "entitlements": entitlements], "appResources": resources]
    }
}
