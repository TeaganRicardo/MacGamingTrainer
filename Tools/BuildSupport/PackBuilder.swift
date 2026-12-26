import Foundation

/// Builds a self-contained runtime game pack directory from any valid module
/// directory (worker binary, declared resources, native libraries, signing,
/// and verified `pack.json`).
enum BuildPackBuilder {
    private static let fm = FileManager.default

    static func buildPack(
        moduleDirectory rawModuleDir: URL,
        outputDirectory rawOutputDir: URL,
        compiler: String?,
        requestedArchitectures: [String],
        clang: String?,
        sdk: String?,
        requestedMinimumMacOS: String?,
        skipSign: Bool
    ) throws -> GamePackManifest {
        let resolvedCompiler: String
        if let compiler, !compiler.isEmpty {
            resolvedCompiler = compiler
        } else {
            #if os(macOS)
            resolvedCompiler = try BuildIO.run(["xcrun", "--find", "swiftc"], capture: true)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            #else
            resolvedCompiler = "swiftc"
            #endif
        }
        let cleanModuleInput = rawModuleDir.standardizedFileURL
        guard GamePackValidator.nodeKind(atPath: cleanModuleInput.path) == .directory else {
            throw BuildToolError("Module directory does not exist or is a symlink: \(cleanModuleInput.path)")
        }
        let moduleDir = cleanModuleInput.resolvingSymlinksInPath()
        let manifestURL = moduleDir.appendingPathComponent("module.json")
        guard GamePackValidator.nodeKind(atPath: manifestURL.path) == .regular else {
            throw BuildToolError("module.json must be a regular non-symlink file: \(manifestURL.path)")
        }

        let requestedOutput = rawOutputDir.standardizedFileURL
        guard GamePackValidator.nodeKind(atPath: requestedOutput.path) != .symlink else {
            throw BuildToolError("Pack output path must not be a symlink: \(requestedOutput.path)")
        }
        let cleanOutput = requestedOutput.deletingLastPathComponent().resolvingSymlinksInPath()
            .appendingPathComponent(requestedOutput.lastPathComponent, isDirectory: true).standardizedFileURL
        let buildRoot = BuildIO.root.standardizedFileURL.resolvingSymlinksInPath()
        guard !contains(cleanOutput, moduleDir), !contains(moduleDir, cleanOutput),
              !contains(cleanOutput, buildRoot) else {
            throw BuildToolError("Pack output must not overlap its source module or replace its build checkout.")
        }

        let raw = try MGTBuildManifest.json(manifestURL)
        let metadata = try MGTModuleManifestContract.publicMetadata(raw: raw)
        let id = metadata["id"] as! String
        _ = try replaceableDestination(cleanOutput, id: id)
        guard try MGTModuleManifestContract.hostCapabilities(raw: raw) != nil else {
            throw BuildToolError("Module manifest requires hostCapabilities for standalone pack builds: \(manifestURL.path)")
        }
        try MGTBuildManifest.validateSupportedBuild(raw, module: moduleDir)

        let frontend = try MGTModuleManifestContract.object(raw["frontend"] ?? [:], "frontend")
        let architectures = try resolveArchitectures(requestedArchitectures, frontend: frontend)
        #if !os(macOS)
        try MGTBuildManifest.check(architectures == [BuildIO.hostArchitecture],
            "Portable Worker builds support only the current host architecture.")
        #endif
        let minimumMacOS = try minimumMacOS(frontend: frontend, requested: requestedMinimumMacOS)

        let requirements = try MGTModuleManifestContract.object(raw["buildRequirements"] ?? [:], "buildRequirements")
        try MGTBuildManifest.check(
            try MGTModuleManifestContract.bool(requirements["swiftWorker"], false, "swiftWorker"),
            "buildRequirements.swiftWorker must be true."
        )
        let needsTimeWarp = try MGTModuleManifestContract.bool(requirements["processTimeWarp"], false, "processTimeWarp")
        let entitlementRel = try MGTModuleManifestContract.string(requirements["entitlements"] ?? "", "entitlements")
        let debugEntitlement = try MGTModuleManifestContract.bool(
            requirements["debuggerEntitlement"], false, "debuggerEntitlement"
        )
        try MGTBuildManifest.check(!debugEntitlement || !entitlementRel.isEmpty, "debuggerEntitlement requires entitlements.")
        let entitlementURL: URL?
        if entitlementRel.isEmpty {
            entitlementURL = nil
        } else {
            let resolved = try MGTBuildManifest.resolved(moduleDir, entitlementRel, "entitlements")
            guard GamePackValidator.nodeKind(atPath: moduleDir.appendingPathComponent(entitlementRel).path) == .regular else {
                throw BuildToolError("Entitlements file must not be a symlink: \(entitlementRel)")
            }
            entitlementURL = resolved
        }

        let nativeLibs = try MGTBuildManifest.normalizedNativeLibraries(raw, module: moduleDir)
        let rawResources = try MGTModuleManifestContract.array(raw["appResources"], "appResources")
        let supported = raw["supportedBuild"] as? MGTBuildManifest.Object
        var destinations = [GamePackManifest.fileName, "worker/\(id)-worker"]
        var stagedResources: [(source: URL, destination: String)] = []
        for item in rawResources {
            let r = try MGTModuleManifestContract.object(item, "appResource")
            let sourceRel = try MGTBuildManifest.resourceSource(r["source"], build: supported)
            let destRel = try MGTModuleManifestContract.relative(r["destination"], "appResources.destination")
            let rawSource = moduleDir.appendingPathComponent(sourceRel)
            guard GamePackValidator.nodeKind(atPath: rawSource.path) == .regular else {
                throw BuildToolError("appResources source must be a regular non-symlink file: \(sourceRel)")
            }
            let srcURL = try MGTBuildManifest.resolved(moduleDir, sourceRel, "appResource source")
            stagedResources.append((srcURL, destRel))
            destinations.append(destRel)
        }
        destinations += MGTBuildManifest.nativeResourceDestinations(nativeLibs, processTimeWarp: needsTimeWarp)
        try MGTBuildManifest.validateDestinations(destinations)

        let outputParent = cleanOutput.deletingLastPathComponent()
        try fm.createDirectory(at: outputParent, withIntermediateDirectories: true)
        let tempRoot = outputParent.resolvingSymlinksInPath()
            .appendingPathComponent(".mgt-pack-build-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempRoot) }

        let stageDir = tempRoot.appendingPathComponent("pack", isDirectory: true)
        try fm.createDirectory(at: stageDir, withIntermediateDirectories: true)

        // 1. Copy declared resources.
        for item in stagedResources {
            let dstURL = stageDir.appendingPathComponent(item.destination, isDirectory: false)
            try fm.createDirectory(at: dstURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try BuildIO.run(["/bin/cp", "-p", item.source.path, dstURL.path])
            try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: dstURL.path)
        }

        #if os(macOS)
        // Use one SDK for native libraries and the Swift worker. Inherited
        // CommandLineTools SDKROOT is not the selected Xcode toolchain.
        let configuredSDK = ProcessInfo.processInfo.environment["SDKROOT"] ?? ""
        let resolvedSDK: String
        if let sdk, !sdk.isEmpty {
            resolvedSDK = sdk
        } else if !configuredSDK.isEmpty && !configuredSDK.hasPrefix("/Library/Developer/CommandLineTools/") {
            resolvedSDK = configuredSDK
        } else {
            resolvedSDK = try BuildIO.run(["xcrun", "--sdk", "macosx", "--show-sdk-path"], capture: true)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        #endif

        // 2. Compile native libraries into stageDir/native/ when requested.
        var nativeBinaryPaths: [String] = []
        if needsTimeWarp || !nativeLibs.isEmpty {
            #if os(macOS)
            let resolvedClang = try clang ?? BuildIO.run(["xcrun", "--find", "clang"], capture: true)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let nativeStage = tempRoot.appendingPathComponent("native-stage", isDirectory: true)
            try fm.createDirectory(at: nativeStage, withIntermediateDirectories: true)
            let nativeOut = stageDir.appendingPathComponent("native", isDirectory: true)
            let nativeManifest = tempRoot.appendingPathComponent("native-manifest.json")
            var nativeDeclaration = raw
            nativeDeclaration["nativeLibraries"] = nativeLibs
            try JSONSerialization.data(withJSONObject: nativeDeclaration, options: [.sortedKeys]).write(to: nativeManifest)

            var commonArgs = [
                "--output-dir", nativeOut.path,
                "--defer-signing",
                "--clang", resolvedClang,
                "--sdk", resolvedSDK,
                "--minimum-macos", minimumMacOS,
                "--architectures",
            ] + architectures

            if needsTimeWarp {
                let timeWarpRoot = BuildIO.root.appendingPathComponent("Native/ProcessTimeWarp")
                _ = try BuildNative.run("build-native", [
                    nativeManifest.path, timeWarpRoot.path, nativeStage.path, "--process-time-warp",
                ] + commonArgs)
                let helperPath = nativeOut.appendingPathComponent("libMGTTimeWarp.dylib").path
                nativeBinaryPaths.append(helperPath)
                commonArgs += ["--process-time-warp-helper", helperPath]
            }
            if !nativeLibs.isEmpty {
                _ = try BuildNative.run("build-native", [
                    nativeManifest.path, moduleDir.path, nativeStage.path,
                ] + commonArgs)
                for lib in nativeLibs {
                    let filename = try MGTModuleManifestContract.string(lib["filename"], "native filename")
                    nativeBinaryPaths.append(nativeOut.appendingPathComponent(filename).path)
                }
            }
            let nativeFiles = try fm.contentsOfDirectory(at: nativeOut, includingPropertiesForKeys: nil)
            for file in nativeFiles where GamePackValidator.nodeKind(atPath: file.path) == .regular {
                try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
            }
            #else
            throw BuildToolError("Building native macOS pack libraries is supported only on macOS.")
            #endif
        }

        // 3. Build Swift worker into stageDir/worker/<id>-worker.
        let workerRel = "worker/\(id)-worker"
        let workerURL = stageDir.appendingPathComponent(workerRel, isDirectory: false)
        try fm.createDirectory(at: workerURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        #if os(macOS)
        var slices: [URL] = []
        let sliceDir = tempRoot.appendingPathComponent("worker-slices", isDirectory: true)
        try fm.createDirectory(at: sliceDir, withIntermediateDirectories: true)
        for arch in architectures {
            let slice = sliceDir.appendingPathComponent("\(id)-worker.\(arch)")
            try DirectWorkers.build(
                root: BuildIO.root,
                moduleDirectory: moduleDir,
                output: slice,
                compiler: resolvedCompiler,
                target: "\(arch)-apple-macosx\(minimumMacOS)",
                sdk: resolvedSDK
            )
            slices.append(slice)
        }
        try BinarySlices.assemble(workerURL, slices)
        #else
        try DirectWorkers.build(
            root: BuildIO.root,
            moduleDirectory: moduleDir,
            output: workerURL,
            compiler: resolvedCompiler
        )
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: workerURL.path)
        #endif

        // 4. Sign native libraries and Worker binary before hashing into pack.json.
        #if os(macOS)
        if !skipSign {
            for dylib in nativeBinaryPaths {
                try BuildIO.run(["codesign", "--force", "--sign", "-", "--timestamp=none", dylib])
                try BuildIO.run(["codesign", "--verify", "--strict", "--all-architectures", dylib])
            }
            let signingID = try BuildSigning.workerIdentifier(rawManifest: raw, id: id)
            var signCmd = ["codesign", "--force", "--sign", "-", "--timestamp=none", "--identifier", signingID]
            if let entitlementURL {
                signCmd += ["--entitlements", entitlementURL.path]
            }
            signCmd.append(workerURL.path)
            try BuildIO.run(signCmd)
            try BuildIO.run(["codesign", "--verify", "--strict", "--all-architectures", workerURL.path])
        }
        #else
        _ = skipSign
        #endif

        // 5. Emit pack.json and verify inside staging directory, then install to cleanOutput.
        let stagedManifest = try BuildPackManifest.emit(
            manifestURL: manifestURL,
            packDirectory: stageDir,
            workerRelativePath: workerRel,
            architectures: architectures
        )

        return try installPackDirectory(from: stageDir, to: cleanOutput, tempRoot: tempRoot, id: stagedManifest.id)
    }

    static func minimumMacOS(frontend: [String: Any], requested: String?) throws -> String {
        if let requested, !requested.isEmpty {
            _ = try MGTBuildManifest.version(requested, "minimum-macos")
            return requested
        }
        if let rawMin = frontend["minimumMacOS"] {
            return try MGTBuildManifest.version(rawMin, "frontend.minimumMacOS")
        }
        return "26.0"
    }

    private static func resolveArchitectures(_ requested: [String], frontend: [String: Any]) throws -> [String] {
        let candidate: [String]
        if !requested.isEmpty {
            candidate = requested
        } else if let rawDeclared = frontend["architectures"], !(rawDeclared is NSNull) {
            let declared = try MGTBuildManifest.arches(rawDeclared, "frontend.architectures")
            candidate = declared.isEmpty ? [BuildIO.hostArchitecture] : declared
        } else {
            candidate = [BuildIO.hostArchitecture]
        }
        let valid = Set(["arm64", "x86_64"])
        guard !candidate.isEmpty, Set(candidate).count == candidate.count, candidate.allSatisfy(valid.contains) else {
            throw BuildToolError("Worker architectures must contain unique arm64/x86_64 values.")
        }
        return candidate
    }

    private static func contains(_ directory: URL, _ candidate: URL) -> Bool {
        let prefix = directory.path.hasSuffix("/") ? directory.path : directory.path + "/"
        return candidate.path == directory.path || candidate.path.hasPrefix(prefix)
    }

    /// A caller may publish to a missing/empty directory, or replace a
    /// previously verified pack for the same game. Unrelated content is not
    /// a pack revision and must never be moved or deleted by this builder.
    private static func replaceableDestination(_ destination: URL, id: String) throws -> Bool {
        guard let kind = GamePackValidator.nodeKind(atPath: destination.path) else { return false }
        guard kind == .directory else {
            throw BuildToolError("Pack output must be a real directory: \(destination.path)")
        }
        if try fm.contentsOfDirectory(atPath: destination.path).isEmpty { return true }
        let prior = try GamePackValidator.validatePack(at: destination)
        guard prior.id == id else {
            throw BuildToolError("Pack output belongs to a different game: \(prior.id)")
        }
        return true
    }

    static func installPackDirectory(from stageDir: URL, to destination: URL, tempRoot: URL, id: String) throws -> GamePackManifest {
        // The backup is a sibling of the disposable staging tree. Even a
        // failed rollback (including filesystem permission errors) cannot
        // erase the only surviving previous pack during staging cleanup.
        let backup = tempRoot.deletingLastPathComponent()
            .appendingPathComponent(tempRoot.lastPathComponent + "-previous-pack", isDirectory: true)
        // Recheck before renaming: the destination could have been created or
        // changed while the Worker was compiling.
        let hadExisting = try replaceableDestination(destination, id: id)
        if hadExisting { try fm.moveItem(at: destination, to: backup) }
        var installed = false
        let verified: GamePackManifest
        do {
            try fm.moveItem(at: stageDir, to: destination)
            installed = true
            verified = try GamePackValidator.validatePack(at: destination)
            try MGTBuildManifest.check(verified.id == id, "Published pack identity changed.")
        } catch {
            let publicationError = error
            do {
                if installed { try fm.moveItem(at: destination, to: stageDir) }
                if hadExisting { try fm.moveItem(at: backup, to: destination) }
            } catch {
                let recovery = hadExisting ? " Previous pack retained at \(backup.path)." : ""
                throw BuildToolError("Pack publication failed: \(publicationError). Rollback failed: \(error).\(recovery)")
            }
            throw publicationError
        }
        if hadExisting {
            do { try fm.removeItem(at: backup) }
            catch {
                FileHandle.standardError.write(Data("Previous pack retained at \(backup.path): \(error)\n".utf8))
            }
        }
        return verified
    }

    static func run(_ command: String, _ arguments: [String]) throws -> Bool {
        guard command == "build-pack" else { return false }
        let usage = "Usage: build-pack --module-dir <dir> --output <pack-dir> [--compiler <swiftc>] [--arch <arch>...] [--clang <clang>] [--sdk <sdk>] [--minimum-macos <ver>] [--skip-sign]"
        var moduleDirPath: String?
        var outputDirPath: String?
        var compiler: String?
        var arches: [String] = []
        var clang: String?
        var sdk: String?
        var minimumMacOS: String?
        var skipSign = false

        var index = 0
        while index < arguments.count {
            let flag = arguments[index]
            index += 1
            func next(_ option: String) throws -> String {
                guard index < arguments.count else { throw BuildToolError("Missing value for \(option)") }
                let value = arguments[index]
                index += 1
                return value
            }
            switch flag {
            case "--module-dir": moduleDirPath = try next(flag)
            case "--output": outputDirPath = try next(flag)
            case "--compiler": compiler = try next(flag)
            case "--arch": arches.append(try next(flag))
            case "--clang": clang = try next(flag)
            case "--sdk": sdk = try next(flag)
            case "--minimum-macos": minimumMacOS = try next(flag)
            case "--skip-sign": skipSign = true
            default: throw BuildToolError("\(usage)\nUnknown option: \(flag)")
            }
        }
        guard let moduleDirPath, let outputDirPath else {
            throw BuildToolError(usage)
        }
        let manifest = try buildPack(
            moduleDirectory: URL(fileURLWithPath: moduleDirPath),
            outputDirectory: URL(fileURLWithPath: outputDirPath),
            compiler: compiler,
            requestedArchitectures: arches,
            clang: clang,
            sdk: sdk,
            requestedMinimumMacOS: minimumMacOS,
            skipSign: skipSign
        )
        let summary: [String: Any] = [
            "id": manifest.id,
            "packVersion": manifest.packVersion,
            "packSchemaVersion": manifest.packSchemaVersion,
            "commandCount": manifest.commands.count,
            "fileCount": manifest.files.count,
            "output": URL(fileURLWithPath: outputDirPath).standardizedFileURL.path,
        ]
        let data = try JSONSerialization.data(withJSONObject: summary, options: [.sortedKeys, .withoutEscapingSlashes])
        print(String(decoding: data, as: UTF8.self))
        return true
    }
}
