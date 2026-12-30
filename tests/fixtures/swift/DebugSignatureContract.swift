#if canImport(Darwin) && arch(arm64)
import CryptoKit
import Foundation
import MachO

/// Real codesign and file identity against a disposable ARM64 executable;
/// no game-specific launch/Steam/Unity setup is part of these shared rules.
func checkDebugSignatureContract(_ root: URL) throws {
    let fm = FileManager.default
    let bundle = root.appendingPathComponent("Fixture.app")
    let target = bundle.appendingPathComponent("Contents/MacOS/fixture")
    let storage = root.appendingPathComponent("storage")
    let backups = storage.appendingPathComponent("backups")
    let identifier = "com.example.mgt-signature-contract"
    try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
    try fm.copyItem(at: URL(fileURLWithPath: CommandLine.arguments[0]), to: target)
    func hash(_ bytes: Data) -> String { SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined() }
    func sign(_ id: String) throws {
        _ = try DebugSignaturePreparation.run("/usr/bin/codesign", ["--force", "--sign", "-", "--identifier", id, "--options", "runtime", target.path])
    }
    try sign(identifier + ".stock")
    let original = try Data(contentsOf: target)
    let install = SteamBundleInstall(bundle: bundle, executable: target, manifest: root.appendingPathComponent("steam.acf"))
    guard let uuid = install.sliceUUID(cpu: CPU_TYPE_ARM64) else { preconditionFailure("missing real ARM64 executable UUID") }
    let preparation = DebugSignaturePreparation(install: install, directory: storage, bundleIdentifier: identifier,
        executableName: target.lastPathComponent, supportedUUID: uuid, supportedOriginalSHA256: hash(original))
    func verify(_ condition: Bool, _ label: String) { precondition(condition, label) }
    func record(_ url: URL) -> URL { url.appendingPathComponent("manifest.json") }
    func write(_ fields: [String: Any], _ url: URL) throws {
        try JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys]).write(to: url)
    }
    func load(_ url: URL) throws -> [String: Any] { try BackendFiles.json(Data(contentsOf: url)) }
    func exact(_ url: URL, _ data: Data) throws { verify(try Data(contentsOf: url) == data, "changed \(url.lastPathComponent)") }
    struct FileSnapshot: Equatable { let bytes: Data; let modified: Date }
    func tree(_ dir: URL) throws -> [String: FileSnapshot] {
        var result: [String: FileSnapshot] = [:]
        guard let entries = fm.enumerator(atPath: dir.path) else { preconditionFailure("signature backups missing") }
        for case let relative as String in entries {
            let url = dir.appendingPathComponent(relative)
            let attributes = try fm.attributesOfItem(atPath: url.path)
            if attributes[.type] as? FileAttributeType == .typeRegular {
                result[relative] = .init(bytes: try Data(contentsOf: url), modified: attributes[.modificationDate] as! Date)
            }
        }
        return result
    }
    func prepare(_ service: DebugSignaturePreparation? = nil) throws -> URL {
        let reply = try (service ?? preparation).prepare(stopped: {})
        return URL(fileURLWithPath: reply["backup"] as! String)
    }
    func restore() throws { _ = try preparation.restore(stopped: {}) }
    func refusal(_ reason: String, _ operation: () throws -> Void) throws {
        do { try operation(); preconditionFailure("unexpected signature acceptance") }
        catch let error as WorkerFailure { verify(error.presentation == "host.preparation.error." + reason, "\(error)") }
    }
    func rejectBoth(_ reason: String) throws {
        // The native hook for a Pack-specific additional mutation may not run
        // until shared preparation/restore has established authority.
        var changed = false
        try refusal(reason) {
            _ = try preparation.prepare(beforeChange: { _, _ in changed = true }, stopped: {})
        }
        try refusal(reason) {
            _ = try preparation.restore(restoreOther: { changed = true; return true }, stopped: {})
        }
        verify(!changed, "shared refusal ran the Pack's mutation hook")
    }
    func bothRefused(_ reason: String, bytes: Data) throws {
        let before = try tree(backups)
        try rejectBoth(reason)
        try exact(target, bytes)
        verify(try tree(backups) == before, "refusal rewrote signature backups")
    }
    let first = try prepare()
    let prepared = try Data(contentsOf: target)
    let firstRecord = record(first)
    let fields = try load(firstRecord)
    verify(prepared != original && preparation.inspect().state == .prepared, "real prepared signature")
    verify(try prepare() == first, "prepare is idempotent")
    let backupImage = first.appendingPathComponent(target.lastPathComponent)
    try exact(backupImage, original)
    try Data("damaged".utf8).write(to: backupImage)
    try bothRefused("backupCorrupt", bytes: prepared)
    try original.write(to: backupImage)

    // Unknown or ambiguous raw version tokens are never accepted as v1.
    let v1 = try JSONSerialization.data(withJSONObject: fields, options: .sortedKeys)
    let raw = String(decoding: v1, as: UTF8.self)
    verify(raw.components(separatedBy: "\"schemaVersion\":1").count == 2, "one exact version")
    let tokens = ["2", "1.0", "1.0000000000000001", "1e0", "true", "null", "0", "18446744073709551616",
                  "1,\"schemaVersion\":2", "2,\"schemaVersion\":1"]
    for bytes in tokens.map({ Data(raw.replacingOccurrences(of: "\"schemaVersion\":1", with: "\"schemaVersion\":" + $0).utf8) })
        + [Data("{malformed".utf8), Data("{\"schemaVersion\":2,\"futureOwner\":\"unknown\"}".utf8)] {
        try bytes.write(to: firstRecord)
        verify(preparation.inspect().state == .newer, "opaque backup projection")
        try bothRefused("newerRecord", bytes: prepared)
    }
    // Failure to read a matching record or its directory is not proof that
    // the record is absent. Preserve every byte and the stopped executable.
    try write(fields.merging(["schemaVersion": 2]) { _, new in new }, firstRecord)
    for (blocked, mode) in [(firstRecord, 0o000), (backups, 0o300)] {
        let before = try tree(backups)
        let previous = try fm.attributesOfItem(atPath: blocked.path)[.posixPermissions] as! NSNumber
        try fm.setAttributes([.posixPermissions: mode], ofItemAtPath: blocked.path)
        do {
            defer { try! fm.setAttributes([.posixPermissions: previous], ofItemAtPath: blocked.path) }
            try rejectBoth("newerRecord")
        }
        try exact(target, prepared)
        verify(try tree(backups) == before, "unreadable backup was changed")
    }
    // An independently authored readable record must not obtain mutation
    // authority by matching the installed identity if its backup is damaged
    // and another opaque record could own the actual installation.
    let damaged = backups.appendingPathComponent("signature-99999999-damaged")
    try fm.createDirectory(at: damaged, withIntermediateDirectories: false)
    try write(fields, record(damaged))
    try Data("not the original".utf8).write(to: damaged.appendingPathComponent(target.lastPathComponent))
    let unreadable = preparation.inspect()
    verify(unreadable.state == .newer && unreadable.opaqueRecords, "corrupt matching record beside opaque record")
    try bothRefused("newerRecord", bytes: prepared)
    try fm.removeItem(at: damaged)
    var legacy = fields
    legacy.removeValue(forKey: "schemaVersion")
    legacy.removeValue(forKey: "installedIdentity")
    try write(legacy, firstRecord)
    let interrupted = backups.appendingPathComponent("signature-incomplete")
    try fm.createDirectory(at: interrupted, withIntermediateDirectories: false)
    try original.write(to: interrupted.appendingPathComponent(target.lastPathComponent))
    let dangling = record(interrupted)
    try fm.createSymbolicLink(atPath: dangling.path, withDestinationPath: "absent")
    // A dangling manifest is not equivalent to never having written one.
    try refusal("newerRecord", restore)
    try fm.removeItem(at: dangling)
    try restore()
    try exact(target, original)
    verify(try (load(firstRecord)["schemaVersion"] as? Int) == 1, "legacy record migrated by actual restore")
    try fm.removeItem(at: interrupted)

    let restored = try Data(contentsOf: firstRecord)
    try write(fields.merging(["schemaVersion": 2]) { _, new in new }, firstRecord)
    let opaque = try tree(first)
    try refusal("newerRecord", restore)
    let falseOriginal = backups.appendingPathComponent("signature-false-original")
    try fm.createDirectory(at: falseOriginal, withIntermediateDirectories: false)
    try write(fields.merging(["prepared_sha256": hash(original)]) { _, new in new }, record(falseOriginal))
    try Data("not the original".utf8).write(to: falseOriginal.appendingPathComponent(target.lastPathComponent))
    try bothRefused("newerRecord", bytes: original)
    try fm.removeItem(at: falseOriginal)
    let second = try prepare()
    var rebound = try load(record(second))
    let stamp = (rebound["installedIdentity"] as! String).split(separator: ":", maxSplits: 1)
    rebound["installedIdentity"] = "\(Int(stamp[0])! + 1):\(stamp[1])"
    try write(rebound, record(second))
    try fm.createDirectory(at: falseOriginal, withIntermediateDirectories: false)
    try write(legacy.merging(["schemaVersion": 1, "original_sha256": hash(prepared)]) { _, new in new }, record(falseOriginal))
    try Data("not the original".utf8).write(to: falseOriginal.appendingPathComponent(target.lastPathComponent))
    let falseBytes = try tree(falseOriginal)
    try restore()
    try exact(target, original)
    verify(try tree(first) == opaque && tree(falseOriginal) == falseBytes, "true installation wins without touching other records")
    try fm.removeItem(at: falseOriginal)
    try fm.removeItem(at: second)
    let replaced = try prepare()
    let copy = root.appendingPathComponent("same-image")
    try fm.copyItem(at: target, to: copy)
    try fm.removeItem(at: target)
    try fm.moveItem(at: copy, to: target)
    try bothRefused("newerRecord", bytes: prepared)
    try fm.removeItem(at: replaced)
    try original.write(to: target)
    try restored.write(to: firstRecord)

    // Two different original signatures can become byte-identical prepared
    // images. A future record owns the newer inode regardless of timestamps.
    try sign(identifier + ".resigned")
    let resigned = try Data(contentsOf: target)
    verify(resigned != original, "different stock signature")
    let laterService = DebugSignaturePreparation(install: install, directory: storage, bundleIdentifier: identifier,
        executableName: target.lastPathComponent, supportedUUID: uuid, supportedOriginalSHA256: hash(resigned))
    var later = try prepare(laterService)
    try exact(target, prepared)
    try write(try load(record(later)).merging(["schemaVersion": 2]) { _, new in new }, record(later))
    try bothRefused("newerRecord", bytes: prepared)
    try fm.createDirectory(at: falseOriginal, withIntermediateDirectories: false)
    try write(legacy.merging(["schemaVersion": 1, "original_sha256": hash(prepared)]) { _, new in new }, record(falseOriginal))
    try Data("not the original".utf8).write(to: falseOriginal.appendingPathComponent(target.lastPathComponent))
    try bothRefused("newerRecord", bytes: prepared)
    try fm.removeItem(at: falseOriginal)
    let past = Date(timeIntervalSince1970: 946684800), now = Date().addingTimeInterval(60)
    let sameSecond = String(first.lastPathComponent.prefix(26)) + "abcdef"
    for (name, changed) in [("signature-99991231-235959-abcdef", past), (sameSecond, past),
                            ("signature-20000101-000000-abcdef", now), ("signature-other", past),
                            ("signature-20000101-000000-abcdef", past)] {
        let other = later.deletingLastPathComponent().appendingPathComponent(name)
        try fm.moveItem(at: later, to: other)
        later = other
        try fm.setAttributes([.modificationDate: changed], ofItemAtPath: record(later).path)
        try refusal("newerRecord", restore)
        try exact(target, prepared)
    }
    try fm.removeItem(at: record(later))
    try bothRefused("newerRecord", bytes: prepared)
    try fm.removeItem(at: later)
    try restore()
    try exact(target, original)
}
#endif
