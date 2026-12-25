import Foundation
#if canImport(CryptoKit)
import CryptoKit
#elseif canImport(MGTLinuxWorker)
import MGTLinuxWorker
#elseif canImport(MGTBuildSupportLinuxDigest)
import MGTBuildSupportLinuxDigest
#endif
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Versioned runtime pack manifest (`pack.json`) shared by Host Core and
/// packaging tools. Contains only runtime identity, compatibility, integrity,
/// capability, and command admission metadata — zero source-tree build inputs.
public struct GamePackManifest: Codable, Hashable, Sendable {
    public static let currentSchemaVersion = 1
    public static let fileName = "pack.json"

    public struct ProtocolRange: Codable, Hashable, Sendable {
        public let minimum: Int
        public let maximum: Int

        public init(minimum: Int, maximum: Int) {
            self.minimum = minimum
            self.maximum = maximum
        }

        public init(exact version: Int) {
            minimum = version
            maximum = version
        }

        public var isValid: Bool { minimum >= 1 && minimum <= maximum }

        public func contains(_ version: Int) -> Bool {
            isValid && version >= minimum && version <= maximum
        }

        public func negotiated(with other: ProtocolRange) -> Int? {
            guard isValid, other.isValid else { return nil }
            let low = max(minimum, other.minimum)
            let high = min(maximum, other.maximum)
            return low <= high ? high : nil
        }

        private enum CodingKeys: String, CodingKey, CaseIterable { case minimum, maximum }

        public init(from decoder: Decoder) throws {
            let fields = try decodeStrictContainer(CodingKeys.self, from: decoder)
            minimum = try fields.decode(Int.self, forKey: .minimum)
            maximum = try fields.decode(Int.self, forKey: .maximum)
        }
    }

    public struct WorkerBinary: Codable, Hashable, Sendable {
        public let path: String
        public let architectures: [String]
        public let sha256: String
        public let signingIdentifier: String

        public init(path: String, architectures: [String], sha256: String, signingIdentifier: String) {
            self.path = path
            self.architectures = architectures
            self.sha256 = sha256
            self.signingIdentifier = signingIdentifier
        }

        private enum CodingKeys: String, CodingKey, CaseIterable {
            case path, architectures, sha256, signingIdentifier
        }

        public init(from decoder: Decoder) throws {
            let fields = try decodeStrictContainer(CodingKeys.self, from: decoder)
            path = try fields.decode(String.self, forKey: .path)
            architectures = try fields.decode([String].self, forKey: .architectures)
            sha256 = try fields.decode(String.self, forKey: .sha256)
            signingIdentifier = try fields.decode(String.self, forKey: .signingIdentifier)
        }
    }

    public struct TargetApplication: Codable, Hashable, Sendable {
        public let processName: String
        public let bundleIdentifier: String
        public let executablePathSuffix: String?

        public init(processName: String, bundleIdentifier: String, executablePathSuffix: String? = nil) {
            self.processName = processName
            self.bundleIdentifier = bundleIdentifier
            self.executablePathSuffix = executablePathSuffix
        }

        private enum CodingKeys: String, CodingKey, CaseIterable {
            case processName, bundleIdentifier, executablePathSuffix
        }

        public init(from decoder: Decoder) throws {
            let fields = try decodeStrictContainer(CodingKeys.self, from: decoder)
            processName = try fields.decode(String.self, forKey: .processName)
            bundleIdentifier = try fields.decode(String.self, forKey: .bundleIdentifier)
            executablePathSuffix = try fields.decodeStrictOptional(String.self, forKey: .executablePathSuffix)
        }
    }

    public struct SaveRoot: Codable, Hashable, Sendable {
        public let id: String
        public let path: String
        public let include: [String]

        public init(id: String, path: String, include: [String]) {
            self.id = id
            self.path = path
            self.include = include
        }

        private enum CodingKeys: String, CodingKey, CaseIterable { case id, path, include }

        public init(from decoder: Decoder) throws {
            let fields = try decodeStrictContainer(CodingKeys.self, from: decoder)
            id = try fields.decode(String.self, forKey: .id)
            path = try fields.decode(String.self, forKey: .path)
            include = try fields.decode([String].self, forKey: .include)
        }
    }

    public struct SaveManagement: Codable, Hashable, Sendable {
        public let roots: [SaveRoot]
        public let hotBackup: Bool
        public let restorePolicy: String
        public let stagedRestore: Bool

        public init(roots: [SaveRoot], hotBackup: Bool, restorePolicy: String, stagedRestore: Bool) {
            self.roots = roots
            self.hotBackup = hotBackup
            self.restorePolicy = restorePolicy
            self.stagedRestore = stagedRestore
        }

        private enum CodingKeys: String, CodingKey, CaseIterable {
            case roots, hotBackup, restorePolicy, stagedRestore
        }

        public init(from decoder: Decoder) throws {
            let fields = try decodeStrictContainer(CodingKeys.self, from: decoder)
            roots = try fields.decode([SaveRoot].self, forKey: .roots)
            hotBackup = try fields.decode(Bool.self, forKey: .hotBackup)
            restorePolicy = try fields.decode(String.self, forKey: .restorePolicy)
            stagedRestore = try fields.decode(Bool.self, forKey: .stagedRestore)
        }
    }

    public struct HostCapabilities: Codable, Hashable, Sendable {
        public let recoversLostOutcomes: Bool
        public let quitResetSettingsPaths: [String]
        public let presentationKeyPrefix: String
        public let sidebarIconResource: String?

        public init(
            recoversLostOutcomes: Bool,
            quitResetSettingsPaths: [String],
            presentationKeyPrefix: String,
            sidebarIconResource: String? = nil
        ) {
            self.recoversLostOutcomes = recoversLostOutcomes
            self.quitResetSettingsPaths = quitResetSettingsPaths
            self.presentationKeyPrefix = presentationKeyPrefix
            self.sidebarIconResource = sidebarIconResource
        }

        private enum CodingKeys: String, CodingKey, CaseIterable {
            case recoversLostOutcomes, quitResetSettingsPaths, presentationKeyPrefix, sidebarIconResource
        }

