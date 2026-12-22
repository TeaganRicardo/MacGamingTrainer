import Foundation

enum BuildSigning {
    static func run(_ command: String, _ arguments: [String]) throws -> Bool {
        if command == "merge-entitlements" {
            guard arguments.count == 3 else { throw BuildToolError("merge-entitlements MANIFEST ROOT DESTINATION") }
            let manifest = try BuildIO.json(arguments[0])
            guard let requirements = manifest["buildRequirements"] as? [String: Any] else { throw BuildToolError("Missing build requirements") }
            var merged: [String: Any] = [:]
            for relative in try BuildIO.strings(requirements["entitlements"]) {
                let data = try Data(contentsOf: URL(fileURLWithPath: arguments[1]).appendingPathComponent(relative))
                guard let values = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { throw BuildToolError("Invalid entitlement plist: \(relative)") }
                for (key, value) in values {
                    if let old = merged[key], !NSDictionary(dictionary: [key: old]).isEqual(to: [key: value]) { throw BuildToolError("Incompatible module entitlement: \(key)") }
                    merged[key] = value
                }
            }
            try PropertyListSerialization.data(fromPropertyList: merged, format: .xml, options: 0).write(to: URL(fileURLWithPath: arguments[2]))
            return true
        }
        if command == "sign-swift-workers" {
            guard arguments.count == 2 else { throw BuildToolError("sign-swift-workers MANIFEST CONTENTS") }
            let manifest = try BuildIO.json(arguments[0])
            guard let modules = manifest["modules"] as? [[String: Any]], let app = manifest["app"] as? [String: Any], let identifier = app["bundleIdentifier"] as? String else { throw BuildToolError("Invalid build selection") }
            for id in try BuildIO.strings(manifest["swiftWorkerIDs"]) {
                guard let module = modules.first(where: { $0["id"] as? String == id }), let requirements = module["buildRequirements"] as? [String: Any] else { throw BuildToolError("Missing selected worker: \(id)") }
                let worker = URL(fileURLWithPath: arguments[1]).appendingPathComponent("Helpers/" + id + "-worker")
                var flags: [String] = []
                if let entitlements = requirements["entitlements"] as? String, !entitlements.isEmpty { flags = ["--entitlements", BuildIO.root.appendingPathComponent(entitlements).path] }
                try BuildIO.run(["codesign", "--force", "--sign", "-", "--timestamp=none", "--identifier", identifier + "." + worker.lastPathComponent] + flags + [worker.path])
            }
            return true
        }
        return false
    }
}
