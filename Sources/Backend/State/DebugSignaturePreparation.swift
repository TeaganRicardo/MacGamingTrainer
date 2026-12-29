#if canImport(Darwin)
import CryptoKit
import Darwin
import Foundation
import MachO

/// Reversible debug signature for a stopped arm64 game, so that Direct can open its process.
///
/// Each preparation keeps the original executable, both entitlement lists and a record in its own
/// `backups/signature-*` folder. Prepare and Restore hold one setup lock, replace the executable
/// atomically, and refuse whatever they cannot verify.
struct DebugSignaturePreparation {
    enum State: String { case missing, stock, prepared, repair, conflict, newer }
    typealias Object = [String: Any]

    struct CommandResult {
        let status: Int32
        let stdout: Data
        let stderr: Data
    }

    private struct Backup {
        let root: URL
        var record: Object
    }

    private struct Records {
        var readable: [Backup] = []
        /// A record that this version cannot read may describe the installed file.
        var opaque = false
        /// The readable records whose prepared file has the installed bytes.
        var matching: [Backup] = []
        /// The one whose own installation is still in place, and that file's identity.
        var proven: (backup: Backup, identity: String)?
    }

    private static let recordVersion = 1
    private static let debugEntitlement = "com.apple.security.get-task-allow"
    private static let libraryEntitlement = "com.apple.security.cs.disable-library-validation"
    private static let commandTimeoutSeconds: TimeInterval = 30
    private static let newerRecord = WorkerFailure(
        "newer_format",
        "host.preparation.error.newerRecord",
        diagnostic: "A signature backup record uses a newer or unreadable format. No files were changed."
    )

    private let install: SteamBundleInstall
    private let canonicalBundlePath: String
    private let directory: URL
    private let bundleIdentifier: String
    private let executableName: String
    private let supportedUUID: String
    private let supportedOriginalSHA256: String
    private let extraEntitlements: [[String]]

    /// Every prepared executable allows debugging and turns off library validation.
    /// `extraEntitlements` lists what else the game needs. Any name in a group is enough,
    /// and Prepare adds the first one when the original has none of them.
    init(
        install: SteamBundleInstall,
        directory: URL,
        bundleIdentifier: String,
        executableName: String,
        supportedUUID: String,
        supportedOriginalSHA256: String,
        extraEntitlements: [[String]] = []
    ) {
        // Pin the physical bundle and executable directory before scanning
        // records. A library symlink retarget during maintenance must never
        // redirect the later atomic replacement into a different install.
        let bundle = install.bundle.resolvingSymlinksInPath().standardizedFileURL
        let executable = install.executable.deletingLastPathComponent()
            .resolvingSymlinksInPath().standardizedFileURL
            .appendingPathComponent(install.executable.lastPathComponent)
        self.install = SteamBundleInstall(bundle: bundle, executable: executable, manifest: install.manifest)
        canonicalBundlePath = bundle.path
        self.directory = directory
        self.bundleIdentifier = bundleIdentifier
        self.executableName = executableName
        self.supportedUUID = supportedUUID.uppercased()
        self.supportedOriginalSHA256 = supportedOriginalSHA256.lowercased()
        self.extraEntitlements = extraEntitlements
    }

    /// What is installed now, and whether a record that this version cannot read is beside it.
    func inspect() -> (state: State, opaqueRecords: Bool) {
        guard let current = try? sha256(of: install.executable) else { return (.missing, false) }
        guard let records = try? scanRecords(for: current),
              !records.opaque || records.matching.isEmpty || records.proven != nil else { return (.newer, true) }
        if let backup = records.proven?.backup ?? records.matching.first {
            guard (try? verifyBackup(backup)) != nil, let installed = try? entitlements(of: install.executable)
            else { return (records.opaque ? .newer : .conflict, records.opaque) }
            return (isPrepared(installed) ? .prepared : .repair, records.opaque)
        }
        if current == supportedOriginalSHA256 { return (.stock, records.opaque) }
        return (records.opaque ? .newer : .conflict, records.opaque)
    }