        public init(from decoder: Decoder) throws {
            let fields = try decodeStrictContainer(CodingKeys.self, from: decoder)
            recoversLostOutcomes = try fields.decode(Bool.self, forKey: .recoversLostOutcomes)
            quitResetSettingsPaths = try fields.decode([String].self, forKey: .quitResetSettingsPaths)
            presentationKeyPrefix = try fields.decode(String.self, forKey: .presentationKeyPrefix)
            sidebarIconResource = try fields.decodeStrictOptional(String.self, forKey: .sidebarIconResource)
        }
    }

    public struct SupportedBuild: Codable, Hashable, Sendable {
        public let architecture: String
        public let uuid: String
        public let originalExecutableSHA256: String
        public let steamBuildID: String?
        public let contentBuildInfo: String?
        public let bundleVersion: String?
        public let buildVersion: String?

        public init(
            architecture: String,
            uuid: String,
            originalExecutableSHA256: String,
            steamBuildID: String? = nil,
            contentBuildInfo: String? = nil,
            bundleVersion: String? = nil,
            buildVersion: String? = nil
        ) {
            self.architecture = architecture
            self.uuid = uuid
            self.originalExecutableSHA256 = originalExecutableSHA256
            self.steamBuildID = steamBuildID
            self.contentBuildInfo = contentBuildInfo
            self.bundleVersion = bundleVersion
            self.buildVersion = buildVersion
        }

        private enum CodingKeys: String, CodingKey, CaseIterable {
            case architecture, uuid, originalExecutableSHA256
            case steamBuildID, contentBuildInfo, bundleVersion, buildVersion
        }

        public init(from decoder: Decoder) throws {
            let fields = try decodeStrictContainer(CodingKeys.self, from: decoder)
            architecture = try fields.decode(String.self, forKey: .architecture)
            uuid = try fields.decode(String.self, forKey: .uuid)
            originalExecutableSHA256 = try fields.decode(String.self, forKey: .originalExecutableSHA256)
            steamBuildID = try fields.decodeStrictOptional(String.self, forKey: .steamBuildID)
            contentBuildInfo = try fields.decodeStrictOptional(String.self, forKey: .contentBuildInfo)
            bundleVersion = try fields.decodeStrictOptional(String.self, forKey: .bundleVersion)
            buildVersion = try fields.decodeStrictOptional(String.self, forKey: .buildVersion)
        }
    }

    public struct FileEntry: Codable, Hashable, Sendable {
        public let path: String
        public let sha256: String
        public let bytes: Int64

        public init(path: String, sha256: String, bytes: Int64) {
            self.path = path
            self.sha256 = sha256
            self.bytes = bytes
        }

        private enum CodingKeys: String, CodingKey, CaseIterable { case path, sha256, bytes }

        public init(from decoder: Decoder) throws {
            let fields = try decodeStrictContainer(CodingKeys.self, from: decoder)
            path = try fields.decode(String.self, forKey: .path)
            sha256 = try fields.decode(String.self, forKey: .sha256)
            bytes = try fields.decode(Int64.self, forKey: .bytes)
        }
    }

    public let packSchemaVersion: Int
    public let id: String
    public let displayName: String
    public let packVersion: String
    public let moduleProtocolVersion: Int
    public let hostProtocolRange: ProtocolRange
    public let requiredCoreCapabilities: [String]
    public let worker: WorkerBinary
    public let targetApplication: TargetApplication
    public let steamAppId: String?
    public let saveManagement: SaveManagement?
    public let supportedBuild: SupportedBuild?
    public let capabilities: HostCapabilities
    public let commands: [TrainerCommandRule]
    public let resources: [String]
    public let files: [FileEntry]

    public init(
        packSchemaVersion: Int = GamePackManifest.currentSchemaVersion,
        id: String,
        displayName: String,
        packVersion: String,
        moduleProtocolVersion: Int,
        hostProtocolRange: ProtocolRange,
        requiredCoreCapabilities: [String],
        worker: WorkerBinary,
        targetApplication: TargetApplication,
        steamAppId: String? = nil,
        saveManagement: SaveManagement? = nil,
        supportedBuild: SupportedBuild? = nil,
        capabilities: HostCapabilities,
        commands: [TrainerCommandRule],
        resources: [String],
        files: [FileEntry]
    ) {
        self.packSchemaVersion = packSchemaVersion
        self.id = id
        self.displayName = displayName
        self.packVersion = packVersion
        self.moduleProtocolVersion = moduleProtocolVersion
        self.hostProtocolRange = hostProtocolRange
        self.requiredCoreCapabilities = requiredCoreCapabilities
        self.worker = worker
        self.targetApplication = targetApplication
        self.steamAppId = steamAppId
        self.saveManagement = saveManagement
        self.supportedBuild = supportedBuild
        self.capabilities = capabilities
        self.commands = commands
        self.resources = resources
        self.files = files
    }

    private enum CodingKeys: String, CodingKey, CaseIterable {
        case packSchemaVersion, id, displayName, packVersion, moduleProtocolVersion
        case hostProtocolRange, requiredCoreCapabilities, worker, targetApplication
        case steamAppId, saveManagement, supportedBuild, capabilities, commands, resources, files
    }

    public init(from decoder: Decoder) throws {
        let fields = try decodeStrictContainer(CodingKeys.self, from: decoder)
        packSchemaVersion = try fields.decode(Int.self, forKey: .packSchemaVersion)
        id = try fields.decode(String.self, forKey: .id)
        displayName = try fields.decode(String.self, forKey: .displayName)
        packVersion = try fields.decode(String.self, forKey: .packVersion)
        moduleProtocolVersion = try fields.decode(Int.self, forKey: .moduleProtocolVersion)
        hostProtocolRange = try fields.decode(ProtocolRange.self, forKey: .hostProtocolRange)
        requiredCoreCapabilities = try fields.decode([String].self, forKey: .requiredCoreCapabilities)
        worker = try fields.decode(WorkerBinary.self, forKey: .worker)
        targetApplication = try fields.decode(TargetApplication.self, forKey: .targetApplication)
        steamAppId = try fields.decodeStrictOptional(String.self, forKey: .steamAppId)
        saveManagement = try fields.decodeStrictOptional(SaveManagement.self, forKey: .saveManagement)
        supportedBuild = try fields.decodeStrictOptional(SupportedBuild.self, forKey: .supportedBuild)
        capabilities = try fields.decode(HostCapabilities.self, forKey: .capabilities)
        commands = try fields.decode([TrainerCommandRule].self, forKey: .commands)
        resources = try fields.decode([String].self, forKey: .resources)
        files = try fields.decode([FileEntry].self, forKey: .files)
    }
}

