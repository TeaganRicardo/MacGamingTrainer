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
        for (root, record) in records.readable {
            guard preparedHashes(in: record).contains(current) else { continue }
            guard (try? verifyBackup(root: root, record: record)) != nil,
                  let existing = try? entitlements(of: install.executable)
            else { return .conflict }
            guard hasRequiredDebugEntitlements(existing) else { return .repair }
            return legacyState == .repair ? .repair : .prepared
        }

        if current == originalExecutableSHA256 {
            switch legacyState {
            case .prepared, .repair: return .repair
            default: return .stock
            }
        }

        if !records.newer.isEmpty { return .newer }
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
            let readable = records.readable.filter { follows(records.newer, $0.0) }
            // The newer record may describe any file other than the supported
            // original. A file that is already prepared needs no change.
            if !records.newer.isEmpty, current != originalExecutableSHA256,
               !readable.contains(where: { preparedHashes(in: $0.1).contains(current) }) {
                guard state == .prepared, [.stock, .missing].contains(legacyPlugin?.state ?? .stock) else {
                    throw Self.newerRecord
                }
                return
            }
            // Every refusal comes before the removal of an earlier plug-in.
            let match = readable.first { preparedHashes(in: $0.1).contains(current) }
            let backup = try match.map { try verifyBackup(root: $0.0, record: $0.1) }
            let existing = try entitlements(of: install.executable)
            guard (existing["com.apple.security.get-task-allow"] as? Bool == true) == (match != nil) else {
                throw Self.conflict
            }
            if match == nil {
                guard current == originalExecutableSHA256, try arm64UUID(of: install.executable) == expectedUUID else {
                    throw WorkerFailure("incompatible", "daveTheDiver.status.incompatible")
                }
            }
            try restoreLegacyPluginIfNeeded(stopped: stopped)

            if let (root, matched) = match, let backup {
                var record = matched
                if hasRequiredDebugEntitlements(existing) {
                    if record.removeValue(forKey: "previous_prepared_sha256") != nil || record["status"] as? String != "prepared" {
                        record["status"] = "prepared"
                        try writeJSON(record, to: root.appendingPathComponent("manifest.json"))
                    }
                    return
                }
                let staged = try stagePrepared(root: root, record: &record, original: backup, previousPreparedSHA256: current)
                try atomicInstall(source: staged, destination: install.executable, expectedCurrent: current, stopped: stopped)
                record.removeValue(forKey: "previous_prepared_sha256")
                record["status"] = "prepared"
                try writeJSON(record, to: root.appendingPathComponent("manifest.json"))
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
            try writeJSON(record, to: root.appendingPathComponent("manifest.json"))

            let staged = try stagePrepared(root: root, record: &record, original: original)
            try atomicInstall(source: staged, destination: install.executable, expectedCurrent: current, stopped: stopped)
            record["status"] = "prepared"
            try writeJSON(record, to: root.appendingPathComponent("manifest.json"))
        }
    }

    func restore(stopped: () throws -> Void) throws {
        try BackendFiles.withLock(at: directory.appendingPathComponent("setup.lock")) {
            try stopped()
            let current = try sha256(of: install.executable)
            let records = records()
            let readable = records.readable.filter { follows(records.newer, $0.0) }
            let match = readable.first { _, record in
                record["original_sha256"] as? String == current || preparedHashes(in: record).contains(current)
            }
            if match == nil, !records.newer.isEmpty { throw Self.newerRecord }
            let isOriginal = match?.1["original_sha256"] as? String == current
            // Verified before the removal of an earlier plug-in, so a refusal changes nothing.
            let original = try isOriginal ? nil : match.map { try verifyBackup(root: $0.0, record: $0.1) }
            let hadLegacy = try restoreLegacyPluginIfNeeded(stopped: stopped)

            if let (root, matched) = match, let original {
                var record = matched
                try atomicInstall(
                    source: original,
                    destination: install.executable,
                    expectedCurrent: current,
                    originalSHA256: record["original_sha256"] as? String,
                    originalUUID: record["uuid"] as? String,
                    stopped: stopped
                )
                record.removeValue(forKey: "previous_prepared_sha256")
                record["status"] = "restored"
                try writeJSON(record, to: root.appendingPathComponent("manifest.json"))
                return
            }

            if isOriginal || current == originalExecutableSHA256 || hadLegacy { return }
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

    /// Whether this record is later than every record in a newer format. Originals
    /// that differ only in their signature are prepared to the same bytes, so a
    /// matching hash does not show which record installed a file. The order comes
    /// from the time in the folder name and the last change to the manifest, never
    /// from a field of a newer record. It is unknown unless both times agree.
    private func follows(_ newer: [URL], _ root: URL) -> Bool {
        func order(_ root: URL) -> (created: Substring, changed: Date)? {
            let name = root.lastPathComponent
            let manifest = root.appendingPathComponent("manifest.json").path
            guard let created = name.range(of: "^signature-[0-9]{8}-[0-9]{6}-", options: .regularExpression),
                  let attributes = try? FileManager.default.attributesOfItem(atPath: manifest),
                  let changed = attributes[.modificationDate] as? Date
            else { return nil }
            return (name[created], changed)
        }
        return newer.allSatisfy {
            guard let other = order($0), let own = order(root) else { return false }
            return other.created < own.created && other.changed < own.changed
        }
    }

    /// The records of this game, newest first, and the folders of those that a
    /// newer version wrote. One that cannot be read counts as newer, because its
    /// content is unknown.
    private func records() -> (readable: [(URL, Object)], newer: [URL]) {
        let entries: [URL]
        do {
            entries = try FileManager.default.contentsOfDirectory(
                at: backupParent, includingPropertiesForKeys: nil, options: []
            )
        } catch CocoaError.fileReadNoSuchFile {
            return ([], [])
        } catch { return ([], [backupParent]) }
        let sorted = entries
            .filter { $0.lastPathComponent.hasPrefix("signature-") }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
        var matched: [(URL, Object)] = []
        var newer: [URL] = []
        for root in sorted {
            let data: Data?
            do { data = try BackendFiles.read(root.appendingPathComponent("manifest.json")) } catch {
                newer.append(root)
                continue
            }
            guard let data, let record = try? BackendFiles.json(data) else { continue }
            let path = record["game"] as? String
            // Records from before the field existed are version 1. A damaged version is skipped.
            if (try? BackendFiles.newerVersion(of: record, than: 1, missing: 1)) != nil {
                if path == nil || path == install.bundle.path { newer.append(root) }
            } else if (try? BackendFiles.schemaVersion(record, missing: 1)) == 1, path == install.bundle.path {
                matched.append((root, record))
            }
        }
        return (matched, newer)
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
        record["status"] = "staged"
        record["prepared_sha256"] = try sha256(of: staged)
        if let previousPreparedSHA256 {
            record["previous_prepared_sha256"] = previousPreparedSHA256
        } else {
            record.removeValue(forKey: "previous_prepared_sha256")
        }
        try writeJSON(record, to: root.appendingPathComponent("manifest.json"))
        return staged
    }

    private func atomicInstall(
        source: URL,
        destination: URL,
        expectedCurrent: String,
        originalSHA256: String? = nil,
        originalUUID: String? = nil,
        stopped: () throws -> Void
    ) throws {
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

        try stopped()
        guard try sha256(of: destination) == expectedCurrent else { throw Self.conflict }
        guard rename(staged.path, destination.path) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        BackendFiles.syncDirectory(parentDir)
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

    private func writeJSON(_ value: Object, to url: URL) throws {
        let data = try JSONSerialization.data(
            withJSONObject: value, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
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
