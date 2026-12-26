import Foundation

/// Independent release-candidate acceptance. The directory-only verify-pack
/// command remains the portable runtime manifest check; the source/ZIP form
/// additionally proves the artifact produced by the local pack compiler.
enum BuildPackArtifact {
    static func verify(_ arguments: [String]) throws {
        let usage = "Usage: verify-pack <pack-dir> [--module-dir <source-dir> [--archive <zip> --linked-sdk <version>] [--minimum-macos <version>] [--probe-local-worker]]"
        guard let path = arguments.first else { throw BuildToolError(usage) }
        let pack = URL(fileURLWithPath: path).standardizedFileURL
        var source: URL?, archive: URL?, sdk: String?, minimum: String?, probe = false
        var options = arguments.dropFirst().makeIterator()
        while let flag = options.next() {
            if flag == "--probe-local-worker" { probe = true; continue }
            guard let value = options.next(), !value.hasPrefix("--") else { throw BuildToolError(usage) }
            switch flag {
            case "--module-dir": source = URL(fileURLWithPath: value).standardizedFileURL
            case "--archive": archive = URL(fileURLWithPath: value).standardizedFileURL
            case "--linked-sdk": sdk = value
            case "--minimum-macos": minimum = value
            default: throw BuildToolError(usage)
            }
        }
        let identified = try GamePackValidator.identifyPack(at: pack)
        let manifest = identified.manifest
        var summary: [String: Any] = [
            "id": manifest.id, "packVersion": manifest.packVersion, "packSchemaVersion": manifest.packSchemaVersion,
            "moduleProtocolVersion": manifest.moduleProtocolVersion, "commandCount": manifest.commands.count,
            "fileCount": manifest.files.count,
        ]
        if let source {
            guard GamePackValidator.nodeKind(atPath: source.path) == .directory,
                  GamePackValidator.nodeKind(atPath: source.appendingPathComponent("module.json").path) == .regular else {
                throw BuildToolError("Pack source requires a real module directory and module.json.")
            }
            let raw = try MGTBuildManifest.json(source.appendingPathComponent("module.json"))
            let minimumMacOS = try BuildPackBuilder.minimumMacOS(
                frontend: MGTModuleManifestContract.object(raw["frontend"] ?? [:], "frontend"), requested: minimum)
            if let sdk {
                _ = try MGTBuildManifest.version(sdk, "linked-sdk")
            }
            #if !os(macOS)
            guard archive == nil, sdk == nil else {
                throw BuildToolError("Signed pack ZIP verification requires macOS.")
            }
            #endif
            if let archive {
                guard sdk != nil else { throw BuildToolError("Pack ZIP verification requires --linked-sdk.") }
                let destination = archive.deletingLastPathComponent().resolvingSymlinksInPath()
                    .appendingPathComponent(archive.lastPathComponent)
                for input in [pack, source] {
                    let prefix = input.resolvingSymlinksInPath().path + "/"
                    try BuildVerify.check(!destination.path.hasPrefix(prefix), "Pack ZIP must be outside its pack and source directory.")
                }
                try BuildVerify.archiveDirectory(pack, to: destination) { extracted in
                    let children = try BuildVerify.children(extracted.deletingLastPathComponent())
                    try BuildVerify.check(children.count == 1 && children[0].lastPathComponent == extracted.lastPathComponent,
                                          "Pack ZIP must contain exactly one pack directory.")
                    let copied = try GamePackValidator.identifyPack(at: extracted)
                    try BuildVerify.check(copied.digest == identified.digest && copied.manifest == manifest,
                                          "Extracted pack differs from the staged pack.")
                    try verifySource(extracted, manifest: copied.manifest, source: source, raw: raw,
                                     minimum: minimumMacOS, sdk: sdk, probe: probe)
                }
                summary["archive"] = destination.path
                summary["sha256"] = try GamePackValidator.sha256Hex(fileAt: destination)
                summary["bytes"] = try BuildVerify.attrs(destination)[.size]
            } else {
                try verifySource(pack, manifest: manifest, source: source, raw: raw, minimum: minimumMacOS, sdk: sdk, probe: probe)
            }
            #if os(macOS)
            summary["verification"] = "local-macos"
            #else
            summary["verification"] = "portable-source"
            #endif
            summary["localWorkerProbed"] = probe
            summary["minimumMacOS"] = minimumMacOS
            summary["architectures"] = manifest.worker.architectures
        } else if archive != nil || sdk != nil || minimum != nil || probe {
            throw BuildToolError(usage)
        }
        let data = try JSONSerialization.data(withJSONObject: summary, options: [.sortedKeys])
        print(String(decoding: data, as: UTF8.self))
    }

