import Foundation

/// Explicit filesystem location of a verified standalone game pack.
///
/// Resolving Worker executables, manifests, and declared pack resources from a
/// `GamePackLocation` decouples Host runtime loading from `Bundle.main`.
package struct GamePackLocation: Hashable, Sendable {
    package let rootURL: URL
    package let manifest: GamePackManifest
    let workbench: GamePackWorkbench?

    private init(rootURL: URL, manifest: GamePackManifest, workbench: GamePackWorkbench?) {
        self.rootURL = rootURL
        self.manifest = manifest
        self.workbench = workbench
    }

    package static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.rootURL == rhs.rootURL && lhs.manifest == rhs.manifest
    }
    package func hash(into hasher: inout Hasher) {
        hasher.combine(rootURL)
        hasher.combine(manifest)
    }

    /// Validates an on-disk standalone game pack before trusting its manifest,
    /// Worker binary path, or declared resources.
    package static func loadStandalonePack(
        at directory: URL,
        supportedHostRange: GamePackManifest.ProtocolRange = GamePackValidator.defaultCoreHostRange,
        supportedCoreCapabilities: Set<String> = GamePackValidator.defaultCoreCapabilities
    ) throws -> GamePackLocation {
        let checked = try GamePackValidator.identifyPack(
            at: directory,
            supportedHostRange: supportedHostRange,
            supportedCoreCapabilities: supportedCoreCapabilities
        )
        let root = directory.standardizedFileURL.resolvingSymlinksInPath()
        return GamePackLocation(rootURL: root, manifest: checked.manifest, workbench: checked.workbench)
    }

    package var moduleID: String { manifest.id }
    package var manifestURL: URL { rootURL.appendingPathComponent(GamePackManifest.fileName) }
    package var workerExecutableURL: URL { rootURL.appendingPathComponent(manifest.worker.path) }

    /// A resource must be declared and a readable regular non-symlink file.
    package func resourceURL(relativePath: String) -> URL? {
        guard Self.isSafeRelativePath(relativePath), manifest.resources.contains(relativePath) else { return nil }
        return Self.resolveRegularFile(under: rootURL, relativePath: relativePath)
    }

    package func resourceData(relativePath: String) -> Data? {
        guard let url = resourceURL(relativePath: relativePath) else { return nil }
        return try? Data(contentsOf: url)
    }

    package func makeDescriptor(
        coreHostRange: BackendHostProtocolRange = BackendHostProtocolRange(
            minimum: MGTModuleManifestContract.minimumHostProtocolVersion,
            maximum: MGTModuleManifestContract.hostProtocolVersion
        )
    ) throws -> GameModuleDescriptor {
        return try manifest.makeDescriptor(coreHostRange: coreHostRange)
    }

    package func makeCommandAdmissionTable() throws -> TrainerCommandAdmissionTable {
        return try manifest.makeCommandAdmissionTable()
    }

    private static func isSafeRelativePath(_ value: String) -> Bool {
        guard !value.isEmpty,
              !value.hasPrefix("/"),
              !value.contains("\\"),
              !value.contains("\0")
        else {
            return false
        }
        let components = value.split(separator: "/", omittingEmptySubsequences: false)
        return !components.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." })
    }

    private static func resolveRegularFile(under root: URL, relativePath: String) -> URL? {
        guard GamePackValidator.nodeKind(atPath: root.standardizedFileURL.path) == .directory else { return nil }
        let canonicalRoot = root.standardizedFileURL.resolvingSymlinksInPath()
        guard GamePackValidator.nodeKind(atPath: canonicalRoot.path) == .directory else { return nil }

        let components = relativePath.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        var cursor = canonicalRoot
        for (index, segment) in components.enumerated() {
            let isLeaf = index == components.count - 1
            cursor = cursor.appendingPathComponent(segment, isDirectory: !isLeaf)
            guard let kind = GamePackValidator.nodeKind(atPath: cursor.path) else { return nil }
            if isLeaf {
                guard kind == .regular else { return nil }
            } else {
                guard kind == .directory else { return nil }
            }
        }

        let resolved = cursor.standardizedFileURL.resolvingSymlinksInPath()
        let prefix = canonicalRoot.path.hasSuffix("/") ? canonicalRoot.path : canonicalRoot.path + "/"
        guard resolved.path.hasPrefix(prefix), FileManager.default.isReadableFile(atPath: resolved.path) else {
            return nil
        }
        return resolved
    }
}
