import Foundation

/// Publication consumes the canonical, already verified candidate. Core keeps
/// its existing v-version/build tag lineage; each game owns a separate lineage.
enum BuildIndependentRelease {
    private struct Target {
        let kind: String
        let id: String

        init(_ arguments: [String]) throws {
            if arguments == ["core"] {
                kind = "core"; id = "core"
            } else if arguments.count == 2, arguments[0] == "pack",
                      MGTModuleManifestContract.matches(arguments[1], MGTModuleManifestContract.idPattern) {
                kind = "pack"; id = arguments[1]
            } else { throw BuildToolError("Expected core or pack GAME_ID.") }
        }
    }

    private struct Plan: Codable, Equatable {
        let kind, id, displayName, version, build, revision, shortRevision, tag, minimumMacOS: String
        let architectures: [String]
        var latest: Bool { kind == "core" }
        var archiveName: String {
            latest ? "MacGamingTrainer-Core-\(version)-b\(build)-\(shortRevision).zip"
                   : "MacGamingTrainer-\(id)-\(version)-\(shortRevision).zip"
        }

        /// What a player has to know before downloading. What changed is written by hand.
        func notes(repository: String) throws -> String {
            var lines: [String]
            if latest {
                lines = ["The App, without any game. Add a module for each game you play."]
            } else {
                let source = try MGTBuildManifest.json(BuildIO.root.appendingPathComponent("Modules/\(id)/module.json"))
                let build = source["supportedBuild"] as? [String: Any] ?? [:]
                let steam = (build["steamBuildID"] as? String).map { "Steam build \($0)" }
                let game = (build["buildVersion"] ?? build["bundleVersion"]) as? String
                let supported = game.map { version in version + (steam.map { " (\($0))" } ?? "") } ?? steam
                lines = ["The module for \(displayName)" + (supported.map { " \($0). It cannot connect to another version of the game." } ?? ".")]
                // The published App that admitted this module. Two builds can share a version.
                let app = try MGTBuildManifest.json(BuildIO.root.appendingPathComponent("tests/fixtures/core_compatibility/release.json"))
                let version = try MGTBuildManifest.string(app["version"], "App version")
                let number = try MGTBuildManifest.string(app["build"], "App build"), tag = try MGTBuildManifest.string(app["tag"], "App tag")
                lines.append("Tested with [App \(version) (build \(number))](https://\(repository)/releases/tag/\(tag)). If your App is older, update it first.")
            }
            lines += ["[How to install](https://\(repository)#download) · [安装说明](https://\(repository)/blob/main/docs/README.zh-CN.md)",
                      "Requires macOS \(minimumMacOS) or later (\(architectures.joined(separator: ", "))).", "Source: \(revision)"]
            return lines.joined(separator: "\n\n") + "\n"
        }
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

    private static func candidate(_ path: String, digest: String, plan: Plan) throws -> (URL, URL) {
        let input = URL(fileURLWithPath: path).standardizedFileURL
        let archive = input.deletingLastPathComponent().resolvingSymlinksInPath().appendingPathComponent(input.lastPathComponent)
        let checksum = URL(fileURLWithPath: archive.path + ".sha256")
        try MGTBuildManifest.check(archive.lastPathComponent == plan.archiveName &&
                                   GamePackValidator.nodeKind(atPath: archive.path) == .regular &&
                                   GamePackValidator.nodeKind(atPath: checksum.path) == .regular,
                                   "Tested archive name or checksum does not match the release plan.")
        try MGTBuildManifest.check(MGTBuildManifest.matches(digest, "[0-9a-f]{64}") &&
                                   GamePackValidator.sha256Hex(fileAt: archive) == digest &&
                                   Data(contentsOf: checksum) == Data("\(digest)  \(archive.lastPathComponent)\n".utf8),
                                   "Tested archive bytes or SHA-256 sidecar changed.")
        if plan.latest {
            try verifyCoreCandidate(archive, digest: digest, plan: plan)
        } else {
            // The trusted Build 2 run verifies the sealed signed contents and
            // the Release workflow re-verifies the extracted pack. Bind this
            // immutable ZIP to the declared product before claiming its tag.
            let bytes = try ReleaseArchiveProof.archiveMember("\(plan.id).pack/pack.json", in: archive)
            let manifest = try JSONDecoder().decode(GamePackManifest.self, from: bytes)
            let source = try MGTBuildManifest.json(BuildIO.root.appendingPathComponent("Modules/\(plan.id)/module.json"))
            let metadata = try MGTModuleManifestContract.publicMetadata(raw: source)
            try MGTBuildManifest.check(manifest.id == plan.id && manifest.packVersion == plan.version &&
                                       manifest.moduleProtocolVersion == metadata["protocolVersion"] as? Int &&
                                       Set(manifest.worker.architectures) == Set(plan.architectures),
                                       "Tested Pack identity does not match the release plan.")
        }
        return (archive, checksum)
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

    /// Publication consumes the previously accepted inner ZIP, never another build.
    private static func publish(_ target: Target, archive: String, digest: String) throws {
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
        _ = try candidate(archive, digest: digest, plan: selected)
        // Never publish a stale plan or overwrite another immutable release.
        try requireSource(revision)
        _ = try requireRepository(env, repository: repository)
        _ = try git("fetch", "--tags", "origin")
        try MGTBuildManifest.check(try plan(target) == selected, "Release plan changed while verifying the artifact.")
        _ = try requireRepository(env, repository: repository)
        // Nothing may fail for its text once the tag is claimed.
        let notes = try selected.notes(repository: releaseRepository)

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
            let (archive, checksum) = try candidate(archive, digest: digest, plan: selected)
            let title = selected.latest ? selected.tag : "\(selected.displayName) Pack v\(selected.version)"
            try BuildIO.run(["gh", "release", "create", selected.tag, archive.path, checksum.path,
                             "--repo", releaseRepository, "--verify-tag", "--title", title, "--notes", notes,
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
        case "verify-tested-independent-release", "publish-independent-release":
            guard args.count >= 3 else {
                throw BuildToolError("Usage: \(command) core ARCHIVE SHA256 | pack GAME_ID ARCHIVE SHA256")
            }
            let target = try Target(Array(args.dropLast(2)))
            let archive = args[args.count - 2], digest = args.last!
            if command == "publish-independent-release" {
                try publish(target, archive: archive, digest: digest)
            } else {
                let selected = try plan(target)
                _ = try candidate(archive, digest: digest, plan: selected)
                print("Tested release archive verified: \(selected.tag) \(digest)")
            }
        default: return false
        }
        return true
    }
}
