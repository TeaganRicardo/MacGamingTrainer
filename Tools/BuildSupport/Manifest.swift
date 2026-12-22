import Foundation
import CoreFoundation

struct MGTManifestError: Error, CustomStringConvertible {
    let description: String
    init(_ message: String) { description = message }
}

/// Build-time module declarations. The returned JSON is the existing packaging contract.
enum MGTBuildManifest {
    typealias Object = [String: Any]
    static let hostProtocolVersion = 6
    static let idPattern = "[a-z][a-z0-9_]{0,63}"
    static let swiftPattern = "[A-Za-z_][A-Za-z0-9_]*"
    static let macPattern = "[0-9]{1,2}(?:\\.[0-9]{1,2}){1,2}"
    static let fm = FileManager.default

    static func check(_ valid: Bool, _ message: String) throws {
        if !valid { throw MGTManifestError(message) }
    }
    static func matches(_ value: String, _ pattern: String) -> Bool {
        value.range(of: "\\A(?:" + pattern + ")\\z", options: .regularExpression) != nil
    }
    static func object(_ value: Any?, _ name: String) throws -> Object {
        guard let result = value as? Object else { throw MGTManifestError("\(name) must be an object.") }
        return result
    }
    static func string(_ value: Any?, _ name: String) throws -> String {
        guard let result = value as? String else { throw MGTManifestError("\(name) must be a string.") }
        return result
    }
    static func bool(_ value: Any?, _ fallback: Bool, _ name: String) throws -> Bool {
        guard let value else { return fallback }
        guard let n = value as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() else {
            throw MGTManifestError("\(name) must be boolean.")
        }
        return n.boolValue
    }
    static func array(_ value: Any?, _ name: String, defaultEmpty: Bool = true) throws -> [Any] {
        if value == nil && defaultEmpty { return [] }
        guard let result = value as? [Any] else { throw MGTManifestError("\(name) must be an array.") }
        return result
    }
    static func json(_ path: URL) throws -> Object {
        try object(decodeJSON(Data(contentsOf: path)), path.path)
    }
    static func decodeJSON(_ data: Data) throws -> Any {
        // Keep JSONSerialization's lexical distinction between integer and floating values,
        // but don't let its platform-dependent duplicate-key handling pick the wrong member.
        let decoded = try JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed)
        var members = JSONDuplicateMembers(data)
        guard let normalized = try members.removingEarlierMembers() else { return decoded }
        return try JSONSerialization.jsonObject(with: normalized, options: .fragmentsAllowed)
    }
    static func validateProductSchema(_ raw: Object) throws {
        // Python's json number/boolean comparison to 1 is exact, not integer truncation.
        try check((raw["schemaVersion"] as? NSNumber)?.doubleValue == 1, "app.json schemaVersion must be 1.")
    }
    static func trimmed(_ value: String) -> String { value.trimmingCharacters(in: .whitespacesAndNewlines) }
    static func relative(_ value: Any?, _ name: String) throws -> String {
        let text = try string(value, name)
        let parts = text.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        try check(!trimmed(text).isEmpty && !text.hasPrefix("/") && !text.contains("\\") && !parts.contains("..") && parts.contains(where: { $0 != "." }), "\(name) must stay inside the project root.")
        return parts.filter { $0 != "." }.joined(separator: "/")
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
    static func publicMetadata(raw: Object) throws -> Object {
        try check(raw["backend"] == nil, "backend is retired; declare module files in appResources.")
        let id = try string(raw["id"], "id")
        try check(matches(id, idPattern), "id must be a lowercase safe identifier.")
        let display = try string(raw["displayName"], "displayName")
        try check(!trimmed(display).isEmpty && display.unicodeScalars.count <= 120, "displayName must be a non-empty string.")
        guard let proto = raw["protocolVersion"] as? NSNumber, CFGetTypeID(proto) != CFBooleanGetTypeID(), !["d", "f"].contains(String(cString: proto.objCType)), proto.doubleValue.rounded() == proto.doubleValue, (1...1_000_000).contains(proto.intValue) else { throw MGTManifestError("protocolVersion must be a positive integer.") }
        let t = try object(raw["targetApplication"], "targetApplication")
        let process = try string(t["processName"], "targetApplication.processName")
        let bundle = try string(t["bundleIdentifier"] ?? "", "targetApplication.bundleIdentifier")
        let suffix = try string(t["executablePathSuffix"] ?? "", "targetApplication.executablePathSuffix")
        try check(!trimmed(process).isEmpty && process.unicodeScalars.count <= 120 && bundle.unicodeScalars.count <= 255, "Invalid targetApplication identity.")
        try check(!suffix.contains("\\") && !suffix.hasPrefix("/") && !suffix.split(separator: "/").contains(".."), "targetApplication.executablePathSuffix must be a contained relative path.")
        try check(!trimmed(bundle).isEmpty || !trimmed(suffix).isEmpty, "targetApplication requires bundleIdentifier or executablePathSuffix.")
        if let steam = raw["steamAppId"] { try check(matches(try string(steam, "steamAppId"), "[1-9][0-9]*"), "steamAppId must be a positive decimal string.") }
        var target: Object = ["processName": trimmed(process), "bundleIdentifier": trimmed(bundle)]
        if !trimmed(suffix).isEmpty { target["executablePathSuffix"] = trimmed(suffix) }
        var result: Object = ["id": id, "displayName": trimmed(display), "protocolVersion": proto.intValue, "targetApplication": target]
        if let save = raw["saveManagement"], !(save is NSNull) {
            let s = try object(save, "saveManagement")
            try check(s["provider"] == nil, "saveManagement.provider is retired.")
            let roots = try array(s["roots"], "saveManagement.roots", defaultEmpty: false)
            try check(!roots.isEmpty, "saveManagement.roots must be non-empty.")
            var ids = Set<String>()
            for item in roots {
                let root = try object(item, "saveManagement.root")
                let rid = try string(root["id"], "save root id")
                try check(matches(rid, idPattern) && ids.insert(rid).inserted, "saveManagement root IDs must be unique safe identifiers.")
                let path = trimmed(try string(root["path"], "save root path"))
                try check(path.hasPrefix("/") || path.hasPrefix("~/"), "saveManagement root path must be absolute or ~-relative.")
                let includes = try array(root["include"], "save root include", defaultEmpty: false)
                try check(!includes.isEmpty, "saveManagement include must not be empty.")
                for item in includes { _ = try relative(trimmed(try string(item, "include pattern")), "include pattern") }
            }
            let policy = try string(s["restorePolicy"] ?? "hotPreferred", "restorePolicy")
            try check(["hotPreferred", "stoppedOnly"].contains(policy), "Invalid save restorePolicy.")
            result["saveManagement"] = ["supported": true, "hotBackup": try bool(s["hotBackup"], true, "hotBackup"), "restorePolicy": policy, "stagedRestore": try bool(s["stagedRestore"], false, "stagedRestore")]
        }
        return result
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
    static func loadModule(root input: URL, id: String) throws -> Object {
        let root = input.resolvingSymlinksInPath().standardizedFileURL
        try check(matches(id, idPattern), "Invalid game module id: \(id)")
        let module = root.appendingPathComponent("Modules/\(id)")
        let path = module.appendingPathComponent("module.json")
        try check(path.path == path.resolvingSymlinksInPath().path, "Module manifest path must not use symlinks.")
        let raw = try json(path)
        var result = try publicMetadata(raw: raw)
        try check(result["id"] as? String == id, "Module id must match its directory.")
        let plist = try object(PropertyListSerialization.propertyList(from: Data(contentsOf: root.appendingPathComponent("Info.plist")), format: nil), "Info.plist")
        try check(Set(plist.keys).isDisjoint(with: ["CFBundleDisplayName", "CFBundleName", "CFBundleIdentifier", "LSMinimumSystemVersion"]), "Info.plist declares build-owned keys.")
        let executable = try string(plist["CFBundleExecutable"], "CFBundleExecutable")
        try safeFilename(executable, "CFBundleExecutable")
        let f = try object(raw["frontend"], "frontend")
        let source = try resolved(module, f["sourceDirectory"], "frontend.sourceDirectory", directory: true)
        let swift = try string(f["swiftModule"], "frontend.swiftModule"), type = try string(f["moduleType"], "frontend.moduleType")
        try check(matches(swift, swiftPattern) && matches(type, swiftPattern) && swift != type && !["trainercore", "trainerapp"].contains(swift.lowercased()), "Invalid or reserved frontend Swift module/type.")
        result["frontend"] = ["sourceDirectory": repoRelative(source, root), "swiftModule": swift, "moduleType": type, "architectures": try arches(f["architectures"], "frontend.architectures"), "minimumMacOS": try version(f["minimumMacOS"], "frontend.minimumMacOS")]
        result["app"] = try app(raw, id: id, displayName: result["displayName"] as! String, executable: executable)
        let req = try object(raw["buildRequirements"], "buildRequirements")
        try check(try bool(req["swiftWorker"], false, "swiftWorker"), "buildRequirements.swiftWorker must be true.")
        try check(req["lldbPython"] == nil, "buildRequirements.lldbPython is no longer supported.")
        let debug = try bool(req["debuggerEntitlement"], false, "debuggerEntitlement")
        let timewarp = try bool(req["processTimeWarp"], false, "processTimeWarp")
        let entitlement = try string(req["entitlements"] ?? "", "entitlements")
        try check(!debug || !entitlement.isEmpty, "debuggerEntitlement requires an entitlements file.")
        var buildReq: Object = ["swiftWorker": true, "debuggerEntitlement": debug, "processTimeWarp": timewarp, "entitlements": entitlement.isEmpty ? "" : try repoRelative(resolved(module, entitlement, "entitlements"), root)]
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
            natives.append(out); destinations.append("native/" + name)
        }
        try validateDestinations(destinations)
        if let c = raw["commandContract"] {
            let c = try object(c, "commandContract")
            try check(Set(c.keys).isSubset(of: ["metadata", "enumName", "defaultTimeoutSeconds", "portableNumericTest", "sharedNumericEditorInventory"]) && c["metadata"] as? String == "commands.json", "Invalid commandContract fields.")
            let e = try string(c["enumName"] ?? swift + "Command", "enumName")
            let n = c["defaultTimeoutSeconds"] as? NSNumber ?? (c["defaultTimeoutSeconds"] == nil ? NSNumber(value: 6.0) : NSNumber(value: Double.nan))
            try check(matches(e, swiftPattern) && CFGetTypeID(n) != CFBooleanGetTypeID() && n.doubleValue.isFinite && n.doubleValue > 0, "Invalid commandContract enum or timeout.")
            if let p = c["portableNumericTest"] { try check(matches(try string(p, "portableNumericTest"), "test_[A-Za-z0-9_]+\\.py"), "Invalid portableNumericTest.") }
            result["commandContract"] = ["metadata": "commands.json", "enumName": e, "defaultTimeoutSeconds": n.doubleValue]
        }
        try validateSupportedBuild(raw, module: module)
        if let b = raw["supportedBuild"] { result["supportedBuild"] = b }
        result["hostProtocolVersion"] = hostProtocolVersion
        result["moduleDirectory"] = "Modules/\(id)"; result["manifestPath"] = "Modules/\(id)/module.json"
        result["appResources"] = resources; result["nativeLibraries"] = natives; result["buildRequirements"] = buildReq
        return result
    }
    static func tracked(root: URL, path: String) throws -> Bool {
        if !fm.fileExists(atPath: root.appendingPathComponent(".git").path) { return true }
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/env"); p.arguments = ["git", "-C", root.path, "ls-files", "--error-unmatch", "--", path]
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        try p.run(); p.waitUntilExit(); return p.terminationStatus == 0
    }
    static func normalizedSelection(root input: URL, selection: String = "all", swiftWorker: String? = nil) throws -> Object {
        let root = input.resolvingSymlinksInPath().standardizedFileURL
        let product = ["all", "--all"].contains(selection) || selection.contains(",")
        let raw = product ? try json(root.appendingPathComponent("app.json")) : Object()
        if product { try validateProductSchema(raw) }
        let ids: [String]
        if selection.contains(",") { ids = selection.components(separatedBy: ",") }
        else if product { guard let v = raw["modules"] as? [String] else { throw MGTManifestError("app.json modules must be a non-empty array of unique game IDs.") }; ids = v }
        else { ids = [selection] }
        try check(!ids.isEmpty && Set(ids).count == ids.count, "Selection modules must be unique and non-empty.")
        let modules = try ids.map { try loadModule(root: root, id: $0) }
        if let swiftWorker { try check(ids.contains(swiftWorker), "Swift worker is not in the selected App: \(swiftWorker)") }
        let fronts = modules.map { $0["frontend"] as! Object }
        let gameNames = fronts.map { $0["swiftModule"] as! String }, types = fronts.map { $0["moduleType"] as! String }, dirs = fronts.map { $0["sourceDirectory"] as! String }
        try check(Set(gameNames.map { $0.lowercased() }).count == gameNames.count, "Duplicate Swift module name.")
        try check(Set(types).count == types.count && Set(dirs).count == dirs.count, "Product modules must have distinct frontend types and directories.")
        var layout: [Object] = [["name": "TrainerCore", "role": "core", "sources": ["Sources/Core"], "dependencies": [String]()]]
        for (i, id) in ids.enumerated() { layout.append(["name": gameNames[i], "role": "game", "gameID": id, "sources": [dirs[i]], "dependencies": ["TrainerCore"]]) }
        layout.append(["name": "TrainerApp", "role": "app", "sources": ["Sources/App.swift"], "dependencies": ["TrainerCore"] + gameNames])
        var paths: [(String, URL)] = []
        for m in layout {
            for rel in m["sources"] as! [String] {
                let path = root.appendingPathComponent(rel).resolvingSymlinksInPath()
                try check(within(path, root), "Swift source outside checkout.")
                for (name, other) in paths { try check(name == m["name"] as! String || !(path == other || within(path, other) || within(other, path)), "Overlapping Swift source ownership.") }
                paths.append((m["name"] as! String, path))
            }
        }
        let firstApp = modules[0]["app"] as! Object
        let application = product ? try app(raw, id: "product", displayName: "Product", executable: firstApp["executable"] as! String) : firstApp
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
        return ["id": product ? "all" : ids[0], "moduleIDs": ids, "pythonModuleIDs": [String](), "swiftWorkerIDs": ids, "modules": modules, "app": application, "frontend": ["architectures": architectures, "minimumMacOS": minimum, "swift": ["packageName": "MacGamingTrainer", "modules": layout]], "buildRequirements": ["processTimeWarp": timewarp, "debuggerEntitlement": debug, "entitlements": entitlements], "appResources": resources]
    }
}

