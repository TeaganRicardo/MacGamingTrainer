import Foundation
import CoreFoundation

enum BuildManifest {
    static func root() -> URL {
        URL(fileURLWithPath: ProcessInfo.processInfo.environment["MGT_BUILD_ROOT"] ?? FileManager.default.currentDirectoryPath).resolvingSymlinksInPath()
    }
    static func output(_ value: Any) throws {
        let data = try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .withoutEscapingSlashes])
        print(String(decoding: data, as: UTF8.self))
    }
    /// Product conventions apply to submitted game sources, not installed archives or Worker-only builds.
    private static func checkProduct(_ manifest: MGTBuildManifest.Object, at url: URL, root: URL) throws {
        typealias Object = MGTBuildManifest.Object
        let module = url.deletingLastPathComponent(), id = module.lastPathComponent
        func require(_ condition: Bool, _ message: String) throws {
            try MGTBuildManifest.check(condition, "\(id): \(message)")
        }
        let raw = try MGTBuildManifest.json(url)
        try require(raw["app"] == nil, "remove legacy module.json app")
        let capabilities = try MGTBuildManifest.object(manifest["hostCapabilities"], "hostCapabilities")
        let resources = manifest["appResources"] as? [[String: String]] ?? []
        func source(_ name: String?) throws -> URL {
            guard let name, let file = resources.first(where: { $0["destination"] == name })?["source"] else {
                throw MGTManifestError("\(id): missing appResources entry for \(name ?? "workbench")")
            }
            return root.appendingPathComponent(file)
        }
        let presentation = id == "deadcells" ? "data" : "presentation"
        let tables = id == "deadcells" ? "data/localization" : "presentation/Localization"
        let icon = capabilities["sidebarIconResource"] as? String
        try require(icon == "SidebarIcon.icns", "declare hostCapabilities.sidebarIconResource as SidebarIcon.icns")
        try require(try source(icon).path == module.appendingPathComponent("\(presentation)/SidebarIcon.icns").path,
                    "place SidebarIcon.icns under \(presentation)/")
        for language in ["en", "zh-CN"] {
            let name = "\(id).\(language).json"
            try require(try source(name).path == module.appendingPathComponent("\(tables)/\(name)").path &&
                        !FileManager.default.fileExists(atPath: module.appendingPathComponent(name).path),
                        "keep \(name) only under \(tables)/")
        }
        // Inspect source scripts, ignoring stale bytecode and empty local directories after a move.
        let files = FileManager.default.enumerator(atPath: module.path)
        while let path = files?.nextObject() as? String {
            if path.hasPrefix(".") || ["tests", "tools", "runtime", "data", "evidence"].contains(path) {
                files?.skipDescendants()
            } else if path.hasSuffix(".py") || path.hasSuffix(".sh") {
                throw MGTManifestError("\(id): move \(path) to tools/ or tests/")
            }
        }
        let plan = try MGTBuildManifest.json(source(capabilities["workbench"] as? String))
        let commands = try MGTBuildManifest.decodeJSON(Data(contentsOf: module.appendingPathComponent("commands.json"))) as? [Object]
        try require((plan["management"] as? Object)?["diagnostics"] is Object &&
                    commands?.contains { $0["name"] as? String == "diagnostics" } == true,
                    "declare management.diagnostics and the diagnostics command")
        let sections = plan["sections"] as? [Object] ?? []
        let common = sections.filter { $0["id"] as? String == "common" }
        guard common.count == 1, let groups = common[0]["groups"] as? [Object], groups.count == 2,
              groups.allSatisfy({ $0["kind"] as? String == "rows" }),
              let toggles = groups[0]["rows"] as? [Object], !toggles.isEmpty,
              toggles.allSatisfy({ $0["kind"] as? String == "toggle" }),
              let speed = groups[1]["rows"] as? [Object], speed.count == 1,
              speed[0]["kind"] as? String == "speed", speed[0]["id"] as? String == "gameSpeed" else {
            throw MGTManifestError("\(id): common needs a toggle group followed by gameSpeed alone")
        }
        for group in sections.flatMap({ $0["groups"] as? [Object] ?? [] }) {
            for card in group["metrics"] as? [Object] ?? [] where card["style"] as? String == "percent" {
                guard let percent = (card["edit"] as? Object)?["percent"] as? Object else { continue }
                let name = card["id"] as? String ?? "percent"
                let reset = percent["reset"] as? NSNumber
                // meaning identifies a scale. factor only selects how it is stored.
                let meaning = percent["meaning"] as? String ?? "relativeScale"
                if meaning == "relativeScale" || meaning == "cappedScale" {
                    try require(reset != nil, "\(name) needs a multiplier reset value")
                }
                if reset != nil {
                    try require((card["resetTitle"] as? String)?.isEmpty == false, "\(name) needs resetTitle")
                }
            }
        }
    }

    static func validate(
        _ arguments: [String], root: URL,
        requireProduct: Bool = true, validateDeclaration: ((URL) throws -> Void)? = nil
    ) throws {
        let values = arguments.filter { $0 != "--json" }
        try MGTBuildManifest.check(values.count == 1, "validate-module requires a module ID or --all.")
        let all = values[0] == "--all"
        let ids = try all ? MGTBuildManifest.discoverModuleIDs(root: root) : values
        let manifests = try ids.map { try MGTBuildManifest.loadModule(root: root, id: $0) }
        for (id, manifest) in zip(ids, manifests) {
            let url = root.appendingPathComponent("Modules/\(id)/module.json")
            if requireProduct { try checkProduct(manifest, at: url, root: root) }
            if let validateDeclaration {
                try validateDeclaration(url)
            } else if manifest["commandContract"] != nil {
                _ = try commands(url.deletingLastPathComponent().appendingPathComponent("commands.json"),
                                 manifest: MGTBuildManifest.json(url))
            }
            try MGTBuildManifest.validateOutputIdentities(root: root, module: manifest)
        }
        if arguments.contains("--json") { try output(all ? manifests as Any : manifests[0]) }
        else { for id in ids { print("\(id): ok") } }
    }
    static func run(_ command: String, _ args: [String]) throws -> Bool {
        switch command {
        case "product-selection":
            var selection = "all", worker: String?, i = 0, selected = false
            while i < args.count {
                if args[i] == "--swift-worker" {
                    i += 1
                    try MGTBuildManifest.check(i < args.count, "--swift-worker requires an ID.")
                    worker = args[i]
                } else {
                    try MGTBuildManifest.check(!selected, "Unexpected product-selection argument.")
                    selected = true; selection = args[i]
                }
                i += 1
            }
            try output(MGTBuildManifest.normalizedSelection(root: root(), selection: selection, swiftWorker: worker))
        case "host-protocol":
            try MGTBuildManifest.check(args.isEmpty, "host-protocol takes no arguments.")
            try output(["minimum": MGTBuildManifest.minimumHostProtocolVersion,
                        "maximum": MGTBuildManifest.hostProtocolVersion])
        case "supported-build":
            try MGTBuildManifest.check(args.count == 1 || (args.count == 2 && args[1] == "--allow-stale-header"),
                                       "supported-build requires module.json and optional --allow-stale-header.")
            let path = URL(fileURLWithPath: args[0]).resolvingSymlinksInPath()
            let raw = try MGTBuildManifest.json(path)
            try MGTBuildManifest.validateSupportedBuild(raw, module: path.deletingLastPathComponent(), verifyGenerated: args.count == 1)
            try output(["supportedBuild": raw["supportedBuild"] ?? NSNull()])
        case "supported-reference-directory":
            try MGTBuildManifest.check(args.count == 1, "supported-reference-directory requires module.json.")
            let path = URL(fileURLWithPath: args[0]).resolvingSymlinksInPath()
            let raw = try MGTBuildManifest.json(path)
            let build = try MGTBuildManifest.object(raw["supportedBuild"], "supportedBuild")
            try output(["path": MGTBuildManifest.supportedReferenceDirectory(build, module: path.deletingLastPathComponent()).path])
        case "supported-build-header", "resource-source":
            try MGTBuildManifest.check(args.isEmpty, "\(command) takes a JSON object on stdin.")
            let input = try MGTBuildManifest.object(MGTBuildManifest.decodeJSON(FileHandle.standardInput.readDataToEndOfFile()), "input")
            if command == "supported-build-header" {
                let build = try MGTBuildManifest.object(input["supportedBuild"], "supportedBuild")
                let header = try MGTBuildManifest.supportedBuildHeader(build, game: MGTBuildManifest.string(input["displayName"], "displayName"))
                FileHandle.standardOutput.write(Data(header.utf8))
            } else {
                try output(["source": MGTBuildManifest.resourceSource(input["source"], build: input["supportedBuild"] as? MGTBuildManifest.Object)])
            }
        case "module-metadata":
            // Portable test/developer adapters use the actual native contract.
            try MGTBuildManifest.check(args.count == 1, "module-metadata requires module.json.")
            let raw = try MGTBuildManifest.json(URL(fileURLWithPath: args[0]))
            let metadata = try MGTModuleManifestContract.publicMetadata(raw: raw)
            var resources: [[String: String]] = []
            for item in try MGTBuildManifest.array(raw["appResources"], "appResources") {
                let object = try MGTBuildManifest.object(item, "appResource")
                try MGTBuildManifest.check(Set(object.keys) == ["source", "destination"], "Invalid appResource fields.")
                resources.append(["source": try MGTBuildManifest.resourceSource(object["source"], build: raw["supportedBuild"] as? [String: Any]),
                                  "destination": try MGTBuildManifest.relative(object["destination"], "appResource destination")])
            }
            try MGTBuildManifest.validateDestinations(resources.map { $0["destination"]! })
            var result: [String: Any] = ["metadata": metadata, "resources": resources]
            result["hostCapabilities"] = try MGTModuleManifestContract.hostCapabilities(raw: raw)
            result["steamAppId"] = raw["steamAppId"]
            if let save = raw["saveManagement"] as? [String: Any] { result["saveRoots"] = save["roots"] }
            try output(result)
        case "manifest-field":
            try MGTBuildManifest.check(args.count == 2, "manifest-field requires a manifest and field.")
            var value: Any? = try MGTBuildManifest.json(URL(fileURLWithPath: args[0]))
            for part in args[1].split(separator: ".", omittingEmptySubsequences: false) { value = (value as? [String: Any])?[String(part)] }
            if let n = value as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() { print(n.boolValue ? "1" : "0") }
            else if let list = value as? [Any] { print(list.map { String(describing: $0) }.joined(separator: " ")) }
            else if value == nil || value is NSNull { print("") }
            else { print(String(describing: value!)) }
        case "validate-module":
            try MGTBuildManifest.check(!args.contains("--all"), "validate-module requires a module ID.")
            try validate(args, root: root(), requireProduct: false)
        default: return false
        }
        return true
    }
}