private struct AnyManifestCodingKey: CodingKey {
    let stringValue: String
    let intValue: Int? = nil
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { nil }
}

private func decodeStrictContainer<Keys: CodingKey & CaseIterable>(
    _ keys: Keys.Type,
    from decoder: Decoder
) throws -> KeyedDecodingContainer<Keys> {
    let raw = try decoder.container(keyedBy: AnyManifestCodingKey.self)
    let allowed = Set(Keys.allCases.map(\.stringValue))
    let actual = Set(raw.allKeys.map(\.stringValue))
    if let unknown = actual.subtracting(allowed).sorted().first {
        throw DecodingError.dataCorrupted(
            .init(codingPath: decoder.codingPath, debugDescription: "Unknown field in pack manifest: \(unknown)")
        )
    }
    return try decoder.container(keyedBy: Keys.self)
}

private extension KeyedDecodingContainer {
    func decodeStrictOptional<T: Decodable>(_ type: T.Type, forKey key: Key) throws -> T? {
        contains(key) ? try decode(type, forKey: key) : nil
    }
}

public enum GamePackValidationError: Error, Equatable, CustomStringConvertible {
    case unreadableManifest(String)
    case malformedJSON(String)
    case unsupportedSchemaVersion(Int)
    case invalidField(String)
    case incompatibleHostProtocol(pack: GamePackManifest.ProtocolRange, core: GamePackManifest.ProtocolRange)
    case missingCoreCapability(String)
    case invalidCommands(String)
    case symlinkRejected(String)
    case missingFile(String)
    case unexpectedFile(String)
    case fileSizeMismatch(path: String, expected: Int64, actual: Int64)
    case fileHashMismatch(path: String, expected: String, actual: String)

    public var description: String {
        switch self {
        case .unreadableManifest(let message):
            return "Unreadable pack manifest: \(message)"
        case .malformedJSON(let message):
            return "Malformed pack manifest JSON: \(message)"
        case .unsupportedSchemaVersion(let version):
            return "Unsupported packSchemaVersion \(version); Core supports up to \(GamePackManifest.currentSchemaVersion)."
        case .invalidField(let message):
            return message
        case .incompatibleHostProtocol(let pack, let core):
            return "Pack hostProtocolRange \(pack.minimum)...\(pack.maximum) is incompatible with Core \(core.minimum)...\(core.maximum)."
        case .missingCoreCapability(let capability):
            return "Core does not support required pack capability: \(capability)"
        case .invalidCommands(let message):
            return "Invalid pack commands: \(message)"
        case .symlinkRejected(let path):
            return "Pack must not contain symbolic links: \(path)"
        case .missingFile(let path):
            return "Declared pack file is missing: \(path)"
        case .unexpectedFile(let path):
            return "Pack contains undeclared file: \(path)"
        case .fileSizeMismatch(let path, let expected, let actual):
            return "Pack file size mismatch at \(path): expected \(expected) bytes, found \(actual)."
        case .fileHashMismatch(let path, let expected, let actual):
            return "Pack file hash mismatch at \(path): expected \(expected), found \(actual)."
        }
    }
}

public enum GamePackValidator {
    public static let defaultCoreHostRange = GamePackManifest.ProtocolRange(
        minimum: MGTModuleManifestContract.minimumHostProtocolVersion,
        maximum: MGTModuleManifestContract.hostProtocolVersion
    )

    public static let defaultCoreCapabilities: Set<String> = [
        "file_channel_v1",
        "lifecycle_events_v1",
        "outcome_recovery_v1",
    ]

    private static let supportedArchitectures: Set<String> = ["arm64", "x86_64"]

    public static func sha256Hex(of data: Data) throws -> String {
        #if canImport(CryptoKit)
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        #elseif canImport(MGTLinuxWorker) || canImport(MGTBuildSupportLinuxDigest)
        var bytes = [UInt8](repeating: 0, count: 32)
        var length: UInt32 = 0
        let status = data.withUnsafeBytes { raw in
            EVP_Digest(raw.baseAddress, raw.count, &bytes, &length, EVP_sha256(), nil)
        }
        guard status == 1, length == 32 else {
            throw GamePackValidationError.unreadableManifest("Failed to compute SHA-256 digest.")
        }
        return bytes.map { String(format: "%02x", $0) }.joined()
        #else
        throw GamePackValidationError.unreadableManifest("SHA-256 digest provider is unavailable.")
        #endif
    }

    public static func sha256Hex(fileAt url: URL) throws -> String {
        try sha256Hex(of: try Data(contentsOf: url, options: .mappedIfSafe))
    }