/// Walk the already-validated structural tokens, leaving all untouched values byte-for-byte.
/// Every overwritten member has a following comma, even when its replacement comes last.
private struct JSONDuplicateMembers {
    let bytes: [UInt8]
    var index = 0
    var removed: [Range<Int>] = []

    init(_ data: Data) { bytes = Array(data) }

    mutating func removingEarlierMembers() throws -> Data? {
        // Build declarations are UTF-8. Recognize a UTF-8 BOM if Foundation accepted it.
        if bytes.starts(with: [0xef, 0xbb, 0xbf]) { index = 3 }
        try value()
        guard !removed.isEmpty else { return nil }
        var result = Data()
        var copied = 0
        for range in removed.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if range.lowerBound > copied { result.append(contentsOf: bytes[copied..<range.lowerBound]) }
            copied = max(copied, range.upperBound)
        }
        result.append(contentsOf: bytes[copied...])
        return result
    }

    var current: UInt8? { index < bytes.count ? bytes[index] : nil }
    mutating func whitespace() {
        while let c = current, [9, 10, 13, 32].contains(c) { index += 1 }
    }
    mutating func quoted() -> Range<Int> {
        let start = index
        index += 1
        while let c = current {
            index += 1
            if c == 34 { break }
            if c == 92, current != nil { index += 1 }
        }
        return start..<index
    }
    mutating func value() throws {
        whitespace()
        switch current {
        case 123: // {
            index += 1
            whitespace()
            var seen: [Data: Range<Int>] = [:]
            while current == 34 {
                let token = quoted()
                let inner = bytes[(token.lowerBound + 1)..<(token.upperBound - 1)]
                let key = try inner.contains(92)
                    ? Data(JSONDecoder().decode(String.self, from: Data(bytes[token])).utf8)
                    : Data(inner)
                whitespace()
                index += 1 // :
                try value()
                whitespace()
                let comma = current == 44
                if comma { index += 1 }
                if let earlier = seen.updateValue(token.lowerBound..<index, forKey: key) {
                    removed.append(earlier)
                }
                guard comma else { break }
                whitespace()
            }
            if current == 125 { index += 1 } // }
        case 91: // [
            index += 1
            whitespace()
            if current != 93 {
                try value()
                whitespace()
                while current == 44 {
                    index += 1
                    try value()
                    whitespace()
                }
            }
            if current == 93 { index += 1 } // ]
        case 34:
            _ = quoted()
        default:
            while let c = current, ![9, 10, 13, 32, 44, 93, 125].contains(c) { index += 1 }
        }
    }
}