    /// - Parameters:
    ///   - evidence: More fields for a new record, given the backup of the original.
    ///   - beforeChange: Runs after every check and before the first change to the game. It gets
    ///     whether a new backup is needed, and whether the installed file is the supported original.
    @discardableResult
    func prepare(
        evidence: (URL) throws -> Object = { _ in [:] },
        beforeChange: (_ needsBackup: Bool, _ supported: Bool) throws -> Void = { _, _ in },
        stopped: () throws -> Void
    ) throws -> Object {
        try withSetupLock {
            try stopped()
            let current = try sha256(of: install.executable)
            let records = try scanRecords(for: current)
            let existing = records.proven?.backup ?? records.matching.first
            let identity = records.opaque ? records.proven?.identity : nil
            let installed: Object
            if let existing {
                if records.opaque {
                    guard identity != nil, (try? verifyBackup(existing)) != nil else { throw Self.newerRecord }
                } else {
                    try verifyBackup(existing)
                }
                installed = try entitlements(of: install.executable)
                guard installed[Self.debugEntitlement] as? Bool == true else {
                    throw WorkerFailure(
                        "invalid_request",
                        "host.preparation.error.missingDebugPermission",
                        diagnostic: "Prepared file failed its entitlement check."
                    )
                }
            } else {
                // Only the supported original is known to be untouched. The newer
                // record may describe any other file, which is then not an original.
                guard !records.opaque || isSupportedOriginal(current) else { throw Self.newerRecord }
                installed = try entitlements(of: install.executable)
                guard installed[Self.debugEntitlement] as? Bool != true else {
                    throw WorkerFailure(
                        "invalid_request",
                        "host.preparation.error.noMatchingBackup",
                        diagnostic: "The executable is already modified and has no matching original backup. No files were overwritten."
                    )
                }
            }
            try beforeChange(existing == nil, isSupportedOriginal(current))
            if let identity, fileIdentity(at: install.executable) != identity {
                throw unverified("Installed file identity changed during the operation; original backup retained.")
            }

            var backup: Backup
            if let existing {
                backup = existing
                if isPrepared(installed) {
                    if backup.record.removeValue(forKey: "previous_prepared_sha256") != nil
                        || backup.record["status"] as? String != "prepared" {
                        backup.record["status"] = "prepared"
                        try write(&backup)
                    }
                    return [
                        "prepared": true,
                        "already_prepared": true,
                        "backup": backup.root.path,
                        "manifest": backup.record,
                    ]
                }
            } else {
                backup = try backUp(current, evidence: evidence)
            }
            let staged = try stage(&backup, replacing: existing == nil ? nil : current)
            backup.record["installedIdentity"] = try atomicInstall(
                staged.file, sha256: staged.sha256, over: current, identity: identity, stopped: stopped
            )
            backup.record.removeValue(forKey: "previous_prepared_sha256")
            backup.record["status"] = "prepared"
            try write(&backup)
            var result: Object = [
                "prepared": true,
                "already_prepared": false,
                "backup": backup.root.path,
                "manifest": backup.record,
            ]
            if existing != nil { result["upgraded"] = true }
            return result
        }
    }

