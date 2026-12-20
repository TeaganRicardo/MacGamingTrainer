import Foundation

/// Unity 6 SerializedFile v22, BuildSettings.preloadedPlugins. Only the exact
/// reference file can be registered. Every other serialized object stays intact.
struct DaveUnityRegistration: Decodable {
    let schemaVersion: Int
    let original, prepared: String
    let buildSettingsEntry, followingObjects, pluginCountOffset, pluginListEnd: Int

    func register(_ input: Data) throws -> Data {
        guard schemaVersion == 1, saveHash(input) == original, input.count > 48,
              buildSettingsEntry >= 48, buildSettingsEntry <= input.count - 24,
              followingObjects >= 0, followingObjects < (input.count - buildSettingsEntry) / 24,
              pluginCountOffset >= buildSettingsEntry + 24 * (followingObjects + 1),
              pluginCountOffset <= input.count - 4, pluginListEnd >= pluginCountOffset + 4,
              pluginListEnd <= input.count else { throw DaveUnityPlugin.conflict }
        var output = input
        func grow<T: FixedWidthInteger>(_ type: T.Type, at offset: Int, by length: T) throws {
            let old = input.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: T.self) }
            let (value, overflow) = T(littleEndian: old).addingReportingOverflow(length)
            guard !overflow else { throw DaveUnityPlugin.conflict }
            withUnsafeBytes(of: value.littleEndian) {
                output.replaceSubrange(offset..<(offset + $0.count), with: $0)
            }
        }
        let name = Data("MGTDaveUnity".utf8)
        // A length-prefixed Unity string, already aligned to eight bytes.
        var entry = withUnsafeBytes(of: UInt32(name.count).littleEndian) { Data($0) }
        entry.append(name)
        try grow(UInt32.self, at: pluginCountOffset, by: 1)
        try grow(UInt32.self, at: buildSettingsEntry + 16, by: UInt32(entry.count))
        for row in 0..<followingObjects {
            try grow(UInt64.self, at: buildSettingsEntry + (row + 1) * 24 + 8, by: UInt64(entry.count))
        }
        output.insert(contentsOf: entry, at: pluginListEnd)
        // The SerializedFile header is big-endian, unlike the object table.
        withUnsafeBytes(of: UInt64(output.count).bigEndian) { output.replaceSubrange(24..<32, with: $0) }
        guard saveHash(output) == prepared else { throw DaveUnityPlugin.conflict }
        return output
    }
}

/// One explicit, reversible setup per game installation. Unity loads the
/// named plug-in itself, including when Steam or Finder starts the game.
struct DaveUnityPlugin {
    enum State: String { case missing, stock, prepared, repair, conflict }
    static let conflict = WorkerFailure("plugin_conflict", "daveTheDiver.error.pluginConflict")
    private let files = FileManager.default
    private let root, settings, plugin, storage, backup: URL
    private let registration: DaveUnityRegistration
    private let library: Data

    init(install: SteamBundleInstall, helper: URL, directory: URL) throws {
        let module = helper.deletingLastPathComponent().deletingLastPathComponent()
        registration = try JSONDecoder().decode(DaveUnityRegistration.self, from:
            Data(contentsOf: module.appendingPathComponent("dave_the_diver.unity_plugin.json")))
        guard registration.schemaVersion == 1, registration.original.count == 64,
              registration.original.allSatisfy(\.isHexDigit) else { throw Self.conflict }
        root = install.bundle.resolvingSymlinksInPath().appendingPathComponent("Contents")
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

    func change(install: Bool, stopped: () throws -> Void) throws {
        try BackendFiles.withLock(at: storage.appendingPathComponent("setup.lock")) {
            try stopped()
            let (initial, current, existing) = try inspect()
            if initial == (install ? .prepared : .stock) { return }
            let original: Data
            if saveHash(current) == registration.original {
                try archive(current, to: backup)
                original = current
            } else {
                original = try Data(contentsOf: backup)
                guard saveHash(original) == registration.original else { throw Self.conflict }
            }
            if install { try archive(library, to: copyOfLibrary(library)) }
            let next = install ? try registration.register(original) : original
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

            // Publish the library before enabling it. Remove it only after
            // restoring the original settings. An interruption is repairable.
            do {
                if install { try replace(plugin, existing, library) }
                try replace(settings, current, next)
                if !install { try replace(plugin, existing, nil) }
                guard state == (install ? .prepared : .stock) else { throw Self.conflict }
            } catch {
                // Do not overwrite a Steam update or a foreign plug-in.
                if !install, try checked(plugin) == nil { try replace(plugin, nil, existing) }
                if try checked(settings) == next { try replace(settings, next, current) }
                if install, try checked(plugin) == library { try replace(plugin, library, existing) }
                throw error
            }
        }
    }
}
