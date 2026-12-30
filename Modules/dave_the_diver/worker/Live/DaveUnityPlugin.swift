import Foundation

/// Only the two exact historical asset hashes are needed to recover an old
/// preloaded plug-in. Current Direct startup never edits the Unity asset.
private struct DaveUnityRegistration: Decodable {
    let schemaVersion: Int
    let original, prepared: String
}

struct DaveUnityPlugin {
    enum State: String { case missing, stock, prepared, repair, conflict }
    static let conflict = WorkerFailure("plugin_conflict", "daveTheDiver.error.pluginConflict")
    private let files = FileManager.default
    private let settings, plugin, storage, backup: URL
    private let registration: DaveUnityRegistration
    private let library: Data

    init(install: SteamBundleInstall, helper: URL, directory: URL) throws {
        let module = helper.deletingLastPathComponent().deletingLastPathComponent()
        registration = try JSONDecoder().decode(DaveUnityRegistration.self, from:
            Data(contentsOf: module.appendingPathComponent("dave_the_diver.unity_plugin.json")))
        guard registration.schemaVersion == 1, registration.original.count == 64,
              registration.original.allSatisfy(\.isHexDigit) else { throw Self.conflict }
        let root = install.bundle.resolvingSymlinksInPath().appendingPathComponent("Contents")
        settings = root.appendingPathComponent("Resources/Data/globalgamemanagers")
        plugin = root.appendingPathComponent("PlugIns/MGTDaveUnity.bundle")
        storage = directory.appendingPathComponent("unity-plugin/v1")
        backup = storage.appendingPathComponent(registration.original + ".original")
        library = try Data(contentsOf: helper)
        guard !library.isEmpty else { throw Self.conflict }
    }

    private func checked(_ file: URL) throws -> Data? {
        let parent = file.deletingLastPathComponent()
        guard parent.resolvingSymlinksInPath().path == parent.path,
              let directory = try? parent.resourceValues(forKeys: [.isDirectoryKey]), directory.isDirectory == true
        else { throw Self.conflict }
        do {
            let info = try files.attributesOfItem(atPath: file.path)
            guard info[.type] as? FileAttributeType == .typeRegular else { throw Self.conflict }
        } catch CocoaError.fileReadNoSuchFile { return nil }
        return try Data(contentsOf: file)
    }

    private func archive(_ bytes: Data, to file: URL) throws {
        if try BackendFiles.read(file) == nil { try BackendFiles.write(bytes, to: file, exclusive: true) }
        guard try BackendFiles.read(file) == bytes else { throw Self.conflict }
    }

    private func copyOfLibrary(_ data: Data) -> URL {
        storage.appendingPathComponent(saveHash(data) + ".plugin")
    }

    private func inspect() throws -> (State, Data, Data?) {
        guard let current = try checked(settings) else { throw Self.conflict }
        let installed = try checked(plugin)
        if let installed, installed != library {
            guard try BackendFiles.read(copyOfLibrary(installed)) == installed else { throw Self.conflict }
        }
        switch saveHash(current) {
        case registration.original:
            return (installed == nil ? .stock : .repair, current, installed)
        case registration.prepared:
            guard let bytes = try BackendFiles.read(backup), saveHash(bytes) == registration.original
            else { throw Self.conflict }
            return (installed == library ? .prepared : .repair, current, installed)
        default:
            throw Self.conflict
        }
    }

    var state: State { (try? inspect().0) ?? .conflict }

    func restore(stopped: () throws -> Void) throws {
        try BackendFiles.withLock(at: storage.appendingPathComponent("setup.lock")) {
            try stopped()
            let (initial, current, existing) = try inspect()
            if initial == .stock { return }
            let original: Data
            if saveHash(current) == registration.original {
                try archive(current, to: backup)
                original = current
            } else {
                original = try Data(contentsOf: backup)
                guard saveHash(original) == registration.original else { throw Self.conflict }
            }
            let mode = try files.attributesOfItem(atPath: settings.path)[.posixPermissions] as? NSNumber
            func replace(_ url: URL, _ before: Data?, _ after: Data?) throws {
                if before == after { return }
                func check() throws {
                    try stopped()
                    guard try checked(url) == before else { throw Self.conflict }
                }
                if let after {
                    try BackendFiles.write(after, to: url, exclusive: before == nil, beforeReplace: check)
                    try files.setAttributes([.posixPermissions: url == plugin ? 0o755 : mode?.intValue ?? 0o644],
                                            ofItemAtPath: url.path)
                } else {
                    try check()
                    try files.removeItem(at: url)
                }
                guard try checked(url) == after else { throw Self.conflict }
            }

            // Remove the old plug-in only after restoring the original assets.
            // An interruption is repairable without registering a new plug-in.
            do {
                try replace(settings, current, original)
                try replace(plugin, existing, nil)
                guard state == .stock else { throw Self.conflict }
            } catch {
                // Do not overwrite a Steam update or a foreign plug-in.
                if try checked(plugin) == nil { try replace(plugin, nil, existing) }
                if try checked(settings) == original { try replace(settings, original, current) }
                throw error
            }
        }
    }
}