extension MGTBuildManifest {
    static func validateOutputIdentities(root: URL, module: Object) throws {
        let id = module["id"] as! String, application = module["app"] as! Object
        let executable = application["executable"] as! String
        let productURL = root.appendingPathComponent("app.json")
        if fm.fileExists(atPath: productURL.path) {
            let product = try json(productURL)
            try validateProductSchema(product)
            try check(!(product["modules"] as? [String] ?? []).contains(id), "\(id): standalone pack has no bundled App frontend.")
            let p = try app(product, id: "product", displayName: "Product", executable: executable)
            for field in ["displayName", "bundleIdentifier"] { try check(folded(p[field] as! String) != folded(application[field] as! String), "Selected module App identity conflicts with product.") }
        }
        for entry in try fm.contentsOfDirectory(at: root.appendingPathComponent("Modules"), includingPropertiesForKeys: nil).sorted(by: { $0.path < $1.path }) {
            let dir = entry.resolvingSymlinksInPath()
            if dir.lastPathComponent == id { continue }
            let manifest = dir.appendingPathComponent("module.json")
            guard manifest.path == manifest.resolvingSymlinksInPath().path,
                  let sibling = try? json(manifest), let sid = sibling["id"] as? String, sid == dir.lastPathComponent else { continue }
            if let name = sibling["displayName"] as? String, !trimmed(name).isEmpty,
               let app = try? app(sibling, id: sid, displayName: trimmed(name), executable: executable) {
                for field in ["displayName", "bundleIdentifier"] { try check(folded(app[field] as! String) != folded(application[field] as! String), "Selected module App identity conflicts with \(sid).") }
            }

        }
    }
}
