#if canImport(Darwin)
import Darwin
import Foundation
import MachO

/// Reversible debug-signature preparation and restoration for DAVE THE DIVER,
/// matching Hades II's backup/entitlement safety contract while preserving
/// restoration of earlier Unity plug-in installations.
struct DavePreparation {
    enum State: String { case missing, stock, prepared, repair, conflict, newer }
    typealias Object = [String: Any]

    private struct CommandResult {
        let status: Int32
        let stdout: Data
        let stderr: Data
    }

    static let conflict = WorkerFailure("plugin_conflict", "daveTheDiver.error.pluginConflict")
    private static let newerRecord = WorkerFailure("newer_format", "daveTheDiver.error.newerBackupRecord")
    private static let commandTimeoutSeconds: TimeInterval = 30

    private let install: SteamBundleInstall
    private let helper: URL
    private let directory: URL
    private let bundleIdentifier: String
    private let executableName: String
    private let expectedUUID: String
    private let originalExecutableSHA256: String

    init(
        install: SteamBundleInstall,
        helper: URL,
        directory: URL,
        bundleIdentifier: String,
        executableName: String,
        expectedUUID: UUID,
        originalExecutableSHA256: String
    ) {
        self.install = install
        self.helper = helper
        self.directory = directory
        self.bundleIdentifier = bundleIdentifier
        self.executableName = executableName
        self.expectedUUID = expectedUUID.uuidString.uppercased()
        self.originalExecutableSHA256 = originalExecutableSHA256.lowercased()
    }

    private var backupParent: URL {
        directory.appendingPathComponent("backups", isDirectory: true)
    }

    private var legacyPlugin: DaveUnityPlugin? {
        try? DaveUnityPlugin(install: install, helper: helper, directory: directory)
    }

    var state: State {
        let legacyState = legacyPlugin?.state ?? .stock
        if legacyState == .conflict { return .conflict }

        guard let current = try? sha256(of: install.executable) else { return .missing }

        let records = records()
        guard records.scannable else { return .newer }
        let matching = records.readable.filter { preparedHashes(in: $0.1).contains(current) }
        let proven = matching.filter { installationProof($0.1, current: current, executable: install.executable) != nil }
        guard proven.count <= 1, !records.opaque || matching.isEmpty || proven.count == 1 else { return .newer }
        for (root, record) in proven.isEmpty ? matching : proven {
            guard (try? verifyBackup(root: root, record: record)) != nil,
                  let existing = try? entitlements(of: install.executable)
            else { return records.opaque ? .newer : .conflict }
            guard hasRequiredDebugEntitlements(existing) else { return .repair }
            return legacyState == .repair ? .repair : .prepared
        }

        if current == originalExecutableSHA256 {
            // With opaque records this exact original supports a fresh
            // preparation, but no matching record authorizes Restore.
            if records.opaque { return .stock }
            switch legacyState {
            case .prepared, .repair: return .repair
            default: return .stock
            }
        }

        if records.opaque { return .newer }
        if let existing = try? entitlements(of: install.executable),
           existing["com.apple.security.get-task-allow"] as? Bool == true {
            return .conflict
        }
        return .conflict
    }

