import Foundation
#if canImport(MachO)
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
        var unique = true
        for acf in manifests(root: root, appID: appID) {
            let folder = installFolder(acf) ?? directory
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
        for folder in gameFolders(root: root, appID: appID, directory: directory) {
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
        for folder in gameFolders(root: steamRoot(home), appID: appID, directory: directory) {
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

    private static func gameFolders(root: URL, appID: String, directory: String) -> some Sequence<URL> {
        manifests(root: root, appID: appID).lazy.flatMap { acf in
            [installFolder(acf), directory].compactMap { $0 }.map { gameFolder(acf, $0) }
        }
    }

    private static func steamRoot(_ home: URL) -> URL {
        home.appendingPathComponent("Library/Application Support/Steam")
    }

    private static func manifestName(_ appID: String) -> String { "appmanifest_\(appID).acf" }

    private static func gameFolder(_ acf: URL, _ folder: String) -> URL {
        acf.deletingLastPathComponent().appendingPathComponent("common/" + folder)
    }

    private static func installFolder(_ acf: URL) -> String? {
        let folder = (metadata(at: acf)["installdir"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return folder?.isEmpty == false ? folder : nil
    }

    private static func manifests(root: URL, appID: String) -> [URL] {
        libraries(root: root, appID: appID).flatMap { library in
            ["steamapps", "SteamApps"].map { library.appendingPathComponent($0 + "/" + manifestName(appID)) }
        }
    }

    private static func isAbsent(_ url: URL) -> Bool {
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

    private static func libraries(root: URL, appID: String) -> [URL] {
        var preferred = [URL](), other = [URL]()
        for path in ["steamapps/libraryfolders.vdf", "config/libraryfolders.vdf"] {
            let parsed = SteamKeyValues.read(root.appendingPathComponent(path))
            let section = parsed["libraryfolders"]?.section ?? parsed
            for key in section.keys {
                let record = section[key]?.section
                let raw = record?["path"]?.text ?? (key.allSatisfy(\.isNumber) ? section[key]?.text : nil)
                guard let path = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !path.isEmpty else { continue }
                let url = URL(fileURLWithPath: path, isDirectory: true)
                if record?["apps"]?.section?[appID] != nil { preferred.append(url) }
                else { other.append(url) }
            }
            if !preferred.isEmpty || !other.isEmpty { break }
        }
        var seen = Set<String>()
        return (preferred + other + [root]).filter { seen.insert($0.path).inserted }
    }
}

#if canImport(MachO)
extension SteamBundleInstall {
    // Let dyld select slices, including universal files. Read only the requested
    // load commands without executing the image or opening a debugger session.
    func sliceUUID(cpu: cpu_type_t) -> String? {
        var id: String?
        _ = macho_for_each_slice(executable.path) { header, _, size, stop in
            var cursor = MemoryLayout<mach_header_64>.size
            guard size >= cursor, header.pointee.magic == MH_MAGIC_64,
                  header.pointee.cputype == cpu else { return }
            stop.pointee = true
            let end = cursor + Int(header.pointee.sizeofcmds)
            guard end <= size else { return }
            let bytes = UnsafeRawPointer(header)
            for _ in 0..<header.pointee.ncmds {
                guard cursor + MemoryLayout<load_command>.size <= end else { return }
                let command = bytes.loadUnaligned(fromByteOffset: cursor, as: load_command.self)
                let length = Int(command.cmdsize)
                guard length >= MemoryLayout<load_command>.size, cursor + length <= end else { return }
                if command.cmd == LC_UUID, length == MemoryLayout<uuid_command>.size {
                    id = UUID(uuid: bytes.loadUnaligned(fromByteOffset: cursor, as: uuid_command.self).uuid).uuidString
                    return
                }
                cursor += length
            }
        }
        return id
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
        guard let bytes = try? Data(contentsOf: url) else { return Self() }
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
                    while let item = chars.popFirst(), item != "\"" {
                        if item == "\\", let escaped = chars.popFirst() {
                            switch escaped {
                            case "n": result += "\n"
                            case "r": result += "\r"
                            case "t": result += "\t"
                            default: result.unicodeScalars.append(escaped)
                            }
                        } else { result.unicodeScalars.append(item) }
                    }
                    return result
                }
                let word = chars.prefix { !$0.properties.isWhitespace && $0 != "{" && $0 != "}" && $0 != "\"" }
                chars = chars[word.endIndex...]
                return String(word)
            }
            return nil
        }
        func object() -> Self {
            var result = Self()
            while let token = next(), token != "}" {
                if token == "{" { continue }
                guard let raw = next(), raw != "}" else { break }
                let key = token.lowercased()
                if result.fields[key] == nil { result.keys.append(key) }
                result.fields[key] = raw == "{" ? .object(object()) : .string(raw)
            }
            return result
        }
        return object()
    }
}
