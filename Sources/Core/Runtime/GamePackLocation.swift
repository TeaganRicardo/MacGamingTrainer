import Foundation

/// Explicit filesystem location of a game module pack or legacy bundled module.
///
/// Resolving Worker executables, manifests, and declared pack resources from a
/// `GamePackLocation` decouples Host runtime loading from `Bundle.main`.
package struct GamePackLocation: Hashable, Sendable {
    private enum Layout: Hashable, Sendable {
        case standalonePack(root: URL, manifest: GamePackManifest)
        case bundled(moduleID: String, workerExecutable: URL, manifestURL: URL, resourceRoot: URL)
    }

    private let layout: Layout
    let workbench: GamePackWorkbench?

    private init(layout: Layout, workbench: GamePackWorkbench? = nil) {
        self.layout = layout
        self.workbench = workbench
    }

    package static func == (lhs: Self, rhs: Self) -> Bool { lhs.layout == rhs.layout }
    package func hash(into hasher: inout Hasher) { hasher.combine(layout) }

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
        return GamePackLocation(layout: .standalonePack(root: root, manifest: checked.manifest), workbench: checked.workbench)
    }

    /// Resolves the legacy in-bundle layout (`Contents/Helpers/<id>-worker` and
    /// `Contents/Resources/Modules/<id>/`) inside an `.app` bundle.
    package static func bundled(
        moduleID: String,
        contentsURL: URL = Bundle.main.bundleURL.appendingPathComponent("Contents")
    ) -> GamePackLocation {
        let cleanContents = contentsURL.standardizedFileURL
        return GamePackLocation(
            layout: .bundled(
                moduleID: moduleID,
                workerExecutable: cleanContents.appendingPathComponent("Helpers/\(moduleID)-worker", isDirectory: false),
                manifestURL: cleanContents.appendingPathComponent(
                    "Resources/Modules/\(moduleID)/module.json",
                    isDirectory: false
                ),
                resourceRoot: cleanContents.appendingPathComponent(
                    "Resources/Modules/\(moduleID)",
                    isDirectory: true
                )
            )
        )
    }

    package var moduleID: String {
        switch layout {
        case .standalonePack(_, let manifest):
            return manifest.id
        case .bundled(let moduleID, _, _, _):
            return moduleID
        }
    }

    package var rootURL: URL {
        switch layout {
        case .standalonePack(let root, _):
            return root
        case .bundled(_, _, _, let resourceRoot):
            return resourceRoot
        }
    }

    package var manifestURL: URL {
        switch layout {
        case .standalonePack(let root, _):
            return root.appendingPathComponent(GamePackManifest.fileName, isDirectory: false)
        case .bundled(_, _, let manifestURL, _):
            return manifestURL
        }
    }

    package var workerExecutableURL: URL {
        switch layout {
        case .standalonePack(let root, let manifest):
            return root.appendingPathComponent(manifest.worker.path, isDirectory: false)
        case .bundled(_, let workerExecutable, _, _):
            return workerExecutable
        }
    }

    package var manifest: GamePackManifest? {
        switch layout {
        case .standalonePack(_, let manifest):
            return manifest
        case .bundled:
            return nil
        }
    }

    /// Returns a readable regular non-symlink resource URL inside this location.
    /// Standalone packs additionally restrict lookups to resources declared in `pack.json`.
    package func resourceURL(relativePath: String) -> URL? {
        guard Self.isSafeRelativePath(relativePath) else { return nil }
        switch layout {
        case .standalonePack(let root, let manifest):
            guard manifest.resources.contains(relativePath) else { return nil }
            return Self.resolveRegularFile(under: root, relativePath: relativePath)
        case .bundled(let moduleID, _, _, let resourceRoot):
            guard Self.isSafeSegment(moduleID) else { return nil }
            return Self.resolveRegularFile(under: resourceRoot, relativePath: relativePath)
        }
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
        guard let manifest else {
            throw GamePackValidationError.unreadableManifest(
                "Bundled location '\(moduleID)' does not provide a pack.json manifest."
            )
        }
        return try manifest.makeDescriptor(coreHostRange: coreHostRange)
    }

    package func makeCommandAdmissionTable(includeSharedDefaults: Bool = false) throws -> TrainerCommandAdmissionTable {
        guard let manifest else {
            throw GamePackValidationError.unreadableManifest(
                "Bundled location '\(moduleID)' does not provide a pack.json manifest."
            )
        }
        return try manifest.makeCommandAdmissionTable(includeSharedDefaults: includeSharedDefaults)
    }

    private static func isSafeSegment(_ value: String) -> Bool {
        guard !value.isEmpty,
              value != ".",
              value != "..",
              !value.contains("/"),
              !value.contains("\\"),
              !value.contains("\0")
        else {
            return false
        }
        return true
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