    func prepare(stopped: () throws -> Void) throws {
        try BackendFiles.withLock(at: directory.appendingPathComponent("setup.lock")) {
            try stopped()
            let current = try sha256(of: install.executable)
            let records = records()
            guard records.scannable else { throw Self.newerRecord }
            let matching = records.readable.filter { preparedHashes(in: $0.1).contains(current) }
            let proven = matching.filter { installationProof($0.1, current: current, executable: install.executable) != nil }
            guard proven.count <= 1 else { throw Self.newerRecord }
            let readable = proven.isEmpty ? matching : proven
            var requiredIdentity: String?
            if records.opaque {
                if let (root, record) = readable.first {
                    // Preflight the first record that will actually be used
                    // before removing a legacy plug-in, even for stock.
                    requiredIdentity = installationProof(record, current: current, executable: install.executable)
                    guard requiredIdentity != nil, (try? verifyBackup(root: root, record: record)) != nil,
                          (try? entitlements(of: install.executable)["com.apple.security.get-task-allow"] as? Bool) == true
                    else { throw Self.newerRecord }
                } else {
                    guard current == originalExecutableSHA256,
                          (try? arm64UUID(of: install.executable)) == expectedUUID else { throw Self.newerRecord }
                }
            }
            // Without opaque records, too, refuse before removing a legacy plug-in.
            if let (root, record) = readable.first {
                _ = try verifyBackup(root: root, record: record)
                guard try entitlements(of: install.executable)["com.apple.security.get-task-allow"] as? Bool == true else {
                    throw Self.conflict
                }
            } else {
                if let existing = try? entitlements(of: install.executable),
                   existing["com.apple.security.get-task-allow"] as? Bool == true {
                    throw Self.conflict
                }
                guard current == originalExecutableSHA256, try arm64UUID(of: install.executable) == expectedUUID else {
                    throw WorkerFailure("incompatible", "daveTheDiver.status.incompatible")
                }
            }
            try restoreLegacyPluginIfNeeded(stopped: stopped)
            if let requiredIdentity, fileIdentity(at: install.executable) != requiredIdentity {
                throw WorkerFailure("operation_failed", "daveTheDiver.error.installationUnverified")
            }

            for (root, var record) in readable {
                let original = try verifyBackup(root: root, record: record)
                let existing = try entitlements(of: install.executable)
                if hasRequiredDebugEntitlements(existing) {
                    if let requiredIdentity, fileIdentity(at: install.executable) != requiredIdentity {
                        throw WorkerFailure("operation_failed", "daveTheDiver.error.installationUnverified")
                    }
                    if record.removeValue(forKey: "previous_prepared_sha256") != nil || record["status"] as? String != "prepared" {
                        record["status"] = "prepared"
                        try writeRecord(&record, to: root.appendingPathComponent("manifest.json"))
                    }
                    return
                }
                let staged = try stagePrepared(root: root, record: &record, original: original, previousPreparedSHA256: current)
                let installed = try atomicInstall(source: staged, destination: install.executable, expectedCurrent: current,
                                                  expectedIdentity: requiredIdentity, stopped: stopped)
                record["installedIdentity"] = installed
                record.removeValue(forKey: "previous_prepared_sha256")
                record["status"] = "prepared"
                try writeRecord(&record, to: root.appendingPathComponent("manifest.json"))
                return
            }

            let root = try makeBackupDirectory(prefix: "signature")
            let original = root.appendingPathComponent(executableName)
            try FileManager.default.copyItem(at: install.executable, to: original)

            var record: Object = [
                "schemaVersion": 1,
                "uuid": expectedUUID,
                "game": install.bundle.path,
                "original_sha256": current,
                "status": "backed_up",
            ]
            _ = try verifyBackup(root: root, record: record)

            let details = try runCommand("/usr/bin/codesign", ["-dvvv", install.executable.path], allowed: [0, 1])
            try (details.stdout + details.stderr).write(to: root.appendingPathComponent("original-signature.txt"))
            try writeRecord(&record, to: root.appendingPathComponent("manifest.json"))

            let staged = try stagePrepared(root: root, record: &record, original: original)
            let installed = try atomicInstall(source: staged, destination: install.executable, expectedCurrent: current, stopped: stopped)
            record["installedIdentity"] = installed
            record["status"] = "prepared"
            try writeRecord(&record, to: root.appendingPathComponent("manifest.json"))
        }
    }

