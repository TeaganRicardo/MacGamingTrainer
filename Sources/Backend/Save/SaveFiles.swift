import CoreFoundation
#if canImport(Darwin)
import CryptoKit
import Darwin
#else
import Glibc
#endif
import Foundation

struct SaveKey: Hashable, Comparable {
    let rootID: String
    let relativePath: String

    static func < (lhs: Self, rhs: Self) -> Bool {
        (lhs.rootID, lhs.relativePath) < (rhs.rootID, rhs.relativePath)
    }

    var identity: [String: String] { ["rootId": rootID, "relativePath": relativePath] }

    var isValid: Bool {
        Self.component(rootID) && relativePath.split(separator: "/", omittingEmptySubsequences: false)
            .allSatisfy { Self.component(String($0)) }
    }

    static func component(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/")
            && !name.contains("\\") && !name.contains("\0")
    }
}

struct SaveFile {
    let key: SaveKey
    let url: URL
}

protocol SaveProvider {
    func resolve(roots: [String: URL], declared: [SaveFile]) throws -> [SaveKey]
    func restoreBusy(files: [SaveFile]) throws -> Bool
    func describeSnapshot(files: [SaveFile], createdAt: String) throws -> [String: Any]?
}

extension SaveProvider {
    func resolve(roots: [String: URL], declared: [SaveFile]) throws -> [SaveKey] { declared.map(\.key) }
    func restoreBusy(files: [SaveFile]) throws -> Bool { false }
    func describeSnapshot(files: [SaveFile], createdAt: String) throws -> [String: Any]? { nil }
}

/// Canonical player-facing backup timestamp (`YYYY-MM-DD HH:MM`), shared by
/// Core fallback naming and game `SaveProvider` implementations.
func saveDisplayTimestamp(_ createdAt: String) -> String {
    String(createdAt.prefix(16)).replacingOccurrences(of: "T", with: " ")
}

/// Canonical single summary-line validation, shared by providers and persisted
/// snapshot metadata. Keep it in SaveFiles for standalone provider probes.
func saveSummaryDetail(_ value: String) -> String? {
    let clean = value.trimmingCharacters(in: .whitespacesAndNewlines)
    guard (1...64).contains(clean.unicodeScalars.count),
          !clean.unicodeScalars.contains(where: { $0.value < 32 }) else { return nil }
    return clean
}

/// What the saves in a backup hold, one line for each, under the backup's time. A save that cannot
/// be read has no line, and is still in the backup. Keep at most four complete lines, reserving
/// the last one for an omission count whenever a supplied summary cannot be shown in full.
func saveDescription(createdAt: String, lines: (_ language: String) -> [String]) -> [String: Any]? {
    func row(_ language: String) -> (name: String, details: [String], fallback: [String]) {
        let all = lines(language)
        // A cut within a number could turn a correct summary into a different value.
        // Apply the snapshot's actual Unicode-scalar and content limit to each whole line.
        let valid = all.compactMap(saveSummaryDetail)
        let name = saveDisplayTimestamp(createdAt)
        if valid.count == all.count, valid.count <= 4 { return (name, valid, valid) }

        let shown = Array(valid.prefix(3))
        let omitted = all.count - shown.count
        let explanation = language == "zh-CN" ? "另有 \(omitted) 条摘要未显示"
            : omitted == 1 ? "1 additional summary omitted" : "\(omitted) additional summaries omitted"
        // Preserve the established nonlocalized metadata fallback. The localized
        // details already carry the complete explanation: Core must not reinterpret
        // ordinary legacy detail strings such as "+2" as an omission count.
        return (name, shown + [explanation], shown + ["+\(omitted)"])
    }
    let english = row("en"), chinese = row("zh-CN")
    guard !english.details.isEmpty else { return nil }
    return ["defaultName": english.name, "nameDetails": english.fallback, "localizedPresentation": [
        "en": ["name": english.name, "details": english.details],
        "zh-CN": ["name": chinese.name, "details": chinese.details],
    ]]
}

/// An amount as a player reads it: whole, with its thousands apart.
func saveAmount(_ value: Int) -> String {
    value.formatted(.number.locale(Locale(identifier: "en_US")))
}

struct DefaultSaveProvider: SaveProvider {}

struct SaveFailure: Error, CustomStringConvertible {
    let code: String
    let presentation: String
    let description: String
    let recoveryPath: String?

