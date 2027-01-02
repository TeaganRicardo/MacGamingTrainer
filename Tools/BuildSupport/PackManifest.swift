import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Emit and verify standalone `pack.json` manifests from module metadata and a
/// staged pack directory. Uses the exact same `GamePackManifest` and
/// `GamePackValidator` types compiled into Core.
enum BuildPackManifest {
    private static let fm = FileManager.default

    static func emit(
        manifestURL: URL,
        packDirectory: URL,
        workerRelativePath: String,
        architectures: [String],
        outputURL: URL? = nil
    ) throws -> GamePackManifest {
        let resolvedPack = packDirectory.standardizedFileURL
        guard let rootKind = GamePackValidator.nodeKind(atPath: resolvedPack.path) else {
            throw BuildToolError("Pack directory does not exist: \(resolvedPack.path)")
        }
        guard rootKind != .symlink else {
            throw BuildToolError("Pack directory must not be a symlink: \(resolvedPack.lastPathComponent)")
        }
        guard rootKind == .directory else {
            throw BuildToolError("Pack path is not a directory: \(resolvedPack.path)")
        }
        let manifest = try project(manifestURL: manifestURL, workerRelativePath: workerRelativePath,
                                   architectures: architectures, collectFiles: { try collectFiles(in: resolvedPack) }) { path in
            try Data(contentsOf: resolvedPack.appendingPathComponent(path))
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        var encoded = try encoder.encode(manifest)
        encoded.append(10)

        let destination = (outputURL ?? resolvedPack.appendingPathComponent(GamePackManifest.fileName)).standardizedFileURL
        _ = try GamePackValidator.validateManifestData(encoded)
        try encoded.write(to: destination, options: .atomic)
        if destination == resolvedPack.appendingPathComponent(GamePackManifest.fileName).standardizedFileURL {
            return try GamePackValidator.validatePack(at: resolvedPack)
        }
        return manifest
    }

    /// Check the current source declarations, not a hypothetical built Pack.
    /// No manifest is written and there are no fabricated binary/file proofs.
    static func validateSourceDeclaration(manifestURL: URL) throws {
        let source = manifestURL.deletingLastPathComponent()
        let raw = try MGTBuildManifest.json(manifestURL)
        let id = try MGTBuildManifest.string(raw["id"], "id")
        var sources: [String: URL] = [:]
        for resource in try MGTBuildManifest.appResources(raw) {
            sources[resource.destination] = try resource.resolve(in: source)
        }
        func readResource(_ name: String) throws -> Data {
            guard let url = sources[name] else { throw BuildToolError("Missing declared source resource: \(name)") }
            return try Data(contentsOf: url)
        }
        let declaration = try project(manifestURL: manifestURL, workerRelativePath: "worker/\(id)-worker",
                                      architectures: [], collectFiles: nil, resource: readResource)
        _ = try GamePackValidator.validateDeclaration(declaration)
        guard let workbench = try GamePackWorkbench.load(for: declaration, resource: readResource) else { return }
        // Fixed Core semantics use the same vocabulary in every new source.
        // Published archives keep their declared labels and remain readable.
        func sharedTitle(_ title: String?, _ expected: String, _ control: String) throws {
            if let title, title != expected { throw BuildToolError("\(id): \(control) must use \(expected).") }
        }
        if let speed = workbench.speed {
            try sharedTitle(speed.title, "host.control.gameSpeed", speed.id)
        }
        for multiplier in workbench.rows.compactMap(\.multiplier) {
            try sharedTitle(multiplier.resetTitle, "host.control.reset", multiplier.id + ".resetTitle")
        }
        var displayedTitles: [String: [String: String]] = ["en": [:], "zh-CN": [:]]
        let root = BuildManifest.root()
        var tables: [String: [String: String]] = [:]
        for language in ["en", "zh-CN"] {
            var merged = hostStringEntries(language: language, root: root)
            let packEntries = try TrainerJSON.moduleStringEntries(readResource("\(id).\(language).json"))
            for (key, value) in packEntries { merged[key] = value }
            tables[language] = merged
        }
        func recordMetricTitle(_ key: String, for controlID: String) throws {
            for language in ["en", "zh-CN"] {
                let resolved = (tables[language]?[key] ?? key).trimmingCharacters(in: .whitespacesAndNewlines)
                let normalized = resolved.lowercased()
                if let previous = displayedTitles[language]?[normalized] {
                    throw BuildToolError("\(id): duplicate metric title \"\(resolved)\" in \(language) (\(previous), \(controlID)).")
                }
                displayedTitles[language]?[normalized] = controlID
            }
        }
        for case .metrics(let metrics, _) in workbench.sections.flatMap(\.groups) {
            for metric in metrics {
                try sharedTitle(metric.resetTitle, "host.control.reset", metric.id + ".resetTitle")
                try sharedTitle(metric.relative?.resetTitle, "host.control.reset", metric.id + ".relative.resetTitle")
                // Released archives may hold cards that only show a number. Current sources may not.
                if metric.edit == nil { throw BuildToolError("\(id): \(metric.id) needs edit. Every number card is editable.") }
                if metric.style == .vital, metric.maximumEdit == nil {
                    throw BuildToolError("\(id): \(metric.id) needs maximumEdit. Every number card is editable.")
                }
                try recordMetricTitle(metric.title, for: metric.id)
                if let maximum = metric.maximumEdit {
                    guard let maximumTitle = maximum.title else {
                        throw BuildToolError("\(id): \(maximum.id) needs title. Every vital maximum is searchable.")
                    }
                    try recordMetricTitle(maximumTitle, for: maximum.id)
                }
            }
        }
        // Released archives keep these fields, so only the current sources refuse them.
        if let path = declaration.capabilities.workbench,
           let page = try MGTMetadataJSON.decode(readResource(path)) as? [String: Any],
           let sections = page["sections"] as? [[String: Any]],
           sections.flatMap({ $0["groups"] as? [[String: Any]] ?? [] }).contains(where: { $0["columns"] != nil }) {
            throw BuildToolError("\(id): remove columns from metrics groups. Core gives every game the same cards.")
        }
        guard let shortcuts = workbench.shortcuts else { return }
        guard shortcuts.slots == nil, shortcuts.storageVersion == nil, shortcuts.actionPrefix == nil else {
            throw BuildToolError("\(id): remove shortcuts.slots, storageVersion and actionPrefix. Core orders shortcuts by the page.")
        }
    }

    private static func hostStringEntries(language: String, root: URL) -> [String: String] {
        let url = root.appendingPathComponent("Resources/Localization/\(language).lproj/Host.strings")
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [:] }
        var entries: [String: String] = [:]
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix("\""), line.hasSuffix("\";"),
                  let split = line.range(of: "\" = \"") else { continue }
            let key = String(line[line.index(after: line.startIndex)..<split.lowerBound])
            let valueStart = split.upperBound
            let valueEnd = line.index(line.endIndex, offsetBy: -2)
            guard valueStart <= valueEnd else { continue }
            let rawValue = String(line[valueStart..<valueEnd])
            entries[key] = rawValue
                .replacingOccurrences(of: "\\\"", with: "\"")
                .replacingOccurrences(of: "\\\\", with: "\\")
        }
        return entries
    }

    private static func project(
        manifestURL: URL, workerRelativePath: String, architectures: [String],
        collectFiles: (() throws -> [GamePackManifest.FileEntry])?, resource: (String) throws -> Data
    ) throws -> GamePackManifest {
        let manifestData = try Data(contentsOf: manifestURL)
        guard let raw = try MGTMetadataJSON.decode(manifestData) as? [String: Any] else {
            throw BuildToolError("Module manifest must be a JSON object: \(manifestURL.path)")
        }
        let metadata = try MGTModuleManifestContract.publicMetadata(raw: raw)
        let id = metadata["id"] as! String
        let displayName = metadata["displayName"] as! String
        let packVersion = metadata["packVersion"] as! String
        let moduleProtocolVersion = metadata["protocolVersion"] as! Int
        let rawTarget = metadata["targetApplication"] as! [String: Any]
        let targetApp = GamePackManifest.TargetApplication(
            processName: rawTarget["processName"] as! String,
            bundleIdentifier: rawTarget["bundleIdentifier"] as! String,
            executablePathSuffix: rawTarget["executablePathSuffix"] as? String
        )

        guard let rawCapabilities = try MGTModuleManifestContract.hostCapabilities(raw: raw) else {
            throw BuildToolError("Module manifest requires hostCapabilities to emit pack.json: \(manifestURL.path)")
        }

        // Validate the standalone Worker platform before binding generation.
        let effectiveArches = try MGTBuildManifest.workerPlatform(raw).resolvedArchitectures(architectures)
        let commandsURL = manifestURL.deletingLastPathComponent().resolvingSymlinksInPath()
            .appendingPathComponent("commands.json")
        let binding = try commands(commandsURL, manifest: raw)
        // Controls belong to the Worker binding. Only validated admission
        // fields cross into the public Pack manifest.
        let rows = binding.rows.map { $0.filter { $0.key != "controls" } }
        let commandRules = try JSONDecoder().decode([TrainerCommandRule].self,
                                                    from: JSONSerialization.data(withJSONObject: rows))
        // Validate command rules before writing pack.json.
        _ = try TrainerCommandAdmissionTable(packCommands: commandRules)

        let appDestinations = try MGTBuildManifest.appResources(raw).map(\.destination)
        let requirements = try MGTModuleManifestContract.object(raw["buildRequirements"] ?? [:], "buildRequirements")
        let timeWarp = try MGTModuleManifestContract.bool(requirements["processTimeWarp"], false, "processTimeWarp")
        let nativeLibraries = try MGTBuildManifest.normalizedNativeLibraries(raw, module: manifestURL.deletingLastPathComponent())
        let nativeDestinations = MGTBuildManifest.nativeResourceDestinations(nativeLibraries, processTimeWarp: timeWarp)
        let resources = (appDestinations + nativeDestinations).sorted()
        try MGTBuildManifest.validateDestinations(resources)
        try MGTBuildManifest.validateResidentResources(rawCapabilities, resources: Set(resources))
        let capabilities = GamePackManifest.HostCapabilities(
            recoversLostOutcomes: rawCapabilities["recoversLostOutcomes"] as! Bool,
            quitResetSettingsPaths: rawCapabilities["quitResetSettingsPaths"] as! [String],
            presentationKeyPrefix: rawCapabilities["presentationKeyPrefix"] as! String,
            sidebarIconResource: rawCapabilities["sidebarIconResource"] as? String,
            workbench: rawCapabilities["workbench"] as? String,
            residentResources: Set((rawCapabilities["residentResources"] as? [String] ?? [])
                + nativeDestinations.filter { $0.hasSuffix(".dylib") }).sorted()
        )

        let saveManagement: GamePackManifest.SaveManagement?
        if let rawSave = raw["saveManagement"], !(rawSave is NSNull) {
            var mergedSave = try MGTModuleManifestContract.object(rawSave, "saveManagement")
            if let defaults = metadata["saveManagement"] as? [String: Any] {
                for key in ["hotBackup", "restorePolicy", "stagedRestore"] where mergedSave[key] == nil {
                    mergedSave[key] = defaults[key]
                }
            }
            let saveData = try JSONSerialization.data(withJSONObject: mergedSave)
            saveManagement = try JSONDecoder().decode(GamePackManifest.SaveManagement.self, from: saveData)
        } else {
            saveManagement = nil
        }

        let supportedBuild: GamePackManifest.SupportedBuild?
        if let rawBuild = raw["supportedBuild"], !(rawBuild is NSNull) {
            let buildObject = try MGTModuleManifestContract.object(rawBuild, "supportedBuild")
            var runtimeBuild: [String: Any] = [:]
            for key in ["architecture", "uuid", "originalExecutableSHA256", "steamBuildID",
                        "contentBuildInfo", "bundleVersion", "buildVersion"] {
                if let value = buildObject[key] { runtimeBuild[key] = value }
            }
            let buildData = try JSONSerialization.data(withJSONObject: runtimeBuild)
            supportedBuild = try JSONDecoder().decode(GamePackManifest.SupportedBuild.self, from: buildData)
        } else {
            supportedBuild = nil
        }

        let cleanWorkerPath = try MGTModuleManifestContract.relative(workerRelativePath, "worker path")
        let signingIdentifier = try BuildSigning.workerIdentifier(rawManifest: raw, id: id)

        let files = try collectFiles?()
        let workerHash: String
        if let files {
            guard let entry = files.first(where: { $0.path == cleanWorkerPath }) else {
                throw BuildToolError("Staged worker binary missing from pack directory: \(cleanWorkerPath)")
            }
            workerHash = entry.sha256
        } else {
            workerHash = "" // No compiled worker, and no serialized manifest.
        }
        let worker = GamePackManifest.WorkerBinary(
            path: cleanWorkerPath,
            architectures: effectiveArches,
            sha256: workerHash,
            signingIdentifier: signingIdentifier
        )

        let workbench = try capabilities.workbench.map { path in
            try GamePackWorkbench.readDeclaration(
                path: MGTModuleManifestContract.relative(path, "workbench path"), id: id, resources: resources,
                commands: Set(commandRules.map(\.name)), prefix: capabilities.presentationKeyPrefix, resource: resource)
        }
        return GamePackManifest(
            packSchemaVersion: GamePackManifest.currentSchemaVersion,
            id: id,
            displayName: displayName,
            packVersion: packVersion,
            moduleProtocolVersion: moduleProtocolVersion,
            hostProtocolRange: GamePackValidator.defaultCoreHostRange,
            requiredCoreCapabilities: ["file_channel_v1"] + (workbench?.requiredCoreCapabilities ?? []),
            worker: worker,
            targetApplication: targetApp,
            steamAppId: raw["steamAppId"] as? String,
            saveManagement: saveManagement,
            supportedBuild: supportedBuild,
            capabilities: capabilities,
            commands: commandRules,
            resources: resources,
            files: files ?? []
        )
    }

    private static func collectFiles(in root: URL) throws -> [GamePackManifest.FileEntry] {
        var entries: [GamePackManifest.FileEntry] = []
        var observedPaths = Set<String>()
        var stack: [(url: URL, prefix: String)] = [(root, "")]
        while let current = stack.popLast() {
            let names = try fm.contentsOfDirectory(atPath: current.url.path).sorted()
            for name in names {
                let child = current.url.appendingPathComponent(name)
                let rel = current.prefix.isEmpty ? name : current.prefix + "/" + name
                try GamePackValidator.recordObservedPath(rel, seen: &observedPaths)
                guard let kind = GamePackValidator.nodeKind(atPath: child.path) else {
                    throw BuildToolError("Cannot stat staged pack file: \(rel)")
                }
                if kind == .symlink { throw BuildToolError("Pack directory must not contain symlinks: \(rel)") }
                if current.prefix.isEmpty && name == GamePackManifest.fileName {
                    guard kind == .regular else {
                        throw BuildToolError("\(GamePackManifest.fileName) must be a regular file.")
                    }
                    continue
                }
                if name.precomposedStringWithCanonicalMapping.lowercased() == ".ds_store" {
                    guard kind == .regular else {
                        throw BuildToolError("Unsupported non-regular .DS_Store entry in pack directory: \(rel)")
                    }
                    continue
                }
                if kind == .directory {
                    stack.append((child, rel))
                } else if kind == .regular {
                    let data = try Data(contentsOf: child, options: .mappedIfSafe)
                    let digest = try GamePackValidator.sha256Hex(of: data)
                    entries.append(GamePackManifest.FileEntry(path: rel, sha256: digest, bytes: Int64(data.count)))
                } else {
                    throw BuildToolError("Unsupported non-regular file in pack directory: \(rel)")
                }
            }
        }
        return entries.sorted { $0.path < $1.path }
    }

    static func run(_ command: String, _ arguments: [String]) throws -> Bool {
        switch command {
        case "validate-pack-declarations":
            guard arguments == ["--all"] else { throw BuildToolError("Usage: validate-pack-declarations --all") }
            let root = BuildManifest.root()
            // Keep the same module/command metadata and source path checks as
            // the actual producer, then read the declared workbench resources.
            try BuildManifest.validate(["--all"], root: root, validateDeclaration: validateSourceDeclaration)
            return true
        case "emit-pack-manifest":
            var manifestPath: String?
            var packDirPath: String?
            var workerRelPath: String?
            var outputPath: String?
            var arches: [String] = []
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
                case "--manifest": manifestPath = try next(flag)
                case "--pack-dir": packDirPath = try next(flag)
                case "--worker": workerRelPath = try next(flag)
                case "--arch": arches.append(try next(flag))
                case "--output": outputPath = try next(flag)
                default: throw BuildToolError("Unknown emit-pack-manifest option: \(flag)")
                }
            }
            guard let manifestPath, let packDirPath, let workerRelPath else {
                throw BuildToolError("Usage: emit-pack-manifest --manifest <module.json> --pack-dir <dir> --worker <relpath> [--arch <arch>...] [--output <pack.json>]")
            }
            _ = try emit(
                manifestURL: URL(fileURLWithPath: manifestPath),
                packDirectory: URL(fileURLWithPath: packDirPath),
                workerRelativePath: workerRelPath,
                architectures: arches,
                outputURL: outputPath.map { URL(fileURLWithPath: $0) }
            )
            return true
        case "verify-pack":
            try BuildPackArtifact.verify(arguments)
            return true
        default:
            return false
        }
    }
}