    func restore(stopped: () throws -> Void) throws {
        try BackendFiles.withLock(at: directory.appendingPathComponent("setup.lock")) {
            try stopped()
            let current = try sha256(of: install.executable)
            let records = records()
            guard records.scannable else { throw Self.newerRecord }
            let matching = records.readable.filter { preparedHashes(in: $0.1).contains(current) }
            let proven = matching.filter { installationProof($0.1, current: current, executable: install.executable) != nil }
            guard proven.count <= 1 else { throw Self.newerRecord }
            var readable = proven.isEmpty ? records.readable : proven
            var requiredIdentity: String?
            if records.opaque {
                if let original = readable.first(where: { $0.1["original_sha256"] as? String == current }) {
                    // The installed bytes are already an independently known
                    // original, but verify its backup before plug-in removal.
                    guard (try? verifyBackup(root: original.0, record: original.1)) != nil else { throw Self.newerRecord }
                    readable = [original]
                } else {
                    guard proven.count == 1, let (root, record) = proven.first,
                          (try? verifyBackup(root: root, record: record)) != nil,
                          let identity = installationProof(record, current: current, executable: install.executable)
                    else { throw Self.newerRecord }
                    requiredIdentity = identity
                    readable = proven
                }
            } else if let (root, record) = readable.first(where: { _, record in
                record["original_sha256"] as? String == current || preparedHashes(in: record).contains(current)
            }), record["original_sha256"] as? String != current {
                // As in prepare, refuse before removing a legacy plug-in.
                _ = try verifyBackup(root: root, record: record)
            }
            let hadLegacy = try restoreLegacyPluginIfNeeded(stopped: stopped)
            if let requiredIdentity, fileIdentity(at: install.executable) != requiredIdentity {
                throw WorkerFailure("operation_failed", "daveTheDiver.error.installationUnverified")
            }

            for (root, var record) in readable {
                if record["original_sha256"] as? String == current { return }
                guard preparedHashes(in: record).contains(current) else { continue }
                let original = try verifyBackup(root: root, record: record)
                _ = try atomicInstall(
                    source: original,
                    destination: install.executable,
                    expectedCurrent: current,
                    expectedIdentity: requiredIdentity,
                    originalSHA256: record["original_sha256"] as? String,
                    originalUUID: record["uuid"] as? String,
                    stopped: stopped
                )
                record.removeValue(forKey: "installedIdentity")
                record.removeValue(forKey: "previous_prepared_sha256")
                record["status"] = "restored"
                try writeRecord(&record, to: root.appendingPathComponent("manifest.json"))
                return
            }

            if current == originalExecutableSHA256 || hadLegacy { return }
            throw Self.conflict
        }
    }

    // MARK: - Helpers

    @discardableResult
    private func restoreLegacyPluginIfNeeded(stopped: () throws -> Void) throws -> Bool {
        guard let plugin = legacyPlugin else { return false }
        switch plugin.state {
        case .stock, .missing:
            return false
        case .prepared, .repair:
            try plugin.change(install: false, stopped: stopped)
            return true
        case .conflict:
            throw Self.conflict
        }
    }

    private func hasRequiredDebugEntitlements(_ permissions: Object) -> Bool {
        permissions["com.apple.security.get-task-allow"] as? Bool == true
            && permissions["com.apple.security.cs.disable-library-validation"] as? Bool == true
            && (permissions["com.apple.security.cs.disable-executable-page-protection"] as? Bool == true
                || permissions["com.apple.security.cs.allow-unsigned-executable-memory"] as? Bool == true)
    }

    private func sha256(of url: URL) throws -> String {
        saveHash(try Data(contentsOf: url, options: .mappedIfSafe))
    }

    private func arm64UUID(of executable: URL) throws -> String {
        let probe = SteamBundleInstall(bundle: executable, executable: executable, manifest: executable)
        guard let uuid = probe.sliceUUID(cpu: CPU_TYPE_ARM64) else { throw Self.conflict }
        return uuid.uppercased()
    }