    init(_ code: String, _ presentation: String, _ reason: String, recoveryPath: String? = nil) {
        self.code = code
        self.presentation = presentation
        self.description = reason
        self.recoveryPath = recoveryPath
    }

    static func diagnostic(for error: Error) -> String {
        if let failure = error as? Self { return failure.description }
        let error = error as NSError
        return "\(error.domain) (code \(error.code))"
    }

    static func unsafe(_ text: String) -> Self { Self("save_unsafe", "host.save.error.unsafe", text) }
    static func invalid(_ text: String) -> Self { Self("snapshot_invalid", "host.save.error.invalidSnapshot", text) }
    static func unreadable(_ text: String) -> Self {
        Self("snapshot_unreadable", "host.save.error.unreadableSnapshot", text)
    }
    static func newer(_ presentation: String, _ version: String) -> Self {
        Self("newer_format", presentation, "Format \(version) is newer than this version supports.")
    }
    static func request(_ text: String) -> Self { Self("invalid_request", "host.save.error.failed", text) }
    static func busy(_ text: String) -> Self { Self("save_busy", "host.save.error.busy", text) }
    static func missing(_ text: String) -> Self { Self("save_not_found", "host.save.error.notFound", text) }
    static func restore(_ text: String) -> Self { Self("restore_failed", "host.save.error.restoreFailed", text) }
    static func changed(_ text: String) -> Self { Self("save_target_changed", "host.saveEditor.targetChanged", text) }
    static func rollback(_ root: URL, _ text: String) -> Self {
        Self("rollback_failed", "host.save.error.rollbackFailed", text, recoveryPath: root.path)
    }
}

struct SaveManagement: Decodable {
    struct Root: Decodable {
        let id: String
        let path: String
        let include: [String]
    }

    let roots: [Root]
    let hotBackup: Bool
    let restorePolicy: String
    let stagedRestore: Bool

    func directories(home: URL) throws -> [String: URL] {
        var result = [String: URL]()
        for root in roots {
            guard SaveKey.component(root.id), result[root.id] == nil, !root.include.isEmpty,
                  root.path.hasPrefix("/") || root.path.hasPrefix("~/") else {
                throw SaveFailure.unsafe("Invalid save root.")
            }
            result[root.id] = root.path.hasPrefix("~/")
                ? home.appendingPathComponent(String(root.path.dropFirst(2)), isDirectory: true)
                : URL(fileURLWithPath: root.path, isDirectory: true)
        }
        return result
    }
}


extension SaveManagement {
    private enum CodingKeys: String, CodingKey { case roots, hotBackup, restorePolicy, stagedRestore }

    init(from decoder: Decoder) throws {
        let input = try decoder.container(keyedBy: CodingKeys.self)
        roots = try input.decode([Root].self, forKey: .roots)
        hotBackup = try input.contains(.hotBackup) ? input.decode(Bool.self, forKey: .hotBackup) : true
        stagedRestore = try input.contains(.stagedRestore) ? input.decode(Bool.self, forKey: .stagedRestore) : false
        restorePolicy = try input.contains(.restorePolicy) ? input.decode(String.self, forKey: .restorePolicy) : "hotPreferred"
        guard ["hotPreferred", "stoppedOnly"].contains(restorePolicy) else {
            throw SaveFailure.request("Unknown save restore policy.")
        }
    }
}

func saveBool(_ value: Any?) -> Bool? {
    guard let n = value as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() else { return nil }
    return n.boolValue
}

func savePOSIXError() -> POSIXError { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }

func saveStat(_ url: URL) throws -> stat? {
    var value = stat()
    if lstat(url.path, &value) != 0 {
        if errno == ENOENT { return nil }
        throw savePOSIXError()
    }
    return value
}

extension stat {
    var saveModificationTime: timespec {
        #if os(Linux)
        return st_mtim
        #else
        return st_mtimespec
        #endif
    }

    var saveKind: mode_t { st_mode & S_IFMT }
    func matches(_ other: stat?) -> Bool { st_dev == other?.st_dev && st_ino == other?.st_ino }
}

func saveDirectory(_ url: URL, create: Bool = false) throws -> Bool {
    if try saveStat(url) == nil {
        if !create { return false }
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }
    guard try saveStat(url)?.saveKind == S_IFDIR else { throw SaveFailure.unsafe("Unsafe save directory.") }
    return true
}

func saveHash(_ data: Data) -> String { SHA256.hash(data: data).saveHex }

