import Foundation

extension MGTBuildManifest {
    /// Validate only declared files and identities; never inspects a running game.
    static func validateSupportedBuild(_ raw: Object, module: URL) throws {
        let resources = try array(raw["appResources"], "appResources").map { try object($0, "appResource") }
        let symbolsResource = resources.first { $0["destination"] as? String == "backend/symbols.json" }
        let b = raw["supportedBuild"] as? Object
        let symbolSource = try symbolsResource.map { try resourceSource($0["source"], build: b) } ?? "symbols.json"
        let symbolsURL = module.appendingPathComponent(symbolSource)
        if symbolsResource != nil { _ = try resolved(module, symbolSource, "symbol map") }
        let catalogURL = module.appendingPathComponent("data/catalog.json")
        for path in [symbolsURL, catalogURL] {
            let attrs = try? fm.attributesOfItem(atPath: path.path)
            try check(attrs?[.type] as? FileAttributeType != .typeSymbolicLink, "supportedBuild input must not use a symlink.")
        }
        guard let b else {
            try check(raw["supportedBuild"] == nil || raw["supportedBuild"] is NSNull, "Invalid supportedBuild.")
            try check(!fm.fileExists(atPath: symbolsURL.path), "Native symbols require supportedBuild.")
            return
        }
        let required: Set<String> = ["architecture", "uuid", "originalExecutableSHA256", "referenceDirectory"]
        let optional: Set<String> = ["steamBuildID", "bundleVersion", "contentBuildInfo", "buildVersion", "nativeUUIDHeader"]
        try check(Set(b.keys).isSuperset(of: required) && Set(b.keys).isSubset(of: required.union(optional)), "supportedBuild has missing or unknown fields.")
        let arch = try string(b["architecture"], "supported architecture"), uuid = try string(b["uuid"], "supported UUID")
        try check(["arm64", "x86_64"].contains(arch) && matches(uuid, "[0-9A-F]{8}(?:-[0-9A-F]{4}){3}-[0-9A-F]{12}"), "Invalid supported architecture/UUID.")
        let hash = try string(b["originalExecutableSHA256"], "originalExecutableSHA256")
        try check(matches(hash, "[0-9a-f]{64}"), "Invalid original executable hash.")
        let steam = b["steamBuildID"] as? String
        try check(raw["steamAppId"] == nil || steam != nil, "supportedBuild requires steamBuildID.")
        if b["steamBuildID"] != nil { try check(steam != nil && matches(steam!, "[1-9][0-9]*"), "Invalid steamBuildID.") }
        let versionKeys = ["bundleVersion", "contentBuildInfo", "buildVersion"].filter { b[$0] != nil }
        try check(versionKeys.count == 1, "Exactly one native build-version kind is required.")
        let key = versionKeys[0], version = try string(b[versionKeys[0]], "build version")
        if key == "buildVersion" {
            try check(!version.isEmpty && version.count <= 64 && version.unicodeScalars.allSatisfy { $0.isASCII && $0.value >= 32 } && !version.contains("\"") && !version.contains("\\"), "Invalid native build version.")
        } else { try check(matches(version, "[1-9][0-9]*"), "Invalid native build version.") }
        let fullVersion = key == "bundleVersion" ? "1." + version : version
        let directory = try resolved(module, b["referenceDirectory"], "supportedBuild.referenceDirectory", directory: true)
        if fm.fileExists(atPath: symbolsURL.path) {
            let symbols = try json(symbolsURL)
            try check(Set(symbols.keys).isDisjoint(with: ["uuid", "architecture", "steamBuildID", "bundleVersion", "contentBuildInfo", "buildVersion"]), "Build identity duplicated in symbols.json.")
        }
        if fm.fileExists(atPath: catalogURL.path), let catalog = try JSONSerialization.jsonObject(with: Data(contentsOf: catalogURL)) as? Object,
           !Set(catalog.keys).isDisjoint(with: ["sourceEvidence", "steamBuildID", "buildVersion"]) {
            try check(catalog[steam != nil ? "steamBuildID" : "buildVersion"] as? String == (steam ?? fullVersion), "Source-backed catalog build differs from supportedBuild.")
        }
        let expectedVersion = steam != nil && key == "contentBuildInfo" ? nil : fullVersion
        var references = ["installed_source_hashes.json"]
        if expectedVersion != nil { references.append("ui_terminology.json") }
        for filename in references {
            let path = directory.appendingPathComponent(filename).resolvingSymlinksInPath()
            try check(within(path, directory), "Reference escapes supportedBuild directory.")
            if !fm.fileExists(atPath: path.path) { continue }
            let target = try object(json(path)["target"], "reference target")
            if let steam { try check(target["steamBuild"] as? String == steam, "Reference Steam build differs from supportedBuild.") }
            if let expectedVersion { try check(target["gameVersion"] as? String == expectedVersion, "Reference game version differs from supportedBuild.") }
        }
        for r in resources {
            let original = try string(r["source"], "resource source")
            if original.hasPrefix("@supportedBuild/") {
                _ = try resolved(directory, String(original.dropFirst("@supportedBuild/".count)), "supportedBuild resource")
            }
        }
        if let h = b["nativeUUIDHeader"] {
            let header = try relative(h, "nativeUUIDHeader")
            try check(header.hasPrefix("native/"), "nativeUUIDHeader must be inside module/native.")
            let path = try resolved(module, header, "nativeUUIDHeader")
            let game = try string(raw["displayName"], "displayName")
            try check(!game.isEmpty && !game.contains("\"") && !game.contains("\\"), "Invalid native header game display name.")
            let digits = uuid.replacingOccurrences(of: "-", with: "").lowercased()
            var bytes: [String] = [], i = digits.startIndex
            while i < digits.endIndex { let next = digits.index(i, offsetBy: 2); bytes.append("0x" + digits[i..<next]); i = next }
            let expected = "/* GENERATED FROM module.json supportedBuild; regenerate with Tools/supported_build.py. */\n#ifndef MGT_SUPPORTED_BUILD_IDENTITY_H\n#define MGT_SUPPORTED_BUILD_IDENTITY_H\n#define MGT_SUPPORTED_GAME_UUID_BYTES " + bytes.joined(separator: ", ") + "\n#define MGT_SUPPORTED_GAME_DESCRIPTION \"\(game) \(fullVersion) \(arch)\"\n#endif\n"
            try check(try String(contentsOf: path, encoding: .utf8) == expected, "Generated native UUID header differs from supportedBuild.")
        }
    }
}
