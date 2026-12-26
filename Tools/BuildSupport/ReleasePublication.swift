import Foundation

/// Publication consumes the canonical, already verified candidate. Core keeps
/// its existing v-version/build tag lineage; each game owns a separate lineage.
enum BuildIndependentRelease {
    private struct Target {
        let kind: String
        let id: String
        let outputArguments: [String]

        init(_ arguments: [String]) throws {
            if arguments == ["core"] {
                kind = "core"; id = "core"; outputArguments = ["core"]
            } else if arguments.count == 2, arguments[0] == "pack",
                      MGTModuleManifestContract.matches(arguments[1], MGTModuleManifestContract.idPattern) {
                kind = "pack"; id = arguments[1]; outputArguments = ["pack", BuildIO.root.appendingPathComponent("Modules/\(arguments[1])").path]
            } else { throw BuildToolError("Expected core or pack GAME_ID.") }
        }
    }

    private struct Plan: Codable, Equatable {
        let kind, id, displayName, version, build, revision, shortRevision, tag, minimumMacOS: String
        let architectures: [String]
        var latest: Bool { kind == "core" }

        var notes: String {
            let product = latest ? "Core-only App. Install game packs separately." : "\(displayName) game pack. Requires compatible Core."
            return "Requires macOS \(minimumMacOS) or later (\(architectures.joined(separator: ", "))).\n\n\(product)\n\nSource: \(revision)\n"
        }
    }

    private struct Receipt: Decodable {
        let kind, id, version, build, revision, archive, sha256, verification: String
        let bytes: Int64
    }

    private static func git(_ args: String...) throws -> String {
        try BuildIO.run(["git", "-C", BuildIO.root.path] + args, capture: true)
            .trimmingCharacters(in: .newlines)
    }