private extension Sequence where Element == UInt8 {
    var saveHex: String { map { String(format: "%02x", $0) }.joined() }
}

// Hold the directory through the entire read or swap. Revalidate the path at
// the end as well: a save root can be renamed while the descriptor stays open.
final class SaveDirectory {
    let url: URL
    let fd: Int32
    private let identity: stat

    init(root: URL, subpath: String = "", create: Bool = false) throws {
        guard try saveDirectory(root, create: create), let rootStat = try saveStat(root) else {
            throw SaveFailure.unsafe("Missing save directory.")
        }
        let flags = O_RDONLY | O_NOFOLLOW | O_DIRECTORY | O_CLOEXEC
        var parent = open(root.path, flags)
        guard parent >= 0 else { throw savePOSIXError() }
        var path = root
        var metadata = stat()
        do {
            guard fstat(parent, &metadata) == 0, rootStat.matches(metadata) else {
                throw SaveFailure.unsafe("Save root changed while opening.")
            }
            for part in subpath.split(separator: "/").map(String.init) {
                guard SaveKey.component(part) else { throw SaveFailure.unsafe("Invalid directory component.") }
                if create, mkdirat(parent, part, 0o700) < 0, errno != EEXIST { throw savePOSIXError() }
                let next = openat(parent, part, flags)
                guard next >= 0 else { throw savePOSIXError() }
                close(parent)
                parent = next
                path.appendPathComponent(part, isDirectory: true)
            }
            guard fstat(parent, &metadata) == 0 else { throw savePOSIXError() }
        } catch {
            close(parent)
            throw error
        }
        url = path
        fd = parent
        identity = metadata
    }

    deinit { close(fd) }

    var isCurrent: Bool {
        var current = stat()
        return lstat(url.path, &current) == 0 && identity.matches(current)
    }

    func verify() throws {
        guard isCurrent else { throw SaveFailure.unsafe("Save directory changed.") }
    }

    func openFile(_ name: String) throws -> FileHandle {
        guard SaveKey.component(name) else { throw SaveFailure.unsafe("Invalid file name.") }
        let f = openat(fd, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard f >= 0 else { throw savePOSIXError() }
        let file = FileHandle(fileDescriptor: f, closeOnDealloc: true)
        var metadata = stat()
        guard fstat(f, &metadata) == 0, metadata.saveKind == S_IFREG else {
            throw SaveFailure.unsafe("Non-regular save file.")
        }
        return file
    }

    func read(_ name: String) throws -> Data {
        let source = try openFile(name)
        let data = try source.readToEnd() ?? Data()
        try verify()
        return data
    }

    func digest(_ name: String) throws -> (inode: ino_t, size: Int64, hash: String) {
        let source = try openFile(name)
        var metadata = stat()
        guard fstat(source.fileDescriptor, &metadata) == 0 else { throw savePOSIXError() }
        return (metadata.st_ino, Int64(metadata.st_size), try saveDigest(source))
    }
}

func saveDigest(_ source: FileHandle) throws -> String {
    // FileHandle.read(upToCount:) retained autoreleased chunks until the
    // whole operation completed. Reuse one buffer for every streamed pass.
    #if os(Linux)
    let hash = SHA256()
    #else
    var hash = SHA256()
    #endif
    try withUnsafeTemporaryAllocation(of: UInt8.self, capacity: 128 * 1024) { buffer in
        while true {
            let count = read(source.fileDescriptor, buffer.baseAddress, buffer.count)
            if count < 0 && errno == EINTR { continue }
            guard count >= 0 else { throw savePOSIXError() }
            if count == 0 { break }
            hash.update(bufferPointer: UnsafeRawBufferPointer(start: buffer.baseAddress, count: count))
        }
    }
    return hash.finalize().saveHex
}

extension SaveFile {
    func directory(create: Bool = false) throws -> SaveDirectory {
        let parts = key.relativePath.split(separator: "/")
        let root = parts.reduce(url) { current, _ in current.deletingLastPathComponent() }
        return try SaveDirectory(root: root, subpath: parts.dropLast().joined(separator: "/"), create: create)
    }

    func data() throws -> Data { try directory().read(url.lastPathComponent) }

