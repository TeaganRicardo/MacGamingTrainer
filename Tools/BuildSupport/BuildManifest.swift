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
        case "manifest-field":
            try MGTBuildManifest.check(args.count == 2, "manifest-field requires a manifest and field.")
            var value: Any? = try MGTBuildManifest.json(URL(fileURLWithPath: args[0]))
            for part in args[1].split(separator: ".", omittingEmptySubsequences: false) { value = (value as? [String: Any])?[String(part)] }
            if let n = value as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() { print(n.boolValue ? "1" : "0") }
            else if let list = value as? [Any] { print(list.map { String(describing: $0) }.joined(separator: " ")) }
            else if value == nil || value is NSNull { print("") }
            else { print(String(describing: value!)) }
        case "validate-module":
            let values = args.filter { $0 != "--json" }
            try MGTBuildManifest.check(values.count == 1 && values[0] != "--all", "validate-module requires a module ID.")
            let result = try MGTBuildManifest.loadModule(root: root(), id: values[0])
            try MGTBuildManifest.validateOutputIdentities(root: root(), module: result)
            if args.contains("--json") { try output(result) } else { print("\(values[0]): ok") }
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
        var product: Object?
        if fm.fileExists(atPath: productURL.path) {
            product = try json(productURL)
            try check((product?["schemaVersion"] as? NSNumber)?.intValue == 1, "app.json schemaVersion must be 1.")
            let p = try app(product!, id: "product", displayName: "Product", executable: executable)
            for field in ["displayName", "bundleIdentifier"] { try check(folded(p[field] as! String) != folded(application[field] as! String), "Selected module App identity conflicts with product.") }
        }
        let productIDs = Set((product?["modules"] as? [Any] ?? []).compactMap { $0 as? String })
        let front = module["frontend"] as! Object
        let source = root.appendingPathComponent(front["sourceDirectory"] as! String).resolvingSymlinksInPath()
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
            if productIDs.contains(id) && productIDs.contains(sid), let f = sibling["frontend"] as? Object,
               let t = f["moduleType"] as? String, let n = f["swiftModule"] as? String,
               let s = f["sourceDirectory"] as? String, !trimmed(s).isEmpty {
                let other = dir.appendingPathComponent(s).resolvingSymlinksInPath()
                try check(t != front["moduleType"] as! String && folded(n) != folded(front["swiftModule"] as! String) && source != other && !within(source, other) && !within(other, source), "Product modules must have distinct frontend identities.")
            }
        }
    }
}
