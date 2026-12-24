import Darwin
import Foundation
import MachO

/// Build-agnostic, recoverable Hades II executable preparation, restoration,
/// and Steam launch (#1500). Preserves the exact backup layout and manifest
/// schema used by `preparation.py` for seamless between-session rollback.
struct Hades2Preparation {
    typealias Object = [String: Any]
    typealias Launcher = (URL) throws -> Void

    struct CommandResult {
        let status: Int32
        let stdout: Data
        let stderr: Data
    }

    private let dataDirectory: URL
    private let source: Hades2InstallSource
    private let bundleIdentifier: String
    private let executableName: String
    private let steamAppID: String?
    private let supportedUUID: String
    private let supportedOriginalSHA256: String
    private let launcher: Launcher

    private static let newerRecord = WorkerFailure(
        "newer_format",
        "hades2.error.newerBackupRecord",
        diagnostic: "A signature backup record uses a newer or unreadable format. No files were changed."
    )
    private static let commandTimeoutSeconds: TimeInterval = 30
    private static let launchTimeoutSeconds: TimeInterval = 10

    init(
        dataDirectory: URL,
        home: URL,
        manifest: Object,
        launcher: @escaping Launcher = Hades2Preparation.defaultLaunch
    ) throws {
        self.dataDirectory = dataDirectory
        source = try Hades2InstallSource(home: home, manifest: manifest)
        guard let target = manifest["targetApplication"] as? Object,
              let name = target["processName"] as? String, !name.isEmpty,
              let identifier = target["bundleIdentifier"] as? String, !identifier.isEmpty,
              let build = manifest["supportedBuild"] as? Object,
              let uuid = build["uuid"] as? String, !uuid.isEmpty,
              let originalSHA = build["originalExecutableSHA256"] as? String, !originalSHA.isEmpty
        else { throw BackendTargetError.invalidManifest }
        executableName = name
        bundleIdentifier = identifier
        supportedUUID = uuid.uppercased()
        supportedOriginalSHA256 = originalSHA.lowercased()
        let rawAppID = (manifest["steamAppId"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        steamAppID = (rawAppID?.isEmpty == false && rawAppID!.allSatisfy(\.isNumber)) ? rawAppID : nil
        self.launcher = launcher
    }

    var steamLaunchURL: URL? {
        guard let steamAppID else { return nil }
        return URL(string: "steam://run/\(steamAppID)")
    }

    func launch() throws {
        guard let url = steamLaunchURL else {
            throw WorkerFailure(
                "invalid_request",
                "hades2.error.steamLaunchUnavailable",
                diagnostic: "Hades II module manifest is missing a valid steamAppId."
            )
        }
        try launcher(url)
    }

    static func defaultLaunch(_ url: URL) throws {
        try WorkerSteamLaunch.open(url, timeout: launchTimeoutSeconds) { error in
            WorkerFailure(
                "invalid_request",
                "hades2.error.commandLaunchFailed",
                diagnostic: "Could not launch /usr/bin/open: \(BackendDiagnostic.detail(for: error))",
                arguments: ["/usr/bin/open", String(describing: error)]
            )
        }
    }

    func prepare(presence: Hades2Presence, scan: Hades2DetachedScan) throws -> Object {
        let backupParent = dataDirectory.appendingPathComponent("backups", isDirectory: true)
        try requireStopped(presence)
        let install = source.resolve()
        let evidence = try scan.inspect(install)
        let current = try sha256(of: install.executable)

        let records = records(in: backupParent, game: install.bundle)
        guard records.scannable else { throw Self.newerRecord }
        let matching = records.readable.filter { preparedHashes(in: $0.1).contains(current) }
        let proven = matching.filter { installationProof($0.1, current: current, executable: install.executable) != nil }
        guard proven.count <= 1, !records.opaque || matching.isEmpty || proven.count == 1 else { throw Self.newerRecord }
        for (root, var record) in proven.isEmpty ? matching : proven {
            let requiredIdentity = records.opaque
                ? installationProof(record, current: current, executable: install.executable) : nil
            if records.opaque, requiredIdentity == nil { throw Self.newerRecord }
            let original = try verifyBackup(root: root, record: record)
            let existing = try entitlements(of: install.executable)
            guard existing["com.apple.security.get-task-allow"] as? Bool == true else {
                throw WorkerFailure(
                    "invalid_request",
                    "hades2.error.missingDebugPermission",
                    diagnostic: "Prepared file failed its entitlement check."
                )
            }
            if existing["com.apple.security.cs.disable-library-validation"] as? Bool == true {
                if let requiredIdentity, fileIdentity(at: install.executable) != requiredIdentity {
                    throw WorkerFailure("operation_failed", "hades2.error.installationUnverified")
                }
                if record.removeValue(forKey: "previous_prepared_sha256") != nil || record["status"] as? String != "prepared" {
                    record["status"] = "prepared"
                    try writeRecord(&record, to: root.appendingPathComponent("manifest.json"))
                }
                return [
                    "prepared": true,
                    "already_prepared": true,
                    "backup": root.path,
                    "manifest": record,
                ]
            }

            let staged = try stagePrepared(
                root: root,
                record: &record,
                original: original,
                previousPreparedSHA256: current
            )
            let installed = try atomicInstall(
                source: staged,
                destination: install.executable,
                expectedCurrent: current,
                expectedIdentity: requiredIdentity,
                backupParent: backupParent,
                presence: presence
            )
            record["installedIdentity"] = installed
            record.removeValue(forKey: "previous_prepared_sha256")
            record["status"] = "prepared"
            try writeRecord(&record, to: root.appendingPathComponent("manifest.json"))
            return [
                "prepared": true,
                "already_prepared": false,
                "upgraded": true,
                "backup": root.path,
                "manifest": record,
            ]
        }

        // Only the supported original is known to be untouched. The newer
        // record may describe any other file, which is then not an original.
        if records.opaque {
            guard current == supportedOriginalSHA256,
                  (try? arm64UUID(of: install.executable)) == supportedUUID else { throw Self.newerRecord }
        }

        if try entitlements(of: install.executable)["com.apple.security.get-task-allow"] as? Bool == true {
            throw WorkerFailure(
                "invalid_request",
                "hades2.error.noMatchingBackup",
                diagnostic: "The executable is already modified and has no matching original backup. No files were overwritten."
            )
        }

        let bundleSignature = try runCommand(
            "/usr/bin/codesign", ["--verify", "--strict", install.bundle.path], allowed: [0, 1]
        )
        let root = try makeBackupDirectory(parent: backupParent, prefix: "signature")
        let original = root.appendingPathComponent(executableName)
        try FileManager.default.copyItem(at: install.executable, to: original)

        var record = compatibilityRecord(install: install, evidence: evidence)
        record["original_sha256"] = current
        record["status"] = "backed_up"
        _ = try verifyBackup(root: root, record: record)

        let baseline = try runCommand(
            "/usr/bin/codesign", ["--verify", "--strict", original.path], allowed: [0, 1]
        )
        record["original_signature_baseline"] = [
            "bundle_returncode": Int(bundleSignature.status),
            "bundle_stderr": String(decoding: bundleSignature.stderr, as: UTF8.self),
            "returncode": Int(baseline.status),
            "strict_valid": baseline.status == 0,
            "stdout": String(decoding: baseline.stdout, as: UTF8.self),
            "stderr": String(decoding: baseline.stderr, as: UTF8.self),
            "scope": "Signature verification is diagnostic; exact executable SHA-256 and UUID are retained for restore",
        ] as Object

        let details = try runCommand("/usr/bin/codesign", ["-dvvv", install.executable.path])
        try (details.stdout + details.stderr).write(to: root.appendingPathComponent("original-signature.txt"))
        try writeRecord(&record, to: root.appendingPathComponent("manifest.json"))

        let staged = try stagePrepared(root: root, record: &record, original: original)
        let installed = try atomicInstall(
            source: staged,
            destination: install.executable,
            expectedCurrent: current,
            backupParent: backupParent,
            presence: presence
        )
        record["installedIdentity"] = installed
        record["status"] = "prepared"
        try writeRecord(&record, to: root.appendingPathComponent("manifest.json"))
        return [
            "prepared": true,
            "already_prepared": false,
            "backup": root.path,
            "manifest": record,
        ]
    }

    func restore(presence: Hades2Presence, scan: Hades2DetachedScan) throws -> Object {
        let backupParent = dataDirectory.appendingPathComponent("backups", isDirectory: true)
        try requireStopped(presence)
        let install = source.resolve()
        _ = try scan.inspect(install)
        let current = try sha256(of: install.executable)

        let records = records(in: backupParent, game: install.bundle)
        guard records.scannable else { throw Self.newerRecord }
        let matching = records.readable.filter { preparedHashes(in: $0.1).contains(current) }
        let proven = matching.filter { installationProof($0.1, current: current, executable: install.executable) != nil }
        guard proven.count <= 1 else { throw Self.newerRecord }
        if records.opaque, proven.isEmpty {
            // A corrupt readable record can falsely label a prepared file as
            // its original. Verify the actual backup before reporting an
            // already-restored result, and prefer real installation proof.
            guard let (root, record) = records.readable.first(where: { $0.1["original_sha256"] as? String == current }),
                  (try? verifyBackup(root: root, record: record)) != nil else { throw Self.newerRecord }
            return ["restored": true, "already_restored": true]
        }
        for (root, var record) in proven.isEmpty ? records.readable : proven {
            if record["original_sha256"] as? String == current {
                if records.opaque, (try? verifyBackup(root: root, record: record)) == nil { throw Self.newerRecord }
                return ["restored": true, "already_restored": true]
            }
            guard preparedHashes(in: record).contains(current) else { continue }
            let requiredIdentity = records.opaque
                ? installationProof(record, current: current, executable: install.executable) : nil
            if records.opaque, requiredIdentity == nil { throw Self.newerRecord }
            let original = try verifyBackup(root: root, record: record)
            _ = try atomicInstall(
                source: original,
                destination: install.executable,
                expectedCurrent: current,
                expectedIdentity: requiredIdentity,
                originalSHA256: record["original_sha256"] as? String,
                originalUUID: record["uuid"] as? String,
                backupParent: backupParent,
                presence: presence
            )
            record.removeValue(forKey: "installedIdentity")
            record.removeValue(forKey: "previous_prepared_sha256")
            record["status"] = "restored"
            try writeRecord(&record, to: root.appendingPathComponent("manifest.json"))
            return [
                "restored": true,
                "already_restored": false,
                "backup": root.path,
            ]
        }

        if records.opaque { throw Self.newerRecord }
        throw WorkerFailure(
            "invalid_request",
            "hades2.error.noOriginalBackup",
            diagnostic: "No original backup matches the current file. No files were overwritten."
        )
    }

    // MARK: - Helpers

    private func requireStopped(_ presence: Hades2Presence) throws {
        if try presence.observedApplication() != nil {
            let name = WorkerConfiguration.displayName
            throw WorkerFailure(
                "invalid_request",
                "hades2.error.prepareWhileRunning",
                diagnostic: "Quit \(name) before this operation.",
                arguments: [name]
            )
        }
    }

    private func compatibilityRecord(install: SteamBundleInstall, evidence: Hades2DetachedScan.BuildEvidence) -> Object {
        let warningKey = "hades2.error.unverifiedBuildWarning"
        let warningArgs = [evidence.version, evidence.build ?? "None", evidence.uuid]
        let warnings: [String] = evidence.verified ? [] : [warningKey]
        let warningArguments: [String: [String]] = evidence.verified ? [:] : [warningKey: warningArgs]
        return [
            "schemaVersion": 1,
            "version": evidence.rawVersion ?? NSNull(),
            "steam_build": evidence.build as Any? ?? NSNull(),
            "uuid": evidence.uuid,
            "game": install.bundle.path,
            "compatible": evidence.verified,
            "warnings": warnings,
            "warningArguments": warningArguments,
        ]
    }

    private func sha256(of url: URL) throws -> String {
        saveHash(try Data(contentsOf: url, options: .mappedIfSafe))
    }

    private func arm64UUID(of executable: URL) throws -> String {
        let probe = SteamBundleInstall(bundle: executable, executable: executable, manifest: executable)
        guard let uuid = probe.sliceUUID(cpu: CPU_TYPE_ARM64) else {
            throw WorkerFailure(
                "invalid_request",
                "hades2.error.uuidLookupFailed",
                diagnostic: "No Mach-O UUID matched the arm64 architecture.",
                arguments: [" (arm64)"]
            )
        }
        return uuid.uppercased()
    }

    private func entitlements(of executable: URL) throws -> Object {
        let result = try runCommand("/usr/bin/codesign", ["-d", "--entitlements", ":-", executable.path])
        let combined = result.stdout + result.stderr
        let startMarker = Data("<?xml".utf8)
        let endMarker = Data("</plist>".utf8)
        guard let startRange = combined.range(of: startMarker),
              let endRange = combined.range(of: endMarker, options: [], in: startRange.lowerBound..<combined.endIndex)
        else {
            throw WorkerFailure(
                "invalid_request",
                "hades2.error.permissionsUnreadable",
                diagnostic: "Could not read the original permissions. No game files were changed."
            )
        }
        let xml = combined[startRange.lowerBound..<endRange.upperBound]
        guard let plist = try? PropertyListSerialization.propertyList(from: xml, format: nil) as? Object else {
            throw WorkerFailure(
                "invalid_request",
                "hades2.error.permissionsUnreadable",
                diagnostic: "Could not read the original permissions. No game files were changed."
            )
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
    private func records(in backupParent: URL, game: URL) -> (readable: [(URL, Object)], opaque: Bool, scannable: Bool) {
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
            guard path == game.path else { continue }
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
            if let value = record[key] as? String, !value.isEmpty {
                result.insert(value)
            }
        }
        return result
    }

    private func verifyBackup(root: URL, record: Object) throws -> URL {
        let original = root.appendingPathComponent(executableName)
        guard let expectedSHA = record["original_sha256"] as? String,
              let actualSHA = try? sha256(of: original),
              actualSHA == expectedSHA
        else {
            throw WorkerFailure(
                "invalid_request",
                "hades2.error.backupCorrupt",
                diagnostic: "The original backup is damaged or does not match the record. No game files were overwritten."
            )
        }
        guard let expectedUUID = record["uuid"] as? String,
              let actualUUID = try? arm64UUID(of: original),
              actualUUID == expectedUUID.uppercased()
        else {
            throw WorkerFailure(
                "invalid_request",
                "hades2.error.backupUUIDMismatch",
                diagnostic: "Backup UUID mismatch."
            )
        }
        return original
    }

    private func stagePrepared(
        root: URL,
        record: inout Object,
        original: URL,
        previousPreparedSHA256: String? = nil
    ) throws -> URL {
        var permissions = try entitlements(of: original)
        let originalPlist = try PropertyListSerialization.data(fromPropertyList: permissions, format: .xml, options: 0)
        try originalPlist.write(to: root.appendingPathComponent("original-entitlements.plist"))

        permissions["com.apple.security.get-task-allow"] = true
        permissions["com.apple.security.cs.disable-library-validation"] = true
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
        let verifiedEntitlements = try entitlements(of: staged)
        let expectedUUID = (record["uuid"] as? String)?.uppercased()
        if try arm64UUID(of: staged) != expectedUUID
            || verifiedEntitlements["com.apple.security.get-task-allow"] as? Bool != true
            || verifiedEntitlements["com.apple.security.cs.disable-library-validation"] as? Bool != true
        {
            throw WorkerFailure(
                "invalid_request",
                "hades2.error.signingVerificationFailed",
                diagnostic: "Prepared signature validation failed. No game files were changed."
            )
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
        backupParent: URL,
        presence: Hades2Presence
    ) throws -> String {
        try FileManager.default.createDirectory(at: backupParent, withIntermediateDirectories: true)
        let expectedSource = try sha256(of: source)
        let verificationDir = try makeBackupDirectory(parent: backupParent, prefix: "verification")
        defer { try? FileManager.default.removeItem(at: verificationDir) }

        let verified = verificationDir.appendingPathComponent(executableName)
        try FileManager.default.copyItem(at: source, to: verified)
        guard try sha256(of: verified) == expectedSource else {
            throw WorkerFailure(
                "invalid_request",
                "hades2.error.verificationFailed",
                diagnostic: "Verification copy validation failed. No game files were changed."
            )
        }
        if let originalSHA256, expectedSource == originalSHA256 {
            if try arm64UUID(of: verified) != originalUUID?.uppercased() {
                throw WorkerFailure(
                    "invalid_request",
                    "hades2.error.restoreUUIDMismatch",
                    diagnostic: "Restore copy UUID mismatch. No game files were changed."
                )
            }
        } else if expectedSource == supportedOriginalSHA256 {
            if try arm64UUID(of: verified) != supportedUUID {
                throw WorkerFailure(
                    "invalid_request",
                    "hades2.error.restoreUUIDMismatch",
                    diagnostic: "Restore copy UUID mismatch. No game files were changed."
                )
            }
        } else {
            _ = try runCommand("/usr/bin/codesign", ["--verify", "--strict", verified.path])
        }

        let parentDir = destination.deletingLastPathComponent()
        var pattern = parentDir.appendingPathComponent(".trainer-XXXXXX").path.utf8CString
        let fd = pattern.withUnsafeMutableBufferPointer { mkstemp($0.baseAddress!) }
        guard fd >= 0 else {
            throw WorkerFailure("operation_failed", "hades2.error.stagedVerificationFailed", diagnostic: "mkstemp failed")
        }
        close(fd)
        let stagedPath = String(decoding: pattern.dropLast().map(UInt8.init(bitPattern:)), as: UTF8.self)
        let staged = URL(fileURLWithPath: stagedPath)
        defer { try? FileManager.default.removeItem(at: staged) }

        try? FileManager.default.removeItem(at: staged)
        try FileManager.default.copyItem(at: verified, to: staged)
        guard try sha256(of: staged) == expectedSource else {
            throw WorkerFailure(
                "invalid_request",
                "hades2.error.stagedVerificationFailed",
                diagnostic: "Staged file validation failed. No game files were changed."
            )
        }
        let handle = try FileHandle(forReadingFrom: staged)
        defer { try? handle.close() }
        try handle.synchronize()

        guard fileIdentity(fd: handle.fileDescriptor) != nil else {
            throw WorkerFailure("invalid_request", "hades2.error.stagedVerificationFailed")
        }
        try requireStopped(presence)
        guard try sha256(of: destination) == expectedCurrent else {
            throw WorkerFailure(
                "invalid_request",
                "hades2.error.fileChangedDuringOperation",
                diagnostic: "The game file changed during the operation and was not overwritten."
            )
        }
        if let expectedIdentity, fileIdentity(at: destination) != expectedIdentity {
            throw WorkerFailure("operation_failed", "hades2.error.installationUnverified",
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
            throw WorkerFailure("operation_failed", "hades2.error.installationUnverified",
                                diagnostic: "Installed file could not be verified after replacement; original backup retained.")
        }
        return installed
    }

    private func makeBackupDirectory(parent: URL, prefix: String) throws -> URL {
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let template = prefix == "verification"
            ? "verification-XXXXXX"
            : "\(prefix)-\(formatter.string(from: Date()))-XXXXXX"
        var buffer = parent.appendingPathComponent(template).path.utf8CString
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
        do { try task.run() } catch {
            throw WorkerFailure(
                "invalid_request",
                "hades2.error.commandLaunchFailed",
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

        if exited.wait(timeout: .now() + Self.commandTimeoutSeconds) != .success {
            if task.isRunning { task.terminate() }
            _ = exited.wait(timeout: .now() + 2)
            if task.isRunning { kill(task.processIdentifier, SIGKILL) }
            let budget = String(format: "%g", Self.commandTimeoutSeconds)
            throw WorkerFailure(
                "invalid_request",
                "hades2.error.timeout",
                diagnostic: "\(program) timed out after \(budget)s",
                arguments: [program, budget]
            )
        }
        readers.wait()

        let status = task.terminationStatus
        guard task.terminationReason == .exit, allowed.contains(status) else {
            let combined = stderr.isEmpty ? stdout : stderr
            let text = String(decoding: combined.suffix(3000), as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let reason = text.isEmpty ? "exit \(status)" : text
            throw WorkerFailure(
                "invalid_request",
                "hades2.error.commandFailed",
                diagnostic: "\(program) failed (status \(status)): \(reason)",
                arguments: [program, String(status), reason]
            )
        }
        return CommandResult(status: status, stdout: stdout, stderr: stderr)
    }
}
