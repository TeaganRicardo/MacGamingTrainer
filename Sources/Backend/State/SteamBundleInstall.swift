import Foundation
#if canImport(MachO)
import Darwin
import MachO
import MachO.dyld.utils
#endif

/// An explicit process selection wins. Otherwise prefer the library advertising
/// this app, then the first complete bundle. A fallback path is not proof that
/// the game is installed; the adapter inspects the selected build.
struct SteamBundleInstall {
    let bundle: URL
    let executable: URL
    let manifest: URL
    /// True only for an opted-in discovery of exactly one complete installed
    /// bundle. An explicit process selection or a fallback path is not this
    /// proof; callers still verify their supported image before using it.
    private(set) var uniqueInstallation = false

    init(bundle: URL, executable: URL, manifest: URL) {
        self.bundle = bundle
        self.executable = executable
        self.manifest = manifest
    }

    static func metadata(at url: URL) -> [String: Any] {
        let parsed = SteamKeyValues.read(url)
        return (parsed["appstate"]?.section ?? parsed).dictionary
    }

    static func resolve(
        home: URL, appID: String, directory: String, appName: String, executableName: String,
        bundleID: String? = nil, selectedBundle: URL? = nil, selectedExecutable: URL? = nil,
        verifyUniqueness: Bool = false
    ) -> Self {
        let root = steamRoot(home)
        let filename = manifestName(appID)
        let primary = root.appendingPathComponent("steamapps/" + filename)

        func install(_ acf: URL, _ folder: String) -> Self {
            let app = gameFolder(acf, folder).appendingPathComponent(appName)
            return Self(bundle: app, executable: app.appendingPathComponent("Contents/MacOS/" + executableName),
                        manifest: acf)
        }
        func manifest(for app: URL) -> URL {
            var parent = app.deletingLastPathComponent()
            while true {
                let direct = parent.appendingPathComponent(filename)
                if isFile(direct) { return direct }
                if parent.path == "/" { break }
                parent.deleteLastPathComponent()
            }
            let folder = app.deletingLastPathComponent()
            for ancestor in [folder, folder.deletingLastPathComponent()] where ancestor.lastPathComponent == "common" {
                return ancestor.deletingLastPathComponent().appendingPathComponent(filename)
            }
            for acf in manifests(root: root, appID: appID) where isFile(acf) {
                let candidate = install(acf, installFolder(acf) ?? directory)
                if candidate.bundle.resolvingSymlinksInPath().path == app.resolvingSymlinksInPath().path { return acf }
            }
            return primary
        }

        if let app = selectedBundle {
            return Self(bundle: app, executable: app.appendingPathComponent("Contents/MacOS/" + executableName),
                        manifest: manifest(for: app))
        }
        if let executable = selectedExecutable {
            let macOS = executable.deletingLastPathComponent()
            let contents = macOS.deletingLastPathComponent()
            if macOS.lastPathComponent == "MacOS", contents.lastPathComponent == "Contents" {
                let app = contents.deletingLastPathComponent()
                return Self(bundle: app, executable: executable, manifest: manifest(for: app))
            }
        }
        var fallback: Self?
        var firstMatch: Self?
        var identity: FileIdentity?
        let discovery = manifestDiscovery(root: root, appID: appID)
        var unique = discovery.complete
        for acf in discovery.urls {
            let folderInfo = installationFolder(acf)
            let folder = folderInfo.name ?? directory
            unique = unique && folderInfo.complete
            for name in folder == directory ? [directory] : [folder, directory] {
                let candidate = install(acf, name)
                if candidate.matches(executableName: executableName, bundleID: bundleID) {
                    if !verifyUniqueness { return candidate }
                    if firstMatch == nil { firstMatch = candidate }
                    // Two SteamApps spellings, library symlinks and duplicate
                    // list entries may name the same actual bundle directory.
                    guard let found = FileIdentity(candidate.bundle) else { unique = false; continue }
                    if let identity { if identity != found { unique = false } }
                    else { identity = found }
                } else if verifyUniqueness && !isAbsent(candidate.bundle) {
                    // An existing but unverified candidate cannot establish
                    // unique compatible discovery for a future owner.
                    unique = false
                }
            }
            if fallback == nil, isFile(acf) { fallback = install(acf, folder) }
        }
        if var firstMatch {
            firstMatch.uniqueInstallation = unique && identity != nil && selectedExecutable == nil
            return firstMatch
        }
        return fallback ?? install(primary, directory)
    }

    private struct FileIdentity: Equatable {
        let device: UInt64
        let file: UInt64

