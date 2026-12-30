import Foundation

enum BuildSigning {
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

}