    func digest() throws -> String {
        let parent = try directory()
        let digest = try parent.digest(url.lastPathComponent)
        try parent.verify()
        return digest.hash
    }
}

final class CoreSaveService {
    let spec: SaveManagement
    let roots: [String: URL]
    let provider: any SaveProvider
    let gameID: String
    let dataDirectory: URL
    let running: () throws -> Bool
    var retentionWarning = ""
    var observedQueue: StagedReview?

    // The displayed snapshot and second-resolution time cannot distinguish a
    // re-stage of that snapshot, or identify every interrupted claim. Record
    // the files actually read, including a damaged but readable claim, without
    // keeping a descriptor or the full contents for every claim in the Worker.
    final class StagedReview {
        var id: String?
        var markers = [Data: String]()

        func record(_ url: URL, _ file: FileHandle, _ bytes: Data) throws {
            var info = stat()
            guard fstat(file.fileDescriptor, &info) == 0 else { throw savePOSIXError() }
            #if os(Linux)
            let change = info.st_ctim
            #else
            let change = info.st_ctimespec
            #endif
            markers[Data(url.lastPathComponent.utf8)] =
                "\(info.st_dev):\(info.st_ino):\(change.tv_sec):\(change.tv_nsec):\(saveHash(bytes))"
        }
    }

    init(gameID: String, spec: SaveManagement, dataDirectory: URL, home: URL,
         provider: any SaveProvider = DefaultSaveProvider(), running: @escaping () throws -> Bool) throws {
        self.gameID = gameID
        self.spec = spec
        self.dataDirectory = dataDirectory
        self.provider = provider
        self.running = running
        roots = try spec.directories(home: home)
    }

    func live(_ key: SaveKey) throws -> SaveFile {
        guard key.isValid, let root = roots[key.rootID] else { throw SaveFailure.unsafe("Invalid save target.") }
        return SaveFile(key: key, url: root.appendingPathComponent(key.relativePath, isDirectory: false))
    }

    func resolve(owned: Set<SaveKey>? = nil) throws -> [SaveFile] {
        var declared = [SaveFile]()
        var volatile = Set<SaveKey>()
        for root in spec.roots {
            let base = roots[root.id]!
            guard try saveDirectory(base) else { continue }
            func collect(_ path: URL, _ prefix: String, _ glob: ArraySlice<String>) throws {
                guard let pattern = glob.first, SaveKey.component(pattern) else {
                    throw SaveFailure.unsafe("Invalid save pattern.")
                }
                let directory = try SaveDirectory(root: base, subpath: prefix)
                for name in try FileManager.default.contentsOfDirectory(atPath: path.path) {
                    guard fnmatch(pattern, name, 0) == 0 || pattern == "**" else { continue }
                    let candidate = path.appendingPathComponent(name, isDirectory: false)
                    let key = SaveKey(rootID: root.id, relativePath: prefix + name)
                    let kind = try saveStat(candidate)?.saveKind
                    if kind == S_IFDIR {
                        if glob.count > 1 || pattern == "**" {
                            try collect(candidate, prefix + name + "/", pattern == "**" ? glob : glob.dropFirst())
                        }
                    } else if glob.count == 1 {
                        if name.wholeMatch(of: #/\.trainer-hot-save-[0-9a-f]{32}/#) != nil { continue }
                        if let owned, !owned.contains(key) { volatile.insert(key) }
                        if kind == nil && volatile.contains(key) { continue }
                        guard kind == S_IFREG else { throw SaveFailure.unsafe("Unsafe save file.") }
                        declared.append(SaveFile(key: key, url: candidate))
                    }
                }
                if pattern == "**", glob.count > 1 { try collect(path, prefix, glob.dropFirst()) }
                try directory.verify()
            }
            for pattern in root.include {
                try collect(base, "", pattern.components(separatedBy: "/")[...])
            }
        }
        let selection = try provider.resolve(roots: roots, declared: declared)
        return try Set(selection).sorted().compactMap { key in
            let file = try live(key)
            let kind = try saveStat(file.url)?.saveKind
            if kind == nil && volatile.contains(key) { return nil }
            guard kind == S_IFREG else { throw SaveFailure.unsafe("Missing or unsafe save file.") }
            try file.directory().verify()
            return file
        }
    }
}

// Foundation canonicalizes /private/tmp back to /tmp on macOS. Resolve the
// physical name exactly as pathlib.resolve() does for cross-worker markers.
extension URL {
    var savePhysicalPath: String {
        guard let p = realpath(path, nil) else { return path }
        defer { free(p) }
        return String(cString: p)
    }
}