    public static func validateManifestData(
        _ data: Data,
        supportedHostRange: GamePackManifest.ProtocolRange = defaultCoreHostRange,
        supportedCoreCapabilities: Set<String> = defaultCoreCapabilities
    ) throws -> GamePackManifest {
        try StrictJSON.validate(data)
        let manifest: GamePackManifest
        do {
            manifest = try JSONDecoder().decode(GamePackManifest.self, from: data)
        } catch {
            throw GamePackValidationError.malformedJSON(String(describing: error))
        }
        guard manifest.packSchemaVersion == GamePackManifest.currentSchemaVersion else {
            throw GamePackValidationError.unsupportedSchemaVersion(manifest.packSchemaVersion)
        }
        guard MGTModuleManifestContract.matches(manifest.id, MGTModuleManifestContract.idPattern) else {
            throw GamePackValidationError.invalidField("Pack id must be a lowercase safe identifier.")
        }
        let trimmedName = MGTModuleManifestContract.trimmed(manifest.displayName)
        guard !trimmedName.isEmpty, manifest.displayName == trimmedName, trimmedName.unicodeScalars.count <= 120 else {
            throw GamePackValidationError.invalidField("Pack displayName must be a trimmed non-empty string.")
        }
        guard MGTModuleManifestContract.matches(manifest.packVersion, MGTModuleManifestContract.packVersionPattern) else {
            throw GamePackValidationError.invalidField("Pack packVersion must be MAJOR.MINOR.PATCH.")
        }
        guard (1...1_000_000).contains(manifest.moduleProtocolVersion) else {
            throw GamePackValidationError.invalidField("Pack moduleProtocolVersion must be a positive integer.")
        }
        guard manifest.hostProtocolRange.isValid else {
            throw GamePackValidationError.invalidField("Pack hostProtocolRange is invalid.")
        }
        guard supportedHostRange.negotiated(with: manifest.hostProtocolRange) != nil else {
            throw GamePackValidationError.incompatibleHostProtocol(pack: manifest.hostProtocolRange, core: supportedHostRange)
        }

        var seenCaps = Set<String>()
        for capability in manifest.requiredCoreCapabilities {
            guard !capability.isEmpty, seenCaps.insert(capability).inserted else {
                throw GamePackValidationError.invalidField("Pack requiredCoreCapabilities must contain unique non-empty names.")
            }
            guard supportedCoreCapabilities.contains(capability) else {
                throw GamePackValidationError.missingCoreCapability(capability)
            }
        }

        try validateTargetApplication(manifest.targetApplication)
        if let steamAppId = manifest.steamAppId {
            guard MGTModuleManifestContract.matches(steamAppId, "[1-9][0-9]*") else {
                throw GamePackValidationError.invalidField("Pack steamAppId must be a positive decimal string.")
            }
        }
        if let saveManagement = manifest.saveManagement {
            try validateSaveManagement(saveManagement)
        }
        if let supportedBuild = manifest.supportedBuild {
            try validateSupportedBuild(supportedBuild, requiresSteamBuildID: manifest.steamAppId != nil)
        }

        let normalizedResources = try validatePathList(manifest.resources, field: "resources")
        let resourceSet = Set(normalizedResources)
        try validateCapabilities(manifest.capabilities, resources: resourceSet)

        do {
            _ = try TrainerCommandAdmissionTable(packCommands: manifest.commands)
        } catch {
            throw GamePackValidationError.invalidCommands(String(describing: error))
        }

        try validateFilesAndWorker(manifest.files, worker: manifest.worker, resources: normalizedResources, id: manifest.id)
        return manifest
    }

    public static func validatePack(
        at directory: URL,
        supportedHostRange: GamePackManifest.ProtocolRange = defaultCoreHostRange,
        supportedCoreCapabilities: Set<String> = defaultCoreCapabilities
    ) throws -> GamePackManifest {
        let rootPath = directory.standardizedFileURL.path
        guard let rootType = lstatFileType(rootPath) else {
            throw GamePackValidationError.unreadableManifest("Pack directory does not exist: \(rootPath)")
        }
        if rootType == .symlink {
            throw GamePackValidationError.symlinkRejected(directory.lastPathComponent)
        }
        guard rootType == .directory else {
            throw GamePackValidationError.unreadableManifest("Pack location is not a directory: \(rootPath)")
        }

        let manifestURL = directory.appendingPathComponent(GamePackManifest.fileName)
        guard let manifestType = lstatFileType(manifestURL.path) else {
            throw GamePackValidationError.missingFile(GamePackManifest.fileName)
        }
        if manifestType == .symlink {
            throw GamePackValidationError.symlinkRejected(GamePackManifest.fileName)
        }
        guard manifestType == .regular else {
            throw GamePackValidationError.unreadableManifest("\(GamePackManifest.fileName) must be a regular file.")
        }

        let manifestData: Data
        do {
            manifestData = try Data(contentsOf: manifestURL)
        } catch {
            throw GamePackValidationError.unreadableManifest(error.localizedDescription)
        }
        let manifest = try validateManifestData(
            manifestData,
            supportedHostRange: supportedHostRange,
            supportedCoreCapabilities: supportedCoreCapabilities
        )

        let discovered = try walkRegularFiles(at: directory)
        let declaredByPath = Dictionary(uniqueKeysWithValues: manifest.files.map { ($0.path, $0) })

        for path in discovered.keys.sorted() where declaredByPath[path] == nil {
            throw GamePackValidationError.unexpectedFile(path)
        }

        for entry in manifest.files {
            guard let discoveredFile = discovered[entry.path] else {
                throw GamePackValidationError.missingFile(entry.path)
            }
            if discoveredFile.bytes != entry.bytes {
                throw GamePackValidationError.fileSizeMismatch(
                    path: entry.path,
                    expected: entry.bytes,
                    actual: discoveredFile.bytes
                )
            }
            let actualHash = try sha256Hex(fileAt: discoveredFile.url)
            if actualHash != entry.sha256 {
                throw GamePackValidationError.fileHashMismatch(
                    path: entry.path,
                    expected: entry.sha256,
                    actual: actualHash
                )
            }
        }
        return manifest
    }

    private static func safeRelativePath(_ path: String, field: String) throws -> String {
        guard !path.contains("\0") else {
            throw GamePackValidationError.invalidField("\(field) must not contain NUL bytes.")
        }
        let normalized: String
        do {
            normalized = try MGTModuleManifestContract.relative(path, field)
        } catch {
            throw GamePackValidationError.invalidField(String(describing: error))
        }
        guard normalized == path else {
            throw GamePackValidationError.invalidField("\(field) must use canonical relative spelling: \(path)")
        }
        let parts = normalized.split(separator: "/").map(String.init)
        guard let first = parts.first, folded(first) != folded(GamePackManifest.fileName) else {
            throw GamePackValidationError.invalidField("\(field) cannot reference \(GamePackManifest.fileName) or its aliases.")
        }
        for part in parts {
            let lowered = folded(part)
            if lowered == "__pycache__" || lowered == ".git" || lowered == ".ds_store" {
                throw GamePackValidationError.invalidField("\(field) contains reserved path component: \(path)")
            }
        }
        return normalized
    }

