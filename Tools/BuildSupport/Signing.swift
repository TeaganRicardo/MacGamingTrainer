import Foundation

enum BuildSigning {
    /// The game owns this identity, so one Worker has the same one in every App that carries it.
    static func workerIdentifier(_ module: [String: Any]) throws -> String {
        guard let id = module["id"] as? String, let app = module["app"] as? [String: Any],
              let bundle = app["bundleIdentifier"] as? String else { throw BuildToolError("Missing Worker signing identity") }
        return "\(bundle).\(id)-worker"
    }

    static func workerIdentifier(rawManifest: [String: Any], id: String) throws -> String {
        let app = try MGTBuildManifest.object(rawManifest["app"] ?? [:], "app")
        let fallback = "com.gao.macgamingtrainer.\(id.replacingOccurrences(of: "_", with: "-"))"
        let bundle = try MGTBuildManifest.string(app["bundleIdentifier"] ?? fallback, "app.bundleIdentifier")
        try MGTBuildManifest.check(
            MGTBuildManifest.matches(bundle, "[A-Za-z0-9-]+(?:\\.[A-Za-z0-9-]+)+"),
            "app.bundleIdentifier must be a reverse-DNS identifier."
        )
        return "\(bundle).\(id)-worker"
    }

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
            guard let modules = manifest["modules"] as? [[String: Any]] else { throw BuildToolError("Invalid build selection") }
            for id in try BuildIO.strings(manifest["swiftWorkerIDs"]) {
                guard let module = modules.first(where: { $0["id"] as? String == id }), let requirements = module["buildRequirements"] as? [String: Any] else { throw BuildToolError("Missing selected worker: \(id)") }
                let worker = URL(fileURLWithPath: arguments[1]).appendingPathComponent("Helpers/" + id + "-worker")
                var flags: [String] = []
                if let entitlements = requirements["entitlements"] as? String, !entitlements.isEmpty { flags = ["--entitlements", BuildIO.root.appendingPathComponent(entitlements).path] }
                try BuildIO.run(["codesign", "--force", "--sign", "-", "--timestamp=none", "--identifier", workerIdentifier(module)] + flags + [worker.path])
            }
            return true
        }
        return false
    }
}