    /// `restoreOther` runs after every check and before the first change to the game. It removes what
    /// the game installed apart from this signature, and returns whether there was anything.
    @discardableResult
    func restore(restoreOther: () throws -> Bool = { false }, stopped: () throws -> Void) throws -> Object {
        try withSetupLock {
            try stopped()
            let current = try sha256(of: install.executable)
            let records = try scanRecords(for: current)
            func isOriginal(_ backup: Backup) -> Bool { backup.record["original_sha256"] as? String == current }

            let selected: Backup?
            if records.opaque {
                // A corrupt readable record can falsely label a prepared file as
                // its original. Verify the actual backup before reporting an
                // already-restored result, and prefer real installation proof.
                guard let backup = records.proven?.backup ?? records.readable.first(where: isOriginal),
                      (try? verifyBackup(backup)) != nil else { throw Self.newerRecord }
                selected = backup
            } else {
                selected = records.proven?.backup ?? records.readable.first {
                    isOriginal($0) || preparedHashes(in: $0.record).contains(current)
                }
                if let selected, !isOriginal(selected) { try verifyBackup(selected) }
            }
            let restoredOther = try restoreOther()

            guard var backup = selected else {
                guard restoredOther || current == supportedOriginalSHA256 else {
                    throw WorkerFailure(
                        "invalid_request",
                        "host.preparation.error.noOriginalBackup",
                        diagnostic: "No original backup matches the current file. No files were overwritten."
                    )
                }
                return ["restored": true, "already_restored": true]
            }
            if isOriginal(backup) { return ["restored": true, "already_restored": true] }
            // verifyBackup proved both of these fields.
            guard let original = backup.record["original_sha256"] as? String,
                  let uuid = backup.record["uuid"] as? String else { throw backupCorrupt }
            _ = try atomicInstall(
                backup.root.appendingPathComponent(executableName),
                sha256: original,
                uuid: uuid.uppercased(),
                over: current,
                identity: records.opaque ? records.proven?.identity : nil,
                stopped: stopped
            )
            backup.record.removeValue(forKey: "installedIdentity")
            backup.record.removeValue(forKey: "previous_prepared_sha256")
            backup.record["status"] = "restored"
            try write(&backup)
            return [
                "restored": true,
                "already_restored": false,
                "backup": backup.root.path,
            ]
        }
    }

    // MARK: - Records

    private var backupParent: URL {
        directory.appendingPathComponent("backups", isDirectory: true)
    }

    /// Steam can rediscover one physical installation through a different
    /// library alias. New records name the canonical bundle; a legacy alias
    /// may have been retargeted, so a prepared file must still prove that
    /// record's own installed identity before adopting the alias.
    private func matchesBundle(_ path: String, record: Object, current: String) -> Bool {
        guard path.hasPrefix("/") else { return false }
        let canonical = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
        guard canonical == canonicalBundlePath else { return false }
        return path == canonical || record["original_sha256"] as? String == current
            || installationProof(record, current: current) != nil
    }

    private func withSetupLock<T>(_ body: () throws -> T) throws -> T {
        try BackendFiles.withLock(at: directory.appendingPathComponent("setup.lock"), body)
    }