    private static func folded(_ value: String) -> String {
        value.precomposedStringWithCanonicalMapping.folding(options: [.caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }

    // Compare actual on-disk entries too: Swift String equality is Unicode
    // canonical, while case-sensitive filesystems can store both spellings.
    // Check before either walker records files or descends into directories.
    static func recordObservedPath(_ path: String, seen: inout Set<String>) throws {
        let key = folded(path)
        guard seen.insert(key).inserted else {
            throw GamePackValidationError.invalidField("Pack contains colliding on-disk paths: \(path)")
        }
        if key == folded(GamePackManifest.fileName), path != GamePackManifest.fileName {
            throw GamePackValidationError.invalidField("Pack contains a reserved manifest alias: \(path)")
        }
    }

    private static func validatePathList(_ paths: [String], field: String) throws -> [String] {
        var owners: [String: String] = [:]
        var directories: [String: String] = [:]
        var result: [String] = []
        result.reserveCapacity(paths.count)
        for rawPath in paths {
            let path = try safeRelativePath(rawPath, field: field)
            let key = folded(path)
            guard owners[key] == nil else {
                throw GamePackValidationError.invalidField("\(field) contains duplicate path: \(path)")
            }
            let parts = path.split(separator: "/").map(String.init)
            for count in 1..<parts.count {
                let parent = parts.prefix(count).joined(separator: "/")
                let parentKey = folded(parent)
                guard directories[parentKey] == nil || directories[parentKey] == parent else {
                    throw GamePackValidationError.invalidField("\(field) contains directory casing conflict: \(parent)")
                }
                directories[parentKey] = parent
            }
            owners[key] = path
            result.append(path)
        }
        for key in owners.keys {
            let parts = key.split(separator: "/")
            for count in 1..<parts.count {
                if owners[parts.prefix(count).joined(separator: "/")] != nil {
                    throw GamePackValidationError.invalidField("\(field) contains overlapping file/directory path: \(key)")
                }
            }
        }
        return result
    }

    private static func validateTargetApplication(_ target: GamePackManifest.TargetApplication) throws {
        let process = MGTModuleManifestContract.trimmed(target.processName)
        guard !process.isEmpty, target.processName == process, process.unicodeScalars.count <= 120,
              target.bundleIdentifier == MGTModuleManifestContract.trimmed(target.bundleIdentifier),
              target.bundleIdentifier.unicodeScalars.count <= 255 else {
            throw GamePackValidationError.invalidField("Invalid pack targetApplication identity.")
        }
        let suffix = target.executablePathSuffix ?? ""
        if target.executablePathSuffix != nil {
            guard suffix == MGTModuleManifestContract.trimmed(suffix), !suffix.isEmpty else {
                throw GamePackValidationError.invalidField("targetApplication.executablePathSuffix must be a non-empty relative path.")
            }
            _ = try safeRelativePath(suffix, field: "targetApplication.executablePathSuffix")
        }
        guard !target.bundleIdentifier.isEmpty || !suffix.isEmpty else {
            throw GamePackValidationError.invalidField("targetApplication requires bundleIdentifier or executablePathSuffix.")
        }
    }

    private static func validateSaveManagement(_ save: GamePackManifest.SaveManagement) throws {
        guard !save.roots.isEmpty else {
            throw GamePackValidationError.invalidField("saveManagement.roots must be non-empty.")
        }
        var rootIDs = Set<String>()
        for root in save.roots {
            guard MGTModuleManifestContract.matches(root.id, MGTModuleManifestContract.idPattern),
                  rootIDs.insert(root.id).inserted else {
                throw GamePackValidationError.invalidField("saveManagement root IDs must be unique safe identifiers.")
            }
            let trimmedPath = MGTModuleManifestContract.trimmed(root.path)
            guard !trimmedPath.isEmpty, root.path == trimmedPath,
                  trimmedPath.hasPrefix("/") || trimmedPath.hasPrefix("~/") else {
                throw GamePackValidationError.invalidField("saveManagement root path must be absolute or ~-relative.")
            }
            guard !root.include.isEmpty else {
                throw GamePackValidationError.invalidField("saveManagement.include must not be empty.")
            }
            for pattern in root.include {
                let trimmedPattern = MGTModuleManifestContract.trimmed(pattern)
                guard !trimmedPattern.isEmpty, pattern == trimmedPattern else {
                    throw GamePackValidationError.invalidField("saveManagement include pattern must not be empty.")
                }
                _ = try MGTModuleManifestContract.relative(pattern, "saveManagement.include")
            }
        }
        guard ["hotPreferred", "stoppedOnly"].contains(save.restorePolicy) else {
            throw GamePackValidationError.invalidField("Invalid saveManagement.restorePolicy.")
        }
    }

    private static func validateSupportedBuild(
        _ build: GamePackManifest.SupportedBuild,
        requiresSteamBuildID: Bool
    ) throws {
        guard supportedArchitectures.contains(build.architecture),
              MGTModuleManifestContract.matches(build.uuid, "[0-9A-F]{8}(?:-[0-9A-F]{4}){3}-[0-9A-F]{12}"),
              MGTModuleManifestContract.matches(build.originalExecutableSHA256, "[0-9a-f]{64}") else {
            throw GamePackValidationError.invalidField("Invalid pack supportedBuild architecture, uuid, or hash.")
        }
        if let steam = build.steamBuildID {
            guard MGTModuleManifestContract.matches(steam, "[1-9][0-9]*") else {
                throw GamePackValidationError.invalidField("Invalid supportedBuild.steamBuildID.")
            }
        } else if requiresSteamBuildID {
            throw GamePackValidationError.invalidField("supportedBuild requires steamBuildID when steamAppId is set.")
        }
        let versionValues: [(key: String, value: String)] = [
            build.bundleVersion.map { ("bundleVersion", $0) },
            build.contentBuildInfo.map { ("contentBuildInfo", $0) },
            build.buildVersion.map { ("buildVersion", $0) },
        ].compactMap { $0 }
        guard versionValues.count == 1 else {
            throw GamePackValidationError.invalidField("supportedBuild requires exactly one build version field.")
        }
        let entry = versionValues[0]
        if entry.key == "buildVersion" {
            guard !entry.value.isEmpty, entry.value.count <= 64,
                  entry.value.unicodeScalars.allSatisfy({ $0.isASCII && $0.value >= 32 }),
                  !entry.value.contains("\""), !entry.value.contains("\\") else {
                throw GamePackValidationError.invalidField("Invalid supportedBuild.buildVersion.")
            }
        } else {
            guard MGTModuleManifestContract.matches(entry.value, "[1-9][0-9]*") else {
                throw GamePackValidationError.invalidField("Invalid supportedBuild.\(entry.key).")
            }
        }
    }

    private static func validateCapabilities(
        _ capabilities: GamePackManifest.HostCapabilities,
        resources: Set<String>
    ) throws {
        guard MGTModuleManifestContract.isValidPresentationPrefix(capabilities.presentationKeyPrefix) else {
            throw GamePackValidationError.invalidField("Pack presentationKeyPrefix is invalid or overlaps host.")
        }
        var seenPaths = Set<String>()
        for path in capabilities.quitResetSettingsPaths {
            let clean = try safeRelativePath(path, field: "capabilities.quitResetSettingsPaths")
            guard seenPaths.insert(clean).inserted else {
                throw GamePackValidationError.invalidField("Pack quitResetSettingsPaths contains duplicate path: \(clean)")
            }
        }
        if let icon = capabilities.sidebarIconResource {
            let cleanIcon = try safeRelativePath(icon, field: "capabilities.sidebarIconResource")
            guard resources.contains(cleanIcon) else {
                throw GamePackValidationError.invalidField("Pack sidebarIconResource must be declared in resources: \(cleanIcon)")
            }
        }
    }

    private static func validateFilesAndWorker(
        _ files: [GamePackManifest.FileEntry],
        worker: GamePackManifest.WorkerBinary,
        resources: [String],
        id: String
    ) throws {
        let workerPath = try safeRelativePath(worker.path, field: "worker.path")
        guard !worker.architectures.isEmpty,
              Set(worker.architectures).count == worker.architectures.count,
              worker.architectures.allSatisfy(supportedArchitectures.contains) else {
            throw GamePackValidationError.invalidField("Pack worker.architectures must contain unique arm64/x86_64 values.")
        }
        guard MGTModuleManifestContract.matches(worker.sha256, "[0-9a-f]{64}") else {
            throw GamePackValidationError.invalidField("Pack worker.sha256 must be lowercase 64-character hex.")
        }
        let signingSuffix = ".\(id)-worker"
        guard worker.signingIdentifier.hasSuffix(signingSuffix) else {
            throw GamePackValidationError.invalidField("Pack worker.signingIdentifier must end with \(signingSuffix).")
        }
        let bundlePrefix = String(worker.signingIdentifier.dropLast(signingSuffix.count))
        guard MGTModuleManifestContract.matches(bundlePrefix, "[A-Za-z0-9-]+(?:\\.[A-Za-z0-9-]+)+") else {
            throw GamePackValidationError.invalidField("Pack worker.signingIdentifier must have a valid reverse-DNS prefix.")
        }
        guard !resources.contains(workerPath) else {
            throw GamePackValidationError.invalidField("Pack worker.path cannot also be listed in resources.")
        }

        _ = try validatePathList(files.map(\.path), field: "files")
        var byPath: [String: GamePackManifest.FileEntry] = [:]
        for entry in files {
            guard entry.bytes >= 0 else {
                throw GamePackValidationError.invalidField("Pack file byte count must be non-negative: \(entry.path)")
            }
            guard MGTModuleManifestContract.matches(entry.sha256, "[0-9a-f]{64}") else {
                throw GamePackValidationError.invalidField("Pack file sha256 must be lowercase 64-character hex: \(entry.path)")
            }
            byPath[entry.path] = entry
        }

        guard let workerEntry = byPath[workerPath] else {
            throw GamePackValidationError.invalidField("Pack files inventory must include worker.path: \(workerPath)")
        }
        guard workerEntry.sha256 == worker.sha256 else {
            throw GamePackValidationError.fileHashMismatch(
                path: workerPath,
                expected: worker.sha256,
                actual: workerEntry.sha256
            )
        }
        for resource in resources where byPath[resource] == nil {
            throw GamePackValidationError.invalidField("Pack files inventory is missing declared resource: \(resource)")
        }
    }

    public enum NodeKind {
        case regular, directory, symlink, other
    }

    public static func nodeKind(atPath path: String) -> NodeKind? {
        var trimmed = path
        while trimmed.count > 1 && trimmed.hasSuffix("/") { trimmed.removeLast() }
        var info = stat()
        guard lstat(trimmed, &info) == 0 else { return nil }
        #if canImport(Glibc)
        let mode = info.st_mode & Glibc.S_IFMT
        if mode == Glibc.S_IFLNK { return .symlink }
        if mode == Glibc.S_IFREG { return .regular }
        if mode == Glibc.S_IFDIR { return .directory }
        #else
        let mode = info.st_mode & mode_t(S_IFMT)
        if mode == mode_t(S_IFLNK) { return .symlink }
        if mode == mode_t(S_IFREG) { return .regular }
        if mode == mode_t(S_IFDIR) { return .directory }
        #endif
        return .other
    }

    private static func lstatFileType(_ path: String) -> NodeKind? {
        nodeKind(atPath: path)
    }

    private static func walkRegularFiles(at root: URL) throws -> [String: (url: URL, bytes: Int64)] {
        let fm = FileManager.default
        var discovered: [String: (url: URL, bytes: Int64)] = [:]
        var observedPaths = Set<String>()
        var stack: [(url: URL, prefix: String)] = [(root, "")]
        while let current = stack.popLast() {
            let names: [String]
            do {
                names = try fm.contentsOfDirectory(atPath: current.url.path).sorted()
            } catch {
                throw GamePackValidationError.unreadableManifest(error.localizedDescription)
            }
            for name in names {
                let childURL = current.url.appendingPathComponent(name)
                let relPath = current.prefix.isEmpty ? name : current.prefix + "/" + name
                try recordObservedPath(relPath, seen: &observedPaths)
                guard let nodeType = lstatFileType(childURL.path) else {
                    throw GamePackValidationError.unreadableManifest("Cannot stat pack entry: \(relPath)")
                }
                if nodeType == .symlink {
                    throw GamePackValidationError.symlinkRejected(relPath)
                }
                if current.prefix.isEmpty && name == GamePackManifest.fileName {
                    guard nodeType == .regular else {
                        throw GamePackValidationError.unreadableManifest("\(GamePackManifest.fileName) must be a regular file.")
                    }
                    continue
                }
                if name.precomposedStringWithCanonicalMapping.lowercased() == ".ds_store" {
                    guard nodeType == .regular else {
                        throw GamePackValidationError.unexpectedFile(relPath)
                    }
                    continue
                }
                switch nodeType {
                case .directory:
                    stack.append((childURL, relPath))
                case .regular:
                    let attrs = try fm.attributesOfItem(atPath: childURL.path)
                    let bytes = (attrs[.size] as? NSNumber)?.int64Value ?? 0
                    discovered[relPath] = (childURL, bytes)
                case .symlink:
                    throw GamePackValidationError.symlinkRejected(relPath)
                case .other:
                    throw GamePackValidationError.unexpectedFile(relPath)
                }
            }
        }
        return discovered
    }
}

/// Single-pass strict JSON pre-validator ensuring BOM/NUL-free UTF-8, no trailing
/// commas, no duplicate keys, exact top-level object shape, Guarantee 2 schema
/// version inspection before full decoding, and exact integer tokens on
/// schema/protocol/byte-size fields.
private enum StrictJSON {
    private enum Frame {
        case object(parentKey: String?, seen: Set<String>, phase: ObjectPhase)
        case array(parentKey: String?, phase: ArrayPhase)
    }

    private enum ObjectPhase {
        case startOrEnd
        case colon(key: String)
        case value(key: String)
        case commaOrEnd
    }

    private enum ArrayPhase {
        case startOrEnd
        case value
        case commaOrEnd
    }

    static func validate(_ data: Data) throws {
        guard !data.starts(with: [0xEF, 0xBB, 0xBF]), !data.contains(0),
              String(data: data, encoding: .utf8) != nil else {
            throw GamePackValidationError.malformedJSON("Expected UTF-8 JSON without BOM or NUL bytes.")
        }
        // Let Foundation verify RFC 8259 syntax/unicode escapes/finite numbers first.
        let foundation: Any
        do {
            foundation = try JSONSerialization.jsonObject(with: data, options: [])
        } catch {
            throw GamePackValidationError.malformedJSON(error.localizedDescription)
        }
        guard foundation is [String: Any] else {
            throw GamePackValidationError.malformedJSON("Pack manifest must be a JSON object.")
        }

        let bytes = Array(data)
        var cursor = 0
        func skipWS() {
            while cursor < bytes.count, [9, 10, 13, 32].contains(bytes[cursor]) { cursor += 1 }
        }
        func scanString() throws -> String {
            let start = cursor
            cursor += 1
            var escaped = false
            while cursor < bytes.count {
                let b = bytes[cursor]
                cursor += 1
                if b == 34 {
                    if !escaped {
                        return String(decoding: bytes[(start + 1)..<(cursor - 1)], as: UTF8.self)
                    }
                    return try JSONDecoder().decode(String.self, from: Data(bytes[start..<cursor]))
                }
                if b == 92 {
                    escaped = true
                    guard cursor < bytes.count else { break }
                    cursor += 1
                } else if b < 0x20 {
                    throw GamePackValidationError.malformedJSON("Unescaped control character in JSON string.")
                }
            }
            throw GamePackValidationError.malformedJSON("Unterminated JSON string.")
        }
        func scanNumberToken() throws -> String {
            let start = cursor
            while cursor < bytes.count {
                let b = bytes[cursor]
                guard [UInt8(45), 43, 46, 69, 101].contains(b) || (48...57).contains(b) else { break }
                cursor += 1
            }
            let token = String(decoding: bytes[start..<cursor], as: UTF8.self)
            guard token.range(of: #"\A-?(?:0|[1-9][0-9]*)(?:\.[0-9]+)?(?:[eE][+-]?[0-9]+)?\z"#,
                              options: .regularExpression) != nil else {
                throw GamePackValidationError.malformedJSON("Invalid JSON number token: \(token)")
            }
            return token
        }

        skipWS()
        guard cursor < bytes.count, bytes[cursor] == 123 else {
            throw GamePackValidationError.malformedJSON("Pack manifest must begin with '{'.")
        }
        cursor += 1

        var frames: [Frame] = [.object(parentKey: nil, seen: [], phase: .startOrEnd)]
        var schemaVersionToken: String?
        var sawNonIntegerSchema = false
        var firstExactIntegerError: GamePackValidationError?

        func requiresExactInteger(forObjectKey key: String) -> Bool {
            if frames.count == 1 {
                return key == "moduleProtocolVersion"
            }
            if frames.count == 2, case .object(parentKey: "hostProtocolRange", _, _) = frames[1] {
                return key == "minimum" || key == "maximum"
            }
            if frames.count == 3,
               case .array(parentKey: "files", _) = frames[1],
               case .object(parentKey: nil, _, _) = frames[2] {
                return key == "bytes"
            }
            return false
        }

        func consumeScalar(forObjectKey key: String?) throws {
            let isTopLevelSchema = frames.count == 1 && key == "packSchemaVersion"
            let b = bytes[cursor]
            if b == 34 {
                _ = try scanString()
                if isTopLevelSchema { sawNonIntegerSchema = true }
            } else if b == 45 || (48...57).contains(b) {
                let token = try scanNumberToken()
                if isTopLevelSchema {
                    schemaVersionToken = token
                    return
                }
                if let key, requiresExactInteger(forObjectKey: key) {
                    if token.range(of: #"\A-?(?:0|[1-9][0-9]*)\z"#, options: .regularExpression) == nil,
                       firstExactIntegerError == nil {
                        firstExactIntegerError = .invalidField("Expected exact integer JSON token, found '\(token)'.")
                    }
                }
            } else if bytes[cursor...].starts(with: [116, 114, 117, 101]) {
                cursor += 4
                if isTopLevelSchema { sawNonIntegerSchema = true }
            } else if bytes[cursor...].starts(with: [102, 97, 108, 115, 101]) {
                cursor += 5
                if isTopLevelSchema { sawNonIntegerSchema = true }
            } else if bytes[cursor...].starts(with: [110, 117, 108, 108]) {
                cursor += 4
                if isTopLevelSchema { sawNonIntegerSchema = true }
            } else {
                throw GamePackValidationError.malformedJSON("Unexpected JSON token.")
            }
        }

        while !frames.isEmpty {
            skipWS()
            guard cursor < bytes.count else {
                throw GamePackValidationError.malformedJSON("Unexpected end of JSON.")
            }
            let frameIndex = frames.count - 1
            switch frames[frameIndex] {
            case .object(let parentKey, var seen, let phase):
                switch phase {
                case .startOrEnd:
                    if bytes[cursor] == 125 {
                        cursor += 1
                        frames.removeLast()
                    } else if bytes[cursor] == 34 {
                        let key = try scanString()
                        guard seen.insert(key).inserted else {
                            throw GamePackValidationError.malformedJSON("Duplicate key '\(key)' in pack manifest.")
                        }
                        frames[frameIndex] = .object(parentKey: parentKey, seen: seen, phase: .colon(key: key))
                    } else {
                        throw GamePackValidationError.malformedJSON("Trailing comma or invalid object key.")
                    }
                case .colon(let key):
                    guard bytes[cursor] == 58 else {
                        throw GamePackValidationError.malformedJSON("Expected ':' after key '\(key)'.")
                    }
                    cursor += 1
                    frames[frameIndex] = .object(parentKey: parentKey, seen: seen, phase: .value(key: key))
                case .value(let key):
                    frames[frameIndex] = .object(parentKey: parentKey, seen: seen, phase: .commaOrEnd)
                    let step = bytes[cursor]
                    if step == 123 {
                        if frames.count == 1 && key == "packSchemaVersion" { sawNonIntegerSchema = true }
                        cursor += 1
                        frames.append(.object(parentKey: key, seen: [], phase: .startOrEnd))
                    } else if step == 91 {
                        if frames.count == 1 && key == "packSchemaVersion" { sawNonIntegerSchema = true }
                        cursor += 1
                        frames.append(.array(parentKey: key, phase: .startOrEnd))
                    } else {
                        try consumeScalar(forObjectKey: key)
                    }
                case .commaOrEnd:
                    if bytes[cursor] == 44 {
                        cursor += 1
                        skipWS()
                        guard cursor < bytes.count, bytes[cursor] == 34 else {
                            throw GamePackValidationError.malformedJSON("Trailing comma in JSON object.")
                        }
                        let key = try scanString()
                        guard seen.insert(key).inserted else {
                            throw GamePackValidationError.malformedJSON("Duplicate key '\(key)' in pack manifest.")
                        }
                        frames[frameIndex] = .object(parentKey: parentKey, seen: seen, phase: .colon(key: key))
                    } else if bytes[cursor] == 125 {
                        cursor += 1
                        frames.removeLast()
                    } else {
                        throw GamePackValidationError.malformedJSON("Expected ',' or '}' in JSON object.")
                    }
                }
            case .array(let parentKey, let phase):
                switch phase {
                case .startOrEnd:
                    if bytes[cursor] == 93 {
                        cursor += 1
                        frames.removeLast()
                    } else {
                        frames[frameIndex] = .array(parentKey: parentKey, phase: .commaOrEnd)
                        let step = bytes[cursor]
                        if step == 123 {
                            cursor += 1
                            frames.append(.object(parentKey: nil, seen: [], phase: .startOrEnd))
                        } else if step == 91 {
                            cursor += 1
                            frames.append(.array(parentKey: nil, phase: .startOrEnd))
                        } else {
                            try consumeScalar(forObjectKey: nil)
                        }
                    }
                case .value:
                    frames[frameIndex] = .array(parentKey: parentKey, phase: .commaOrEnd)
                    let step = bytes[cursor]
                    if step == 123 {
                        cursor += 1
                        frames.append(.object(parentKey: nil, seen: [], phase: .startOrEnd))
                    } else if step == 91 {
                        cursor += 1
                        frames.append(.array(parentKey: nil, phase: .startOrEnd))
                    } else {
                        try consumeScalar(forObjectKey: nil)
                    }
                case .commaOrEnd:
                    if bytes[cursor] == 44 {
                        cursor += 1
                        skipWS()
                        guard cursor < bytes.count, bytes[cursor] != 93 else {
                            throw GamePackValidationError.malformedJSON("Trailing comma in JSON array.")
                        }
                        frames[frameIndex] = .array(parentKey: parentKey, phase: .value)
                    } else if bytes[cursor] == 93 {
                        cursor += 1
                        frames.removeLast()
                    } else {
                        throw GamePackValidationError.malformedJSON("Expected ',' or ']' in JSON array.")
                    }
                }
            }
        }
        skipWS()
        guard cursor == bytes.count else {
            throw GamePackValidationError.malformedJSON("Unexpected trailing bytes after JSON object.")
        }

        if let token = schemaVersionToken {
            if let version = Int(token), token.range(of: #"\A-?(?:0|[1-9][0-9]*)\z"#, options: .regularExpression) != nil {
                if version != GamePackManifest.currentSchemaVersion {
                    throw GamePackValidationError.unsupportedSchemaVersion(version)
                }
            } else if token.range(of: #"\A[1-9][0-9]*\z"#, options: .regularExpression) != nil {
                throw GamePackValidationError.unsupportedSchemaVersion(Int.max)
            } else {
                throw GamePackValidationError.invalidField("packSchemaVersion must be an integer.")
            }
        } else if sawNonIntegerSchema {
            throw GamePackValidationError.invalidField("packSchemaVersion must be an integer.")
        } else {
            throw GamePackValidationError.invalidField("packSchemaVersion is required.")
        }
        if let firstExactIntegerError {
            throw firstExactIntegerError
        }
    }
}