    /// The checkout's fetch and push destinations must both designate the
    /// one GitHub repository that gh will publish to. get-url expands Git's
    /// URL rewrite configuration; a multi-URL remote cannot claim one tag.
    private static func requireRepository(_ env: [String: String], repository: String) throws -> String {
        func server(_ url: URLComponents) -> Bool {
            url.scheme?.lowercased() == "https" && url.host != nil &&
                url.user == nil && url.password == nil && url.query == nil && url.fragment == nil
        }
        guard let rawServer = env["GITHUB_SERVER_URL"], let expected = URLComponents(string: rawServer), server(expected),
              expected.path.isEmpty || expected.path == "/",
              MGTBuildManifest.matches(repository, "[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+"),
              !repository.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }) else {
            throw BuildToolError("Independent publication requires a valid GitHub repository identity.")
        }
        for (mode, urls) in [("fetch", try git("remote", "get-url", "--all", "origin")),
                             ("push", try git("remote", "get-url", "--push", "--all", "origin"))] {
            let lines = urls.split(separator: "\n")
            guard lines.count == 1, let observed = URLComponents(string: String(lines[0])), server(observed),
                  observed.host?.lowercased() == expected.host?.lowercased(),
                  (observed.port ?? 443) == (expected.port ?? 443),
                  ["/" + repository.lowercased(), "/" + repository.lowercased() + ".git"].contains(observed.percentEncodedPath.lowercased()) else {
                throw BuildToolError("Git origin \(mode) must designate exactly the dispatched GitHub repository.")
            }
        }
        let host = expected.host! + (expected.port.map { ":\($0)" } ?? "")
        return host + "/" + repository
    }

    private static func plist(_ data: Data) throws -> [String: Any] {
        try MGTBuildManifest.object(PropertyListSerialization.propertyList(from: data, format: nil), "Info.plist")
    }

    private static func coreBuild(_ raw: Any?, label: String) throws -> Int {
        guard let text = raw as? String, MGTBuildManifest.matches(text, "[1-9][0-9]*"), let build = Int(text) else {
            throw BuildToolError("Invalid CFBundleVersion in \(label).")
        }
        return build
    }

    private static func tagList(_ filter: String) throws -> [String] {
        try git("tag", "-l", filter).split(separator: "\n").map(String.init)
    }

    private static func plan(_ target: Target) throws -> Plan {
        let root = BuildIO.root
        let revision = try git("rev-parse", "--verify", "HEAD"), short = try git("rev-parse", "--short=8", "HEAD")
        if target.kind == "core" {
            let raw = try plist(Data(contentsOf: root.appendingPathComponent("Info.plist")))
            let version = try MGTBuildManifest.string(raw["CFBundleShortVersionString"], "CFBundleShortVersionString")
            try MGTBuildManifest.check(MGTBuildManifest.matches(version, "[0-9]+\\.[0-9]+\\.[0-9]+"), "Invalid CFBundleShortVersionString.")
            let build = try coreBuild(raw["CFBundleVersion"], label: "Info.plist")
            let tags = try tagList("v[0-9]*.[0-9]*.[0-9]*")
            for tag in tags {
                let previous = try plist(Data(git("show", "\(tag):Info.plist").utf8))
                try MGTBuildManifest.check(build > coreBuild(previous["CFBundleVersion"], label: tag),
                                           "CFBundleVersion \(build) is not higher than \(tag).")
            }
            let versionTag = "v\(version)"
            let tag = tags.contains(versionTag) ? "\(versionTag)+b\(build)" : versionTag
            try MGTBuildManifest.check(!tags.contains(tag), "\(tag) already exists.")
            let selection = try MGTBuildManifest.normalizedSelection(root: root, selection: ":core")
            let frontend = try MGTBuildManifest.object(selection["frontend"], "Core frontend")
            let app = try MGTBuildManifest.object(selection["app"], "Core app")
            return Plan(kind: "core", id: "core", displayName: try MGTBuildManifest.string(app["displayName"], "displayName"),
                        version: version, build: String(build), revision: revision, shortRevision: short, tag: tag,
                        minimumMacOS: try MGTBuildManifest.string(frontend["minimumMacOS"], "minimumMacOS"),
                        architectures: try BuildIO.strings(frontend["architectures"]))
        }

        let directory = root.appendingPathComponent("Modules/\(target.id)")
        let manifest = directory.appendingPathComponent("module.json")
        try MGTBuildManifest.check(manifest.resolvingSymlinksInPath().path == manifest.path &&
                                   GamePackValidator.nodeKind(atPath: manifest.path) == .regular,
                                   "Production pack module.json must be a real file under Modules/\(target.id).")
        let raw = try MGTBuildManifest.json(manifest)
        let metadata = try MGTModuleManifestContract.publicMetadata(raw: raw)
        let product = try MGTBuildManifest.json(root.appendingPathComponent("app.json"))
        try MGTBuildManifest.validateProductSchema(product)
        let bundled = try BuildIO.strings(product["modules"])
        try MGTBuildManifest.check(metadata["id"] as? String == target.id && !bundled.contains(target.id) &&
                                   raw["frontend"] == nil && MGTModuleManifestContract.hostCapabilities(raw: raw)?["workbench"] != nil,
                                   "Only an independent, unbundled production game pack can be released.")
        let version = try MGTBuildManifest.string(metadata["packVersion"], "packVersion")
        let prefix = "pack-\(target.id)-v", tag = prefix + version
        let next = version.split(separator: ".").map { Int($0)! }
        for previous in try tagList(prefix + "*") {
            let old = String(previous.dropFirst(prefix.count))
            try MGTBuildManifest.check(MGTModuleManifestContract.matches(old, MGTModuleManifestContract.packVersionPattern),
                                       "Invalid release tag in \(target.id) lineage: \(previous).")
            try MGTBuildManifest.check(old.split(separator: ".").map { Int($0)! }.lexicographicallyPrecedes(next),
                                       "Pack version \(version) is not higher than \(previous).")
        }
        let platform = try MGTBuildManifest.workerPlatform(raw)
        return Plan(kind: "pack", id: target.id, displayName: try MGTBuildManifest.string(metadata["displayName"], "displayName"),
                    version: version, build: "", revision: revision, shortRevision: short, tag: tag,
                    minimumMacOS: platform.minimumMacOS,
                    architectures: try platform.resolvedArchitectures([]))
    }

    private static func requireSource(_ revision: String) throws {
        try MGTBuildManifest.check(try git("rev-parse", "--verify", "HEAD") == revision,
                                   "Release checkout does not match the dispatched source.")
        try MGTBuildManifest.check(try git("status", "--porcelain=v1", "--untracked-files=normal").isEmpty,
                                   "Release checkout is not clean.")
    }

    private static func candidate(_ log: String, plan: Plan, directory: URL) throws -> (URL, URL, String) {
        let prefix = "MGT_ARTIFACT_RESULT "
        let records = log.split(separator: "\n").filter { $0.hasPrefix(prefix) }
        try MGTBuildManifest.check(records.count == 1, "Expected exactly one verified artifact receipt.")
        let receipt = try JSONDecoder().decode(Receipt.self, from: Data(records[0].dropFirst(prefix.count).utf8))
        try MGTBuildManifest.check(receipt.kind == plan.kind && receipt.id == plan.id && receipt.version == plan.version &&
                                   receipt.build == plan.build && receipt.revision == plan.shortRevision && receipt.verification == "local-macos",
                                   "Prepared artifact does not match the release plan.")
        let archive = URL(fileURLWithPath: receipt.archive).standardizedFileURL
        let checksum = URL(fileURLWithPath: archive.path + ".sha256")
        let actualParent = archive.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL
        try MGTBuildManifest.check(actualParent.path == directory.path && archive.pathExtension == "zip" &&
                                   GamePackValidator.nodeKind(atPath: archive.path) == .regular &&
                                   GamePackValidator.nodeKind(atPath: checksum.path) == .regular,
                                   "Prepared archive or checksum is missing from the candidate directory.")
        let digest = try GamePackValidator.sha256Hex(fileAt: archive)
        let bytes = try FileManager.default.attributesOfItem(atPath: archive.path)[.size] as! NSNumber
        try MGTBuildManifest.check(receipt.sha256 == digest && receipt.bytes == bytes.int64Value &&
                                   Data(contentsOf: checksum) == Data("\(digest)  \(archive.lastPathComponent)\n".utf8),
                                   "Prepared archive bytes or SHA-256 sidecar changed.")
        return (archive, checksum, digest)
    }

    private static func verifyCoreCandidate(_ archive: URL, digest: String, plan: Plan) throws {
        let selection = try MGTBuildManifest.normalizedSelection(root: BuildIO.root, selection: ":core")
        let app = try MGTBuildManifest.object(selection["app"], "Core app")
        _ = try ReleaseArchiveProof.verify(archive, checksum: digest, appName: plan.displayName,
            expectedInfo: [
                "CFBundleShortVersionString": plan.version, "CFBundleVersion": plan.build,
                "CFBundleIdentifier": try MGTBuildManifest.string(app["bundleIdentifier"], "bundleIdentifier"),
                "LSMinimumSystemVersion": plan.minimumMacOS, "LSArchitecturePriority": plan.architectures,
            ], expectedIdentity: [
                "sourceRevision": plan.revision, "sourceState": "clean", "origin": "ci",
                "productSelection": "core-only", "moduleIDs": [String](),
            ], modules: [])
    }

    // This is the future explicit main Release dispatch, not the ordinary
    // legacy Release workflow or a CI build. Keep it unwired until cutover.
    private static func publish(_ target: Target, destination: String) throws {
        let env = ProcessInfo.processInfo.environment
        guard env["GITHUB_ACTIONS"] == "true", env["GITHUB_EVENT_NAME"] == "workflow_dispatch",
              env["GITHUB_REF"] == "refs/heads/main",
              let revision = env["GITHUB_SHA"], let repository = env["GITHUB_REPOSITORY"] else {
            throw BuildToolError("Independent publication requires a main GitHub Actions release dispatch.")
        }
        try requireSource(revision)
        let releaseRepository = try requireRepository(env, repository: repository)
        _ = try git("fetch", "--tags", "origin")
        let selected = try plan(target)
        let directory = URL(fileURLWithPath: destination).standardizedFileURL
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let canonical = directory.resolvingSymlinksInPath().standardizedFileURL
        var buildEnv = env
        buildEnv["MGT_BUILD_TOOL"] = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL.path
        let script = BuildIO.root.appendingPathComponent("Tools/prepare_release_artifact.sh").path
        let output = try BuildIO.run(["bash", script] + target.outputArguments + [canonical.path], env: buildEnv, capture: true)
        print(output, terminator: "")
        // Never publish a stale plan or overwrite another immutable release.
        try requireSource(revision)
        _ = try requireRepository(env, repository: repository)
        _ = try git("fetch", "--tags", "origin")
        try MGTBuildManifest.check(try plan(target) == selected, "Release plan changed while preparing the artifact.")
        let (preparedArchive, _, digest) = try candidate(output, plan: selected, directory: canonical)
        if selected.latest { try verifyCoreCandidate(preparedArchive, digest: digest, plan: selected) }
        _ = try requireRepository(env, repository: repository)

        // Git refuses to overwrite an existing tag on a non-force push.
        // It can return success for an existing identical ref, so only a
        // porcelain new-tag receipt establishes ownership of this publication.
        let ref = "refs/tags/\(selected.tag)"
        let claim: String
        do {
            claim = try git("push", "--porcelain", "origin", "\(revision):\(ref)")
        } catch {
            throw BuildToolError("Tag claim for \(selected.tag) at \(revision) failed or is unknown. No upload was started; inspect the remote tag and release before manual recovery.\n\(error)")
        }
        let created = claim.split(separator: "\n").contains { line in
            let fields = line.split(separator: "\t")
            return fields.count >= 2 && fields[0] == "*" && fields[1].hasSuffix(":" + ref)
        }
        try MGTBuildManifest.check(created, "Release tag \(selected.tag) already existed; inspect its release before any same-revision manual recovery.")
        do {
            _ = try requireRepository(env, repository: repository)
            let remote = try git("ls-remote", "--refs", "--exit-code", "origin", ref)
            try MGTBuildManifest.check(remote == "\(revision)\t\(ref)", "The claimed release tag does not point to the dispatched source.")
            let (archive, checksum, _) = try candidate(output, plan: selected, directory: canonical)
            let title = selected.latest ? selected.tag : "\(selected.displayName) Pack v\(selected.version)"
            try BuildIO.run(["gh", "release", "create", selected.tag, archive.path, checksum.path,
                             "--repo", releaseRepository, "--verify-tag", "--title", title, "--notes", selected.notes,
                             selected.latest ? "--latest=true" : "--latest=false"])
        } catch {
            throw BuildToolError("Release tag \(selected.tag) was claimed at \(revision). Inspect the release and any draft; recover manually with the same verified artifact and tag, never reassign the tag.\n\(error)")
        }
    }

    static func run(_ command: String, _ args: [String]) throws -> Bool {
        switch command {
        case "plan-independent-release":
            let selected = try plan(Target(args))
            let data = try JSONEncoder().encode(selected)
            print(String(decoding: data, as: UTF8.self))
        case "publish-independent-release":
            guard let destination = args.last, args.count >= 2 else {
                throw BuildToolError("Usage: publish-independent-release core OUTPUT_DIR | pack GAME_ID OUTPUT_DIR")
            }
            try publish(Target(Array(args.dropLast())), destination: destination)
        default: return false
        }
        return true
    }
}