    private static func verifySource(_ pack: URL, manifest: GamePackManifest, source: URL,
                                     raw: [String: Any], minimum: String, sdk: String?, probe: Bool) throws {
        let scratch = try BuildVerify.temp("mgt-pack-receipt-")
        defer { try? BuildVerify.fm.removeItem(at: scratch) }
        let metadata = try MGTModuleManifestContract.publicMetadata(raw: raw)
        let workerPath = "worker/\(try BuildVerify.string(metadata["id"]))-worker"
        let expected = try BuildPackManifest.emit(
            manifestURL: source.appendingPathComponent("module.json"), packDirectory: pack,
            workerRelativePath: workerPath, architectures: manifest.worker.architectures,
            outputURL: scratch.appendingPathComponent("expected.json"))
        try BuildVerify.check(manifest == expected, "Pack manifest differs from its declared source module.")
        let declared = Set(manifest.resources + [workerPath])
        try BuildVerify.check(Set(manifest.files.map(\.path)) == declared, "Pack includes files outside its declared resources and Worker.")
        let regularFiles = try BuildVerify.walk(pack).filter { GamePackValidator.nodeKind(atPath: $0.path) == .regular }
        try BuildVerify.check(Set(regularFiles.map { BuildVerify.relative($0, pack) }) == declared.union([GamePackManifest.fileName]),
                              "Pack contains extra files not declared by its source module.")

        let supported = raw["supportedBuild"] as? [String: Any]
        for item in try MGTBuildManifest.array(raw["appResources"], "appResources") {
            let resource = try MGTBuildManifest.object(item, "appResource")
            let path = try MGTBuildManifest.resourceSource(resource["source"], build: supported)
            let destination = try MGTBuildManifest.relative(resource["destination"], "destination")
            let original = try MGTBuildManifest.resolved(source, path, "appResource source")
            try BuildVerify.equalFile(original, pack.appendingPathComponent(destination))
        }
        let requirements = try MGTModuleManifestContract.object(raw["buildRequirements"] ?? [:], "buildRequirements")
        let needsTimeWarp = try MGTModuleManifestContract.bool(requirements["processTimeWarp"], false, "processTimeWarp")
        if needsTimeWarp {
            try BuildVerify.equalFile(BuildIO.root.appendingPathComponent("Native/ProcessTimeWarp/vendor/fishhook/LICENSE"),
                                      pack.appendingPathComponent("native/LICENSE.fishhook"))
        }

        let worker = pack.appendingPathComponent(workerPath)
        try BuildVerify.check(BuildVerify.fm.isExecutableFile(atPath: worker.path), "Pack Worker is not executable.")
        for entry in manifest.files {
            let file = pack.appendingPathComponent(entry.path)
            try BuildVerify.check(!["py", "pyc", "pyo", "pyw", "pyz", "pyzw"].contains(file.pathExtension.lowercased()) &&
                                  BuildVerify.matches(entry.path, BuildVerify.pythonPattern).isEmpty &&
                                  BuildVerify.matches(entry.path, BuildVerify.lldbPattern).isEmpty,
                                  "Unexpected Python or LLDB payload: \(entry.path)")
            #if os(macOS)
            if let shape = try BuildVerify.machoShape(file) {
                try BuildVerify.verifyLinkage(file, shape: shape, python: true, lldb: true)
                _ = try BuildVerify.runTool(["codesign", "--verify", "--strict", "--all-architectures", file.path])
            }
            #endif
        }

        #if os(macOS)
        let entitlementPath = try MGTModuleManifestContract.string(requirements["entitlements"] ?? "", "entitlements")
        let entitlements: NSDictionary = entitlementPath.isEmpty ? [:] :
            try BuildVerify.plist(MGTBuildManifest.resolved(source, entitlementPath, "entitlements"))
        try exactArchitectures(worker, manifest.worker.architectures)
        try BuildVerify.verifySignedWorker(worker, arches: manifest.worker.architectures,
                                           identifier: manifest.worker.signingIdentifier, expected: entitlements,
                                           minimum: minimum, sdk: sdk)
        var native = try MGTBuildManifest.normalizedNativeLibraries(raw, module: source)
        if needsTimeWarp {
            guard let arch = supported?["architecture"] as? String else { throw BuildToolError("Process Time Warp requires a target architecture.") }
            native.append(["filename": "libMGTTimeWarp.dylib", "architectures": [arch]])
        }
        for library in native {
            let file = pack.appendingPathComponent("native/" + (try BuildVerify.string(library["filename"])))
            let declaredArches = library["architectures"] as? [String] ?? []
            let arches = declaredArches.isEmpty ? manifest.worker.architectures : declaredArches
            try exactArchitectures(file, arches)
            try BuildVerify.buildVersion(file, arches, minimum: minimum, sdk: sdk)
            for arch in arches {
                let (out, _) = try BuildVerify.runTool(["codesign", "--display", "--architecture", arch, "--entitlements", "-", "--xml", file.path])
                try BuildVerify.check(try BuildVerify.entitlements(out).count == 0, "Unexpected native library entitlements: \(file.path)")
            }
        }
        #endif

        for item in try MGTBuildManifest.array(requirements["luaScripts"], "luaScripts") {
            let path = try MGTBuildManifest.relative(item, "luaScripts")
            try BuildVerify.check(manifest.resources.contains(path), "Lua script must be a declared pack resource: \(path)")
            try BuildVerify.luaSyntax(pack.appendingPathComponent(path))
        }
        if probe {
            let range = GamePackValidator.defaultCoreHostRange
            guard let host = range.negotiated(with: manifest.hostProtocolRange) else {
                throw BuildToolError("Pack Worker protocol is incompatible.")
            }
            let game = try BuildVerify.dictionary(JSONSerialization.jsonObject(with: Data(renderPublicMetadata(metadata).utf8)))
            try BuildVerify.probeHello(executable: worker, manifest: pack.appendingPathComponent(GamePackManifest.fileName),
                                       id: manifest.id, hostProtocolVersion: host,
                                       moduleProtocolVersion: manifest.moduleProtocolVersion, expected: game,
                                       backendVersion: manifest.packVersion, hostRange: range,
                                       expectedWorkerRange: manifest.hostProtocolRange)
        }
    }

    #if os(macOS)
    private static func exactArchitectures(_ file: URL, _ expected: [String]) throws {
        let actual = String(decoding: try BuildVerify.runTool(["xcrun", "lipo", "-archs", file.path]).0, as: UTF8.self)
            .split(whereSeparator: \.isWhitespace).map(String.init)
        try BuildVerify.check(Set(actual) == Set(expected), "Pack architecture mismatch: \(file.path)")
    }
    #endif
}
