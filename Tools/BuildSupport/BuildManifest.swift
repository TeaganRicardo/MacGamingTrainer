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
            if args.contains("--json") { try output(result) } else { print("\(values[0]): ok") }
        default: return false
        }
        return true
    }
}