    private func entitlements(of executable: URL) throws -> Object {
        let result = try runCommand("/usr/bin/codesign", ["-d", "--entitlements", ":-", executable.path], allowed: [0])
        let combined = result.stdout + result.stderr
        let startMarker = Data("<?xml".utf8)
        let endMarker = Data("</plist>".utf8)
        guard let startRange = combined.range(of: startMarker),
              let endRange = combined.range(of: endMarker, options: [], in: startRange.lowerBound..<combined.endIndex)
        else { return [:] }
        let xml = combined[startRange.lowerBound..<endRange.upperBound]
        guard let plist = try? PropertyListSerialization.propertyList(from: xml, format: nil) as? Object else {
            throw Self.conflict
        }
        return plist
    }

    /// A matching signature hash is not an installation identity: signing
    /// two originals can yield identical bytes. Record the exact file that
    /// our own atomic install published, never infer ownership from dates.
    private func fileIdentity(_ info: stat) -> String? {
        guard info.st_mode & S_IFMT == S_IFREG else { return nil }
        return [String(info.st_dev), String(info.st_ino), String(info.st_gen), String(info.st_size),
                String(info.st_birthtimespec.tv_sec), String(info.st_birthtimespec.tv_nsec),
                String(info.st_ctimespec.tv_sec), String(info.st_ctimespec.tv_nsec),
                String(info.st_mtimespec.tv_sec), String(info.st_mtimespec.tv_nsec)].joined(separator: ":")
    }