        init?(_ url: URL) {
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.resolvingSymlinksInPath().path),
                  let device = attributes[.systemNumber] as? NSNumber,
                  let file = attributes[.systemFileNumber] as? NSNumber else { return nil }
            self.device = device.uint64Value
            self.file = file.uint64Value
        }
    }

    /// A file in the folder of a game that ships no application bundle, from the
    /// first library that holds it. Without one, its place in the default library.
    static func file(_ name: String, home: URL, appID: String, directory: String) -> URL {
        let root = steamRoot(home)
        for (folder, _) in gameFolders(manifests(root: root, appID: appID), directory: directory) {
            let candidate = folder.appendingPathComponent(name)
            if isFile(candidate) { return candidate }
        }
        return root.appendingPathComponent("steamapps/common/\(directory)/\(name)")
    }

    /// The same Steam candidate folders, but for a stopped standalone game
    /// that may be wrapped in an app as allowed by TrainerTargetExecutable.
    /// Do not return a conventional fallback, or choose between launches.
    static func uniqueExecutable(_ name: String, home: URL, appID: String, directory: String) -> URL? {
        var found: URL?
        var identity: FileIdentity?
        var parent: FileIdentity?
        let discovery = manifestDiscovery(root: steamRoot(home), appID: appID)
        guard discovery.complete else { return nil }
        for (folder, complete) in gameFolders(discovery.urls, directory: directory) {
            guard complete else { return nil }
            let entries: [URL]
            do {
                entries = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            } catch let error as NSError {
                guard error.domain == NSCocoaErrorDomain,
                      error.code == NSFileReadNoSuchFileError || error.code == NSFileNoSuchFileError else { return nil }
                continue
            }
            let candidates = [folder.appendingPathComponent(name)] + entries
                .filter { $0.pathExtension == "app" }
                .map { $0.appendingPathComponent("Contents/MacOS/" + name) }
            for candidate in candidates {
                guard isFile(candidate) else {
                    if !isAbsent(candidate) { return nil }
                    continue
                }
                guard let actual = FileIdentity(candidate),
                      let actualParent = FileIdentity(candidate.deletingLastPathComponent()) else { return nil }
                if let identity {
                    guard identity == actual, parent == actualParent else { return nil }
                } else {
                    found = candidate
                    identity = actual
                    parent = actualParent
                }
            }
        }
        return found
    }

    private static func gameFolders(_ urls: [URL], directory: String) -> some Sequence<(URL, Bool)> {
        urls.lazy.flatMap { acf in
            let info = installationFolder(acf)
            return [info.name, directory].compactMap { $0 }.map { (gameFolder(acf, $0), info.complete) }
        }
    }

    private static func steamRoot(_ home: URL) -> URL {
        home.appendingPathComponent("Library/Application Support/Steam")
    }

    private static func manifestName(_ appID: String) -> String { "appmanifest_\(appID).acf" }

    private static func gameFolder(_ acf: URL, _ folder: String) -> URL {
        acf.deletingLastPathComponent().appendingPathComponent("common/" + folder)
    }

    private static func installationFolder(_ acf: URL) -> (name: String?, complete: Bool) {
        let parsed = SteamKeyValues.read(acf)
        let folder = (parsed["appstate"]?.section ?? parsed)["installdir"]?.text?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (folder?.isEmpty == false ? folder : nil, parsed.complete)
    }

    private static func installFolder(_ acf: URL) -> String? { installationFolder(acf).name }

    private static func manifests(root: URL, appID: String) -> [URL] {
        manifestDiscovery(root: root, appID: appID).urls
    }

    private static func manifestDiscovery(root: URL, appID: String) -> (urls: [URL], complete: Bool) {
        let discovery = libraries(root: root, appID: appID)
        let urls = discovery.urls.flatMap { library in
            ["steamapps", "SteamApps"].map { library.appendingPathComponent($0 + "/" + manifestName(appID)) }
        }
        return (urls, discovery.complete)
    }

    fileprivate static func isAbsent(_ url: URL) -> Bool {
        do {
            _ = try FileManager.default.attributesOfItem(atPath: url.path)
            return false
        } catch let error as NSError {
            return error.domain == NSCocoaErrorDomain
                && (error.code == NSFileReadNoSuchFileError || error.code == NSFileNoSuchFileError)
        }
    }

    private static func isFile(_ url: URL) -> Bool {
        (try? url.resolvingSymlinksInPath().resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
    }

    func matches(executableName: String, bundleID: String?) -> Bool {
        let plist = bundle.appendingPathComponent("Contents/Info.plist")
        guard (try? bundle.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true,
              (try? executable.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
              (try? plist.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
              let data = try? Data(contentsOf: plist),
              let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              info["CFBundleExecutable"] as? String == executableName else { return false }
        if let id = bundleID, !id.isEmpty { return info["CFBundleIdentifier"] as? String == id }
        return true
    }

    /// This installed build, named like the pack's `supportedBuild`.
    func build(like supported: [String: Any]) -> String {
        let plist = bundle.appendingPathComponent("Contents/Info.plist")
        let info = (try? Data(contentsOf: plist)).flatMap {
            try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any]
        }
        let field = supported["buildVersion"] != nil ? "CFBundleShortVersionString"
            : supported["bundleVersion"] != nil ? "CFBundleVersion" : nil
        func text(_ value: Any?) -> String? { (value as? String).flatMap { $0.isEmpty ? nil : $0 } }
        return TrainerTargetExecutable.build(version: field.flatMap { text(info?[$0]) },
                                             steamBuild: text(Self.metadata(at: manifest)["buildid"]))
    }

    private static func libraries(root: URL, appID: String) -> (urls: [URL], complete: Bool) {
        var preferred = [URL](), other = [URL]()
        var complete = true
        for path in ["steamapps/libraryfolders.vdf", "config/libraryfolders.vdf"] {
            let parsed = SteamKeyValues.read(root.appendingPathComponent(path))
            complete = complete && parsed.complete
            if let wrapper = parsed["libraryfolders"], wrapper.section == nil { complete = false }
            let section = parsed["libraryfolders"]?.section ?? parsed
            for key in section.keys {
                let record = section[key]?.section
                let raw = record?["path"]?.text ?? (key.allSatisfy(\.isNumber) ? section[key]?.text : nil)
                guard let path = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !path.isEmpty else {
                    if key.allSatisfy(\.isNumber) { complete = false }
                    continue
                }
                if !path.hasPrefix("/") { complete = false }
                let url = URL(fileURLWithPath: path, isDirectory: true)
                if record?["apps"]?.section?[appID] != nil { preferred.append(url) }
                else { other.append(url) }
            }
            if !preferred.isEmpty || !other.isEmpty { break }
        }
        var seen = Set<String>()
        return ((preferred + other + [root]).filter { seen.insert($0.path).inserted }, complete)
    }
}

#if canImport(MachO)
/// The legacy on-disk stamp is a contract. Keep its field order and units;
/// current in-memory comparisons additionally distinguish changes in mode.
struct RegularFileIdentity: Equatable {
    let persistedStamp: String
    let size: off_t
    private let mode: mode_t

    private init?(_ info: stat) {
        guard info.st_mode & S_IFMT == S_IFREG else { return nil }
        size = info.st_size
        mode = info.st_mode
        persistedStamp = [String(info.st_dev), String(info.st_ino), String(info.st_gen), String(info.st_size),
                          String(info.st_birthtimespec.tv_sec), String(info.st_birthtimespec.tv_nsec),
                          String(info.st_ctimespec.tv_sec), String(info.st_ctimespec.tv_nsec),
                          String(info.st_mtimespec.tv_sec), String(info.st_mtimespec.tv_nsec)].joined(separator: ":")
    }

    static func at(_ url: URL) -> Self? {
        var info = stat()
        return lstat(url.path, &info) == 0 ? Self(info) : nil
    }

    static func of(_ fd: Int32) -> Self? {
        var info = stat()
        return fstat(fd, &info) == 0 ? Self(info) : nil
    }
}

/// The UUID is evidence about one regular file, not an identity for every copy.
/// Read only the requested Mach-O executable slice, through the observed fd.
struct ExecutableUUIDProof: Equatable {
    let url: URL
    let uuid: UUID
    private let cpu: cpu_type_t
    private let identity: RegularFileIdentity

    private static func canonical(_ url: URL) -> URL { url.resolvingSymlinksInPath().standardizedFileURL }

    func isCurrent(at requested: URL) -> Bool {
        Self.canonical(requested) == url && RegularFileIdentity.at(url) == identity
    }

    static func read(_ requested: URL, cpu: cpu_type_t, reusing previous: Self? = nil) -> Self? {
        let url = canonical(requested)
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { Darwin.close(fd) }
        guard let identity = RegularFileIdentity.of(fd), identity.size > 0,
              identity == RegularFileIdentity.at(url), canonical(requested) == url else { return nil }
        let proof: Self
        if let previous, previous.url == url, previous.cpu == cpu, previous.identity == identity {
            proof = previous
        } else {
            guard let uuid = readUUID(fd, cpu: cpu) else { return nil }
            proof = Self(url: url, uuid: uuid, cpu: cpu, identity: identity)
        }
        guard RegularFileIdentity.of(fd) == identity, proof.isCurrent(at: requested) else { return nil }
        return proof
    }

    private static func readUUID(_ fd: Int32, cpu: cpu_type_t) -> UUID? {
        var id: UUID?
        let status = macho_for_each_slice_in_fd(fd) { header, _, size, stop in
            var cursor = MemoryLayout<mach_header_64>.size
            guard size >= cursor, header.pointee.magic == MH_MAGIC_64,
                  header.pointee.cputype == cpu else { return }
            stop.pointee = true
            guard header.pointee.filetype == MH_EXECUTE else { return }
            let end = cursor + Int(header.pointee.sizeofcmds)
            guard end <= size else { return }
            let bytes = UnsafeRawPointer(header)
            for _ in 0..<header.pointee.ncmds {
                guard cursor + MemoryLayout<load_command>.size <= end else { return }
                let command = bytes.loadUnaligned(fromByteOffset: cursor, as: load_command.self)
                let length = Int(command.cmdsize)
                guard length >= MemoryLayout<load_command>.size, cursor + length <= end else { return }
                if command.cmd == LC_UUID, length == MemoryLayout<uuid_command>.size {
                    id = UUID(uuid: bytes.loadUnaligned(fromByteOffset: cursor, as: uuid_command.self).uuid)
                    return
                }
                cursor += length
            }
        }
        return status == 0 ? id : nil
    }
}

extension SteamBundleInstall {
    func sliceUUID(cpu: cpu_type_t) -> String? {
        ExecutableUUIDProof.read(executable, cpu: cpu)?.uuid.uuidString
    }
}
#endif

/// Valve KeyValues has quoted and bare words, line comments, escaped paths,
/// case-insensitive keys and ordered library entries. Preserve that order.
private struct SteamKeyValues {
    enum Value {
        case string(String), object(SteamKeyValues)
        var text: String? { if case .string(let value) = self { return value }; return nil }
        var section: SteamKeyValues? { if case .object(let value) = self { return value }; return nil }
    }

    private(set) var keys = [String]()
    // Legacy selection still uses partially available metadata. A positive
    // uniqueness proof requires the entire candidate registry to be readable.
    private(set) var complete = false
    private var fields = [String: Value]()
    subscript(key: String) -> Value? { fields[key] }
    var dictionary: [String: Any] {
        fields.mapValues { value in
            switch value {
            case .string(let text): return text
            case .object(let nested): return nested.dictionary
            }
        }
    }

    static func read(_ url: URL) -> Self {
        guard let bytes = try? Data(contentsOf: url) else {
            var result = Self()
            result.complete = SteamBundleInstall.isAbsent(url)
            return result
        }
        var complete = String(data: bytes, encoding: .utf8) != nil
        var chars = String(decoding: bytes, as: UTF8.self).unicodeScalars[...]
        func next() -> String? {
            while let ch = chars.first {
                if ch.properties.isWhitespace { chars.removeFirst(); continue }
                if ch == "/", chars.dropFirst().first == "/" {
                    chars = chars.drop(while: { $0 != "\n" })
                    continue
                }
                if ch == "{" || ch == "}" { chars.removeFirst(); return String(ch) }
                if ch == "\"" {
                    chars.removeFirst()
                    var result = ""
                    var closed = false
                    while let item = chars.popFirst() {
                        if item == "\"" { closed = true; break }
                        if item == "\\", let escaped = chars.popFirst() {
                            switch escaped {
                            case "n": result += "\n"
                            case "r": result += "\r"
                            case "t": result += "\t"
                            default: result.unicodeScalars.append(escaped)
                            }
                        } else { result.unicodeScalars.append(item) }
                    }
                    if !closed { complete = false }
                    return result
                }
                let word = chars.prefix { !$0.properties.isWhitespace && $0 != "{" && $0 != "}" && $0 != "\"" }
                chars = chars[word.endIndex...]
                return String(word)
            }
            return nil
        }
        func object(nested: Bool) -> Self {
            var result = Self()
            var closed = false
            while let token = next() {
                if token == "}" { closed = true; break }
                if token == "{" { complete = false; continue }
                guard let raw = next(), raw != "}" else { complete = false; break }
                let key = token.lowercased()
                if result.fields[key] == nil { result.keys.append(key) }
                else { complete = false }
                result.fields[key] = raw == "{" ? .object(object(nested: true)) : .string(raw)
            }
            if closed != nested { complete = false }
            return result
        }
        var result = object(nested: false)
        result.complete = complete && !result.keys.isEmpty
        return result
    }
}