    /// Read only records with an unambiguous v1 schema. Unreadable records
    /// may describe this executable, so retain them and fail closed.
    private func scanRecords(for current: String) throws -> Records {
        let entries: [URL]
        do {
            entries = try FileManager.default.contentsOfDirectory(at: backupParent, includingPropertiesForKeys: nil)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return Records()
        } catch {
            throw Self.newerRecord
        }
        let sorted = entries
            .filter { $0.lastPathComponent.hasPrefix("signature-") }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
        var records = Records()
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
                records.opaque = true
                continue
            }
            guard matchesBundle(path, record: record, current: current) else { continue }
            guard (try? BackendFiles.schemaVersion(record, missing: Self.recordVersion)) == Self.recordVersion else {
                records.opaque = true
                continue
            }
            records.readable.append(Backup(root: root, record: record))
        }
        records.matching = records.readable.filter { preparedHashes(in: $0.record).contains(current) }
        let proven = records.matching.compactMap { backup in
            installationProof(backup.record, current: current).map { (backup: backup, identity: $0) }
        }
        guard proven.count <= 1 else { throw Self.newerRecord }
        records.proven = proven.first
        return records
    }

    private func preparedHashes(in record: Object) -> Set<String> {
        var result = Set<String>()
        for key in ["prepared_sha256", "previous_prepared_sha256"] {
            if let value = record[key] as? String, !value.isEmpty { result.insert(value) }
        }
        return result
    }

    private func write(_ backup: inout Backup) throws {
        backup.record["schemaVersion"] = Self.recordVersion
        let data = try JSONSerialization.data(
            withJSONObject: backup.record, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        )
        try BackendFiles.write(data, to: backup.root.appendingPathComponent("manifest.json"))
    }

    private func backUp(_ current: String, evidence: (URL) throws -> Object) throws -> Backup {
        let root = try makeDirectory(prefix: "signature")
        let original = root.appendingPathComponent(executableName)
        try FileManager.default.copyItem(at: install.executable, to: original)
        var backup = Backup(root: root, record: [
            "game": canonicalBundlePath,
            "original_sha256": current,
            "status": "backed_up",
        ])
        backup.record["uuid"] = arm64UUID(of: original)
        try verifyBackup(backup)
        for (key, value) in try evidence(original) { backup.record[key] = value }

        let details = try Self.run("/usr/bin/codesign", ["-dvvv", install.executable.path])
        try (details.stdout + details.stderr).write(to: root.appendingPathComponent("original-signature.txt"))
        try write(&backup)
        return backup
    }

    private func verifyBackup(_ backup: Backup) throws {
        let original = backup.root.appendingPathComponent(executableName)
        guard let expectedSHA = backup.record["original_sha256"] as? String,
              let actualSHA = try? sha256(of: original),
              actualSHA == expectedSHA
        else { throw backupCorrupt }
        guard let expectedUUID = backup.record["uuid"] as? String,
              arm64UUID(of: original) == expectedUUID.uppercased()
        else {
            throw WorkerFailure(
                "invalid_request",
                "host.preparation.error.backupUUIDMismatch",
                diagnostic: "Backup UUID mismatch."
            )
        }
    }

    private var backupCorrupt: WorkerFailure {
        WorkerFailure(
            "invalid_request",
            "host.preparation.error.backupCorrupt",
            diagnostic: "The original backup is damaged or does not match the record. No game files were overwritten."
        )
    }

    // MARK: - Signature

    private func isPrepared(_ permissions: Object) -> Bool {
        ([[Self.debugEntitlement], [Self.libraryEntitlement]] + extraEntitlements).allSatisfy { group in
            group.contains { permissions[$0] as? Bool == true }
        }
    }

    /// The entitlements of a signed executable, or none when its signature has none.
    /// A signature that cannot be read is never taken for one without entitlements.
    private func entitlements(of executable: URL) throws -> Object {
        func unreadable(_ reason: String) -> WorkerFailure {
            WorkerFailure(
                "invalid_request",
                "host.preparation.error.permissionsUnreadable",
                diagnostic: "Could not read the permissions of \(executable.lastPathComponent): \(reason). No game files were changed."
            )
        }
        let result = try Self.run("/usr/bin/codesign", ["-d", "--entitlements", ":-", executable.path], allowed: [0, 1])
        guard result.status == 0 else { throw unreadable(result.reason) }
        let combined = result.stdout + result.stderr
        let startMarker = Data("<?xml".utf8)
        let endMarker = Data("</plist>".utf8)
        guard let startRange = combined.range(of: startMarker),
              let endRange = combined.range(of: endMarker, options: [], in: startRange.lowerBound..<combined.endIndex)
        else {
            // codesign read the signature and had no entitlements to print.
            guard result.stdout.isEmpty else { throw unreadable("codesign printed no property list") }
            return [:]
        }
        let xml = combined[startRange.lowerBound..<endRange.upperBound]
        guard let plist = try? PropertyListSerialization.propertyList(from: xml, format: nil) as? Object else {
            throw unreadable("the property list is invalid")
        }
        return plist
    }

    private func stage(
        _ backup: inout Backup, replacing previousPreparedSHA256: String?
    ) throws -> (file: URL, sha256: String) {
        let root = backup.root
        let original = root.appendingPathComponent(executableName)
        var permissions = try entitlements(of: original)
        let originalPlist = try PropertyListSerialization.data(fromPropertyList: permissions, format: .xml, options: 0)
        try originalPlist.write(to: root.appendingPathComponent("original-entitlements.plist"))

        permissions[Self.debugEntitlement] = true
        permissions[Self.libraryEntitlement] = true
        for group in extraEntitlements where !group.contains(where: { permissions[$0] as? Bool == true }) {
            if let name = group.first { permissions[name] = true }
        }
        let debugPlist = try PropertyListSerialization.data(fromPropertyList: permissions, format: .xml, options: 0)
        let entitlementPath = root.appendingPathComponent("debug-entitlements.plist")
        try debugPlist.write(to: entitlementPath)

        let staged = root.appendingPathComponent(executableName + ".debug")
        try? FileManager.default.removeItem(at: staged)
        try FileManager.default.copyItem(at: original, to: staged)
        try Self.run(
            "/usr/bin/codesign",
            [
                "--force", "--sign", "-",
                "--identifier", bundleIdentifier,
                "--options", "runtime",
                "--entitlements", entitlementPath.path,
                staged.path,
            ]
        )
        try Self.run("/usr/bin/codesign", ["--verify", "--strict", staged.path])
        guard isPrepared(try entitlements(of: staged)),
              let uuid = backup.record["uuid"] as? String, arm64UUID(of: staged) == uuid.uppercased()
        else {
            throw WorkerFailure(
                "invalid_request",
                "host.preparation.error.signingVerificationFailed",
                diagnostic: "Prepared signature validation failed. No game files were changed."
            )
        }
        let hash = try sha256(of: staged)
        backup.record.removeValue(forKey: "installedIdentity")
        backup.record["status"] = "staged"
        backup.record["prepared_sha256"] = hash
        backup.record["previous_prepared_sha256"] = previousPreparedSHA256
        try write(&backup)
        return (staged, hash)
    }

    // MARK: - Installation

    /// Replace the game executable with a file whose bytes are already known, and return the identity
    /// of the installed file. A restored original must have its UUID, any other file a valid signature.
    private func atomicInstall(
        _ source: URL,
        sha256 expectedSource: String,
        uuid: String? = nil,
        over expectedCurrent: String,
        identity expectedIdentity: String?,
        stopped: () throws -> Void
    ) throws -> String {
        let destination = install.executable
        guard let observedIdentity = fileIdentity(at: destination),
              expectedIdentity.map({ $0 == observedIdentity }) ?? true else {
            throw unverified("Installed file identity changed before staging; original backup retained.")
        }
        let verificationDir = try makeDirectory(prefix: "verification")
        defer { try? FileManager.default.removeItem(at: verificationDir) }

        let verified = verificationDir.appendingPathComponent(executableName)
        try FileManager.default.copyItem(at: source, to: verified)
        guard try sha256(of: verified) == expectedSource else {
            throw WorkerFailure(
                "invalid_request",
                "host.preparation.error.verificationFailed",
                diagnostic: "Verification copy validation failed. No game files were changed."
            )
        }
        if let uuid {
            guard arm64UUID(of: verified) == uuid else {
                throw WorkerFailure(
                    "invalid_request",
                    "host.preparation.error.restoreUUIDMismatch",
                    diagnostic: "Restore copy UUID mismatch. No game files were changed."
                )
            }
        } else {
            try Self.run("/usr/bin/codesign", ["--verify", "--strict", verified.path])
        }

        func stagingFailed(_ reason: String) -> WorkerFailure {
            WorkerFailure(
                "invalid_request",
                "host.preparation.error.stagedVerificationFailed",
                diagnostic: "\(reason). No game files were changed."
            )
        }
        let parentDir = destination.deletingLastPathComponent()
        var pattern = parentDir.appendingPathComponent(".trainer-XXXXXX").path.utf8CString
        let fd = pattern.withUnsafeMutableBufferPointer { mkstemp($0.baseAddress!) }
        guard fd >= 0 else {
            throw stagingFailed("Could not create a file beside the game executable (errno \(errno))")
        }
        close(fd)
        let stagedPath = String(decoding: pattern.dropLast().map(UInt8.init(bitPattern:)), as: UTF8.self)
        let staged = URL(fileURLWithPath: stagedPath)
        defer { try? FileManager.default.removeItem(at: staged) }

        try? FileManager.default.removeItem(at: staged)
        try FileManager.default.copyItem(at: verified, to: staged)
        guard try sha256(of: staged) == expectedSource else {
            throw stagingFailed("Staged file validation failed")
        }
        let handle = try FileHandle(forReadingFrom: staged)
        defer { try? handle.close() }
        try handle.synchronize()

        guard fileIdentity(fd: handle.fileDescriptor) != nil else {
            throw stagingFailed("Staged file has no identity")
        }
        try stopped()
        guard try sha256(of: destination) == expectedCurrent else {
            throw WorkerFailure(
                "invalid_request",
                "host.preparation.error.fileChanged",
                diagnostic: "The game file changed during the operation and was not overwritten."
            )
        }
        guard fileIdentity(at: destination) == observedIdentity else {
            throw unverified("Installed file identity changed during the operation; original backup retained.")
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
            throw unverified("Installed file could not be verified after replacement; original backup retained.")
        }
        return installed
    }

    private func unverified(_ diagnostic: String) -> WorkerFailure {
        WorkerFailure("operation_failed", "host.preparation.error.installationUnverified", diagnostic: diagnostic)
    }

    private func isSupportedOriginal(_ current: String) -> Bool {
        current == supportedOriginalSHA256 && arm64UUID(of: install.executable) == supportedUUID
    }

    /// A matching signature hash is not an installation identity: signing
    /// two originals can yield identical bytes. Record the exact file that
    /// our own atomic install published, never infer ownership from dates.
    private func fileIdentity(at url: URL) -> String? { RegularFileIdentity.at(url)?.persistedStamp }

    private func fileIdentity(fd: Int32) -> String? { RegularFileIdentity.of(fd)?.persistedStamp }

    private func installationProof(_ record: Object, current: String) -> String? {
        guard record["prepared_sha256"] as? String == current,
              let proof = record["installedIdentity"] as? String,
              let identity = fileIdentity(at: install.executable),
              // The first field is the device number, which changes when a drive is attached again.
              proof.drop(while: { $0 != ":" }) == identity.drop(while: { $0 != ":" }) else { return nil }
        return identity
    }

    // MARK: - Helpers

    private func sha256(of url: URL) throws -> String {
        SHA256.hash(data: try Data(contentsOf: url, options: .mappedIfSafe))
            .map { String(format: "%02x", $0) }
            .joined()
    }

    private func arm64UUID(of executable: URL) -> String? {
        SteamBundleInstall(bundle: executable, executable: executable, manifest: executable)
            .sliceUUID(cpu: CPU_TYPE_ARM64)?.uppercased()
    }

    private func makeDirectory(prefix: String) throws -> URL {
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

    @discardableResult
    static func run(_ program: String, _ arguments: [String], allowed: Set<Int32> = [0]) throws -> CommandResult {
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
        do { try task.run() } catch {
            throw WorkerFailure(
                "invalid_request",
                "host.preparation.error.commandLaunchFailed",
                diagnostic: "Could not launch \(program): \(BackendDiagnostic.detail(for: error))",
                arguments: [program, String(describing: error)]
            )
        }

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

        if exited.wait(timeout: .now() + commandTimeoutSeconds) != .success {
            if task.isRunning { task.terminate() }
            _ = exited.wait(timeout: .now() + 2)
            if task.isRunning { kill(task.processIdentifier, SIGKILL) }
            let budget = String(format: "%g", commandTimeoutSeconds)
            throw WorkerFailure(
                "invalid_request",
                "host.preparation.error.timeout",
                diagnostic: "\(program) timed out after \(budget)s",
                arguments: [program, budget]
            )
        }
        readers.wait()

        let result = CommandResult(status: task.terminationStatus, stdout: stdout, stderr: stderr)
        guard task.terminationReason == .exit, allowed.contains(result.status) else {
            throw WorkerFailure(
                "invalid_request",
                "host.preparation.error.commandFailed",
                diagnostic: "\(program) failed (status \(result.status)): \(result.reason)",
                arguments: [program, String(result.status), result.reason]
            )
        }
        return result
    }
}

private extension DebugSignaturePreparation.CommandResult {
    /// The end of what a failed command printed, or its status.
    var reason: String {
        let text = String(decoding: (stderr.isEmpty ? stdout : stderr).suffix(3000), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? "exit \(status)" : text
    }
}
#endif