    private func fileIdentity(at url: URL) -> String? {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return nil }
        return fileIdentity(info)
    }

    private func fileIdentity(fd: Int32) -> String? {
        var info = stat()
        guard fstat(fd, &info) == 0 else { return nil }
        return fileIdentity(info)
    }

    private func installationProof(_ record: Object, current: String, executable: URL) -> String? {
        guard record["prepared_sha256"] as? String == current,
              let proof = record["installedIdentity"] as? String,
              let identity = fileIdentity(at: executable),
              // The first field is the device number, which changes when a drive is attached again.
              proof.drop(while: { $0 != ":" }) == identity.drop(while: { $0 != ":" }) else { return nil }
        return identity
    }

    /// Read only records with an unambiguous v1 schema. Unreadable records
    /// may describe this executable, so retain them and fail closed.
    private func records() -> (readable: [(URL, Object)], opaque: Bool, scannable: Bool) {
        let entries: [URL]
        do {
            entries = try FileManager.default.contentsOfDirectory(at: backupParent, includingPropertiesForKeys: nil)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return ([], false, true)
        } catch {
            return ([], true, false)
        }
        let sorted = entries
            .filter { $0.lastPathComponent.hasPrefix("signature-") }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
        var matched: [(URL, Object)] = []
        var opaque = false
        for root in sorted {
            // Prepare writes the manifest, then the debug entitlements, and only then
            // installs. A folder with neither never replaced the game. One that lost
            // only its manifest may have.
            if let names = try? FileManager.default.contentsOfDirectory(atPath: root.path),
               !names.contains("manifest.json"), !names.contains("debug-entitlements.plist") { continue }
            guard let data = try? Data(contentsOf: root.appendingPathComponent("manifest.json")),
                  (try? TrainerJSON.object(with: data, rejectTrailingCommas: true, uniqueKeys: true,
                                           number: { _ in NSNumber(value: 0) })) != nil,
                  let record = try? BackendFiles.json(data),
                  let path = record["game"] as? String else {
                opaque = true
                continue
            }
            guard path == install.bundle.path else { continue }
            guard (try? BackendFiles.schemaVersion(record, missing: 1)) == 1 else {
                opaque = true
                continue
            }
            matched.append((root, record))
        }
        return (matched, opaque, true)
    }

    private func preparedHashes(in record: Object) -> Set<String> {
        var result = Set<String>()
        for key in ["prepared_sha256", "previous_prepared_sha256"] {
            if let value = record[key] as? String, !value.isEmpty { result.insert(value) }
        }
        return result
    }

    private func verifyBackup(root: URL, record: Object) throws -> URL {
        let original = root.appendingPathComponent(executableName)
        guard let expectedSHA = record["original_sha256"] as? String,
              let actualSHA = try? sha256(of: original),
              actualSHA == expectedSHA,
              let recordUUID = record["uuid"] as? String,
              let actualUUID = try? arm64UUID(of: original),
              actualUUID == recordUUID.uppercased()
        else { throw Self.conflict }
        return original
    }

    private func stagePrepared(
        root: URL,
        record: inout Object,
        original: URL,
        previousPreparedSHA256: String? = nil
    ) throws -> URL {
        var permissions = (try? entitlements(of: original)) ?? [:]
        let originalPlist = try PropertyListSerialization.data(fromPropertyList: permissions, format: .xml, options: 0)
        try originalPlist.write(to: root.appendingPathComponent("original-entitlements.plist"))

        permissions["com.apple.security.get-task-allow"] = true
        permissions["com.apple.security.cs.disable-library-validation"] = true
        if permissions["com.apple.security.cs.disable-executable-page-protection"] as? Bool != true {
            permissions["com.apple.security.cs.allow-unsigned-executable-memory"] = true
        }
        let debugPlist = try PropertyListSerialization.data(fromPropertyList: permissions, format: .xml, options: 0)
        let entitlementPath = root.appendingPathComponent("debug-entitlements.plist")
        try debugPlist.write(to: entitlementPath)

        let staged = root.appendingPathComponent(executableName + ".debug")
        try? FileManager.default.removeItem(at: staged)
        try FileManager.default.copyItem(at: original, to: staged)

        _ = try runCommand(
            "/usr/bin/codesign",
            [
                "--force", "--sign", "-",
                "--identifier", bundleIdentifier,
                "--options", "runtime",
                "--entitlements", entitlementPath.path,
                staged.path,
            ]
        )
        _ = try runCommand("/usr/bin/codesign", ["--verify", "--strict", staged.path])
        let verified = try entitlements(of: staged)
        let recordUUID = (record["uuid"] as? String)?.uppercased()
        guard try arm64UUID(of: staged) == recordUUID, hasRequiredDebugEntitlements(verified) else {
            throw Self.conflict
        }
        record.removeValue(forKey: "installedIdentity")
        record["status"] = "staged"
        record["prepared_sha256"] = try sha256(of: staged)
        if let previousPreparedSHA256 {
            record["previous_prepared_sha256"] = previousPreparedSHA256
        } else {
            record.removeValue(forKey: "previous_prepared_sha256")
        }
        try writeRecord(&record, to: root.appendingPathComponent("manifest.json"))
        return staged
    }

    private func atomicInstall(
        source: URL,
        destination: URL,
        expectedCurrent: String,
        expectedIdentity: String? = nil,
        originalSHA256: String? = nil,
        originalUUID: String? = nil,
        stopped: () throws -> Void
    ) throws -> String {
        try FileManager.default.createDirectory(at: backupParent, withIntermediateDirectories: true)
        let expectedSource = try sha256(of: source)
        let verificationDir = try makeBackupDirectory(prefix: "verification")
        defer { try? FileManager.default.removeItem(at: verificationDir) }

        let verified = verificationDir.appendingPathComponent(executableName)
        try FileManager.default.copyItem(at: source, to: verified)
        guard try sha256(of: verified) == expectedSource else { throw Self.conflict }

        if let originalSHA256, expectedSource == originalSHA256 {
            guard try arm64UUID(of: verified) == originalUUID?.uppercased() else { throw Self.conflict }
        } else if expectedSource == originalExecutableSHA256 {
            guard try arm64UUID(of: verified) == expectedUUID else { throw Self.conflict }
        } else {
            _ = try runCommand("/usr/bin/codesign", ["--verify", "--strict", verified.path])
        }

        let parentDir = destination.deletingLastPathComponent()
        var pattern = parentDir.appendingPathComponent(".trainer-XXXXXX").path.utf8CString
        let fd = pattern.withUnsafeMutableBufferPointer { mkstemp($0.baseAddress!) }
        guard fd >= 0 else { throw Self.conflict }
        close(fd)
        let stagedPath = String(decoding: pattern.dropLast().map(UInt8.init(bitPattern:)), as: UTF8.self)
        let staged = URL(fileURLWithPath: stagedPath)
        defer { try? FileManager.default.removeItem(at: staged) }

        try? FileManager.default.removeItem(at: staged)
        try FileManager.default.copyItem(at: verified, to: staged)
        guard try sha256(of: staged) == expectedSource else { throw Self.conflict }
        let handle = try FileHandle(forReadingFrom: staged)
        defer { try? handle.close() }
        try handle.synchronize()

        guard fileIdentity(fd: handle.fileDescriptor) != nil else { throw Self.conflict }
        try stopped()
        guard try sha256(of: destination) == expectedCurrent else { throw Self.conflict }
        if let expectedIdentity, fileIdentity(at: destination) != expectedIdentity {
            throw WorkerFailure("operation_failed", "daveTheDiver.error.installationUnverified",
                                diagnostic: "Installed file identity changed during the operation; original backup retained.")
        }
        guard rename(staged.path, destination.path) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        BackendFiles.syncDirectory(parentDir)
        // The still-open descriptor belongs to the file just installed.
        // Do not report success or record false proof if the path no longer
        // identifies it. The staged record and original backup remain.
        guard let installed = fileIdentity(fd: handle.fileDescriptor),
              fileIdentity(at: destination) == installed else {
            throw WorkerFailure("operation_failed", "daveTheDiver.error.installationUnverified",
                                diagnostic: "Installed file could not be verified after replacement; original backup retained.")
        }
        return installed
    }

    private func makeBackupDirectory(prefix: String) throws -> URL {
        try FileManager.default.createDirectory(at: backupParent, withIntermediateDirectories: true)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let template = prefix == "verification"
            ? "verification-XXXXXX"
            : "\(prefix)-\(formatter.string(from: Date()))-XXXXXX"
        var buffer = backupParent.appendingPathComponent(template).path.utf8CString
        let created = buffer.withUnsafeMutableBufferPointer { mkdtemp($0.baseAddress!) }
        guard created != nil else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        let path = String(decoding: buffer.dropLast().map(UInt8.init(bitPattern:)), as: UTF8.self)
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    private func writeRecord(_ record: inout Object, to url: URL) throws {
        record["schemaVersion"] = 1
        let data = try JSONSerialization.data(
            withJSONObject: record, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        )
        try BackendFiles.write(data, to: url)
    }

    private func runCommand(_ program: String, _ arguments: [String], allowed: Set<Int32> = [0]) throws -> CommandResult {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: program)
        task.arguments = arguments
        let outPipe = Pipe()
        let errPipe = Pipe()
        task.standardInput = FileHandle.nullDevice
        task.standardOutput = outPipe
        task.standardError = errPipe

        let exited = DispatchSemaphore(value: 0)
        task.terminationHandler = { _ in exited.signal() }
        do { try task.run() } catch { throw Self.conflict }

        var stdout = Data()
        var stderr = Data()
        let readers = DispatchGroup()
        readers.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            stdout = outPipe.fileHandleForReading.readDataToEndOfFile()
            readers.leave()
        }
        readers.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            stderr = errPipe.fileHandleForReading.readDataToEndOfFile()
            readers.leave()
        }

        if exited.wait(timeout: .now() + Self.commandTimeoutSeconds) != .success {
            if task.isRunning { task.terminate() }
            _ = exited.wait(timeout: .now() + 2)
            if task.isRunning { kill(task.processIdentifier, SIGKILL) }
            throw Self.conflict
        }
        readers.wait()

        let status = task.terminationStatus
        guard task.terminationReason == .exit, allowed.contains(status) else {
            throw Self.conflict
        }
        return CommandResult(status: status, stdout: stdout, stderr: stderr)
    }
}
#endif
