import Foundation
#if canImport(MachO)
import MachO
#if arch(arm64)
import CryptoKit
#endif
#endif

enum WorkerConfiguration {
    static let identity = BackendProtocolExpectation(gameID: "sample", hostProtocolVersion: 1, moduleProtocolVersion: 1)
    static let backendVersion = "fixture"
    static let gameJSON = "{}"
    static let displayName = "Sample Game"
}

/// The processes and the opener are the fixture's. Nothing here starts a game.
private final class SampleWorker: WorkerAdapter {
    static let program = "/Games/Sample Game/sample"
    var processes: [pid_t] = []
    var identified = true
    var opened: [String] = []
    var probe: BackendTargetProbe!

    init(dataDirectory: URL) throws {
        probe = try BackendTargetProbe(
            targetApplication: ["processName": "sample", "executablePathSuffix": "Sample Game/sample"],
            candidates: { [unowned self] in self.processes.map { .init(pid: $0, command: "sample") } },
            path: { _ in Self.program },
            identify: { [unowned self] in ProcessLifetime(pid: $0, identity: self.identified ? "started" : nil) })
    }

    func response(_ request: WorkerInvocation) throws -> any WorkerResponse {
        switch request.command {
        case "launch", "launch_without_app":
            let manifest = request.command == "launch" ? ["steamAppId": "42"] : [:]
            try WorkerSteamLaunch(manifest: manifest, probe: probe) { self.opened.append($0.absoluteString) }.open()
        case "locate":
            let found = try probe.locate { _ in if !self.identified { throw BackendTargetError.identityUnavailable } }
            return WorkerReply(["pid": Int(found?.lifetime.pid ?? 0)]).wireResponse
        default: fatalError(request.command)
        }
        return WorkerReply(["opened": opened]).wireResponse
    }

    func close() {}
}

private func check(_ condition: Bool, _ detail: @autoclosure () -> String, line: Int = #line) {
    guard condition else { fatalError("line \(line): \(detail())") }
}

private func checkLaunchAndTarget() throws {
    let worker = try SampleWorker(dataDirectory: URL(fileURLWithPath: "/"))
    let router = try WorkerRouter(adapter: worker)
    var id = 0
    func reply(_ command: String) throws -> [String: Any] {
        id += 1
        let data = try router.route(BackendInboundRequest(fields: ["id": .string(String(id)), "command": .string(command)]))
        return try JSONSerialization.jsonObject(with: data) as! [String: Any]
    }
    func refuses(_ command: String, _ code: String, _ presentation: String, line: Int = #line) throws {
        let answer = try reply(command)
        let error = answer["error"] as? [String: Any]
        check(error?["code"] as? String == code && error?["presentation"] as? String == "host.backend.error." + presentation,
              "\(answer)", line: line)
        if presentation != "operationFailed" {
            check(error?["arguments"] as? [String] == ["Sample Game"], "\(answer)", line: line)
        }
    }

    let opened = try reply("launch")
    check((opened["result"] as? [String: Any])?["opened"] as? [String] == ["steam://run/42"], "\(opened)")
    try refuses("launch_without_app", "operation_failed", "operationFailed")
    worker.processes = [7]
    try refuses("launch", "game_running", "gameRunning")
    let one = try reply("locate")
    check((one["result"] as? [String: Any])?["pid"] as? Int == 7, "\(one)")
    worker.processes = [7, 8]
    try refuses("launch", "game_running", "gameRunning")
    try refuses("locate", "ambiguous_target", "multipleGameProcesses")
    worker.processes = [7]
    worker.identified = false
    try refuses("locate", "target_unidentified", "gameProcessUnidentified")
    check(worker.opened == ["steam://run/42"], "a refused launch opened Steam: \(worker.opened)")
}

private func checkTargetIdentity() {
    let owner = ProcessLifetime(pid: 7, identity: "first")
    let target = BackendTarget(lifetime: owner, executable: TrainerTargetExecutable(SampleWorker.program))
    var current = owner
    let identify: (pid_t) -> ProcessLifetime? = { _ in current }
    check(target.currentLifetime(identify: identify, path: { _ in SampleWorker.program }) == owner, "same owner")
    check(target.currentLifetime(identify: identify, path: { _ in "/other/sample" }) == nil, "changed path")
    check(target.currentLifetime(identify: identify, path: { _ in
        current = ProcessLifetime(pid: 7, identity: "second")
        return SampleWorker.program
    }) == nil, "owner changed during path observation")
    check(target.currentLifetime(identify: identify, path: { _ in SampleWorker.program }) == nil, "recycled pid")
}

#if canImport(MachO)
private func checkExecutableProof(_ directory: URL) throws {
    let files = FileManager.default
    try files.createDirectory(at: directory, withIntermediateDirectories: true)
    let image = URL(fileURLWithPath: CommandLine.arguments[0])
    let selected = directory.appendingPathComponent("selected"), other = directory.appendingPathComponent("other")
    let alias = directory.appendingPathComponent("alias")
    try files.copyItem(at: image, to: selected)
    try files.copyItem(at: image, to: other)
    try files.createSymbolicLink(at: alias, withDestinationURL: selected)
    #if arch(arm64)
    let cpu = CPU_TYPE_ARM64
    #else
    let cpu = CPU_TYPE_X86_64
    #endif
    guard let original = ExecutableUUIDProof.read(alias, cpu: cpu),
          let copy = ExecutableUUIDProof.read(other, cpu: cpu) else { fatalError("fixture UUID unreadable") }
    check(original != copy && original.uuid == copy.uuid, "equal bytes are not proof of the same file")
    check(ExecutableUUIDProof.read(selected, cpu: cpu, reusing: original) == original, "unchanged canonical file")
    try files.removeItem(at: alias)
    try files.createSymbolicLink(at: alias, withDestinationURL: other)
    check(!original.isCurrent(at: alias), "symlink retarget")
    try files.removeItem(at: selected)
    try files.moveItem(at: other, to: selected)
    check(!original.isCurrent(at: selected), "same pathname, different inode")
    guard let replacement = ExecutableUUIDProof.read(selected, cpu: cpu, reusing: original) else { fatalError("replacement") }
    check(replacement != original && replacement.uuid == original.uuid, "replacement cannot inherit cached proof")
    let empty = directory.appendingPathComponent("empty")
    try Data().write(to: empty)
    check(ExecutableUUIDProof.read(empty, cpu: cpu) == nil, "empty is not an executable")
    check(ExecutableUUIDProof.read(directory, cpu: cpu) == nil, "directory is not an executable")
}
#endif

#if canImport(MachO) && arch(arm64)
/// A stopped fixture app is prepared through its real path, then rediscovered
/// through a Steam-library alias. A copied prepared file in a different
/// bundle must not inherit that backup.
private func checkSignatureBundleAlias(_ directory: URL) throws {
    let files = FileManager.default
    try files.createDirectory(at: directory, withIntermediateDirectories: true)
    let actual = directory.appendingPathComponent("Sample.app")
    let executable = actual.appendingPathComponent("Contents/MacOS/sample")
    try files.createDirectory(at: executable.deletingLastPathComponent(), withIntermediateDirectories: true)
    try files.copyItem(at: URL(fileURLWithPath: CommandLine.arguments[0]), to: executable)
    let info: [String: Any] = ["CFBundlePackageType": "APPL", "CFBundleExecutable": "sample",
                               "CFBundleIdentifier": "com.example.signature-fixture"]
    try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        .write(to: actual.appendingPathComponent("Contents/Info.plist"))
    func hash(_ file: URL) throws -> String {
        SHA256.hash(data: try Data(contentsOf: file)).map { String(format: "%02x", $0) }.joined()
    }
    let original = try hash(executable)
    guard let uuid = ExecutableUUIDProof.read(executable, cpu: CPU_TYPE_ARM64)?.uuid else {
        fatalError("signature fixture UUID unavailable")
    }
    let alias = directory.appendingPathComponent("Alias.app")
    let other = directory.appendingPathComponent("Other.app")
    func preparation(_ bundle: URL) -> DebugSignaturePreparation {
        DebugSignaturePreparation(install: SteamBundleInstall(bundle: bundle,
            executable: bundle.appendingPathComponent("Contents/MacOS/sample"), manifest: directory),
            directory: directory.appendingPathComponent("trainer"), bundleIdentifier: "com.example.signature-fixture",
            executableName: "sample", supportedUUID: uuid.uuidString, supportedOriginalSHA256: original)
    }
    try preparation(actual).prepare(stopped: {})
    let prepared = try hash(executable)
    check(prepared != original, "fixture actually prepared")
    try files.createSymbolicLink(at: alias, withDestinationURL: actual)
    check(preparation(alias).inspect().state == .prepared, "same physical install discovered through an alias")
    let pinned = preparation(alias)

    try files.copyItem(at: actual, to: other)
    try files.removeItem(at: alias)
    try files.createSymbolicLink(at: alias, withDestinationURL: other)
    check(preparation(alias).inspect().state == .conflict, "retargeted alias cannot inherit another bundle's backup")
    check(pinned.inspect().state == .prepared, "a maintenance operation pins its original physical installation")
    do {
        try preparation(alias).restore(stopped: {})
        fatalError("retargeted alias restored")
    } catch let failure as WorkerFailure {
        check(failure.presentation == "host.preparation.error.noOriginalBackup", "strict backup namespace")
    }
    check(try hash(other.appendingPathComponent("Contents/MacOS/sample")) == prepared, "other bundle unchanged")
    try files.removeItem(at: alias)
    try files.createSymbolicLink(at: alias, withDestinationURL: actual)

    // Older records sometimes persisted the alias spelling. Its installed
    // identity, not the alias's present destination alone, proves ownership.
    let backupURL = directory.appendingPathComponent("trainer/backups")
    guard let backup = try files.contentsOfDirectory(at: backupURL, includingPropertiesForKeys: nil)
        .first(where: { $0.lastPathComponent.hasPrefix("signature-") }) else { fatalError("missing fixture backup") }
    let manifestURL = backup.appendingPathComponent("manifest.json")
    var record = try BackendFiles.json(Data(contentsOf: manifestURL))
    record["game"] = alias.path
    try JSONSerialization.data(withJSONObject: record).write(to: manifestURL)
    check(preparation(actual).inspect().state == .prepared, "legacy alias requires exact installed file proof")
    try files.removeItem(at: alias)
    try files.createSymbolicLink(at: alias, withDestinationURL: other)
    check(preparation(alias).inspect().state == .conflict, "legacy alias retarget cannot adopt a copied prepared image")
    try files.removeItem(at: alias)
    try files.createSymbolicLink(at: alias, withDestinationURL: actual)
    try preparation(alias).restore(stopped: {})
    check(try hash(executable) == original && preparation(actual).inspect().state == .stock,
          "alias restores exact original image")
}
#endif

/// An in-memory peer records ACK calls; only the disposable journal touches disk.
private func checkOnlineSession(_ directory: URL) throws {
    let journal = RuntimeRecoveryJournal(path: directory.appendingPathComponent("journal.json"),
        codec: JournalFormat.availableReceipts(version: 3, previous: .ownedMailboxReceipts(version: 2, migratesReceipts: 1)))
    let target = BackendTarget(lifetime: .init(pid: 8, identity: "sample"), executable: TrainerTargetExecutable("/sample"))
    let session = RuntimeTargetSession<Bool, Int>(journal: journal, desired: false)
    let owner = try session.bind(target)
    try session.observe(7, for: owner, verifiedReady: true)
    let known = try session.beginOnline(owner, method: "set", requestID: "one")
    var releases = 0
    try session.settleOnline(known, for: owner, receipt: .confirmed(["accepted": false])) {
        let row = try journal.read()?.requests.first
        check(row?.requestID == "one" && row?.outcome == .confirmed &&
              row?.receipt?["accepted"] as? Bool == false, "release follows the exact durable business outcome")
        releases += 1
    }
    check(try journal.read() == nil && session.ready && releases == 1, "confirmed row retires only after one ACK")
    do {
        try session.settleOnline(known, for: owner, receipt: .confirmed([:])) { releases += 1 }
        fatalError("duplicate settlement")
    } catch RecoveryFailure.lifetime {}
    let notStarted = try session.beginOnline(owner, method: "set", requestID: "refused")
    try session.withdrawOnline(notStarted, for: owner)
    check(try journal.read() == nil && session.ready && releases == 1, "not started withdraws without ACK")
    let terminal = try session.beginOnline(owner, method: "set", requestID: "terminal")
    try session.settleOnline(terminal, for: owner, receipt: .unconfirmed(["ackSequence": 4])) {
        check(try journal.read()?.requests.first?.outcome == .unconfirmed, "terminal evidence persisted before ACK")
        releases += 1
    }
    check(!session.ready && session.observed == nil && releases == 2, "unconfirmed invalidates the observation")
    check(journal.earlierMailboxOutcome(for: owner.lifetime, requestID: "terminal")?.completedUnconfirmed == true,
          "repeat is identified only by the earlier terminal action")
    try session.observe(8, for: owner, verifiedReady: true)
    let pending = try session.beginOnline(owner, method: "set", requestID: "pending")
    _ = try session.bind(target) // Same lifetime, different bound session.
    do {
        try session.settleOnline(pending, for: owner, receipt: .confirmed([:])) { releases += 1 }
        fatalError("retired owner")
    } catch RecoveryFailure.lifetime {}
    check(journal.earlierMailboxOutcome(for: owner.lifetime)?.requestID == "pending" && releases == 2,
          "stale completion cannot write, ACK or replay on a replacement binding")
}

/// A Worker dies after ACK but before retiring its exact confirmed journal
/// row. The replacement can name that receipt even though no native peer has
/// retained it. Old terminal-unconfirmed history remains nonblocking.
private func checkConfirmedRecoveryWithoutRetainedReceipt(_ directory: URL) throws {
    let path = directory.appendingPathComponent("ack-before-retire.json")
    let codec = JournalFormat.availableReceipts(version: 3, previous: .ownedMailboxReceipts(version: 2))
    let journal = RuntimeRecoveryJournal(path: path, codec: codec)
    let lifetime = ProcessLifetime(pid: 20, identity: "same-process")
    let key = OwnedMailboxReceiptKey(generationHigh: 1, generationLow: 2, sequence: 3, requestID: "lost-ack-reply")!
    let mutation = try journal.beginOnline(lifetime, method: "set", requestID: key.requestID, receiptKey: key)
    let receipt = ["actual": 19]
    try mutation.recordConfirmation(receipt)
    try mutation.acknowledgeConfirmed {}
    let replacement = RuntimeRecoveryJournal(path: path, codec: codec)
    check(try replacement.confirmedRecoveryRequestID(for: lifetime) == key.requestID,
          "replacement discovers the exact confirmed request without a retained native receipt")
    check(try replacement.confirmedRecoveryRequestID(for: .init(pid: 20, identity: "other-process")) == nil,
          "no recovery authority for reused PID")
    check(try replacement.settleOwnedMailbox(lifetime, key: key, receipt: receipt, release: {}),
          "healthy no-pending lease retires already-confirmed result")
    check(try replacement.confirmedRecoveryRequestID(for: lifetime) == nil, "settled receipt does not keep route blocked")

    let terminalKey = OwnedMailboxReceiptKey(generationHigh: 3, generationLow: 4, sequence: 1, requestID: "terminal-history")!
    let terminal = try journal.beginOnline(lifetime, method: "set", requestID: terminalKey.requestID, receiptKey: terminalKey)
    try terminal.recordUnconfirmed(nil)
    try terminal.acknowledgeUnconfirmed {}
    check(try replacement.confirmedRecoveryRequestID(for: lifetime) == nil, "terminal-unconfirmed history is not a confirmed recovery request")
}

/// A lost terminal refusal never becomes gameplay success or an unknown
/// mutation. Its exact retained key survives loss both before and after ACK.
private func checkRefusedRecovery(_ directory: URL) throws {
    let path = directory.appendingPathComponent("refused-before-ack.json")
    let codec = JournalFormat.availableReceipts(version: 3, previous: .ownedMailboxReceipts(version: 2))
    let original = RuntimeRecoveryJournal(path: path, codec: codec)
    let lifetime = ProcessLifetime(pid: 20, identity: "same-process")
    let key = OwnedMailboxReceiptKey(generationHigh: 1, generationLow: 2, sequence: 1, requestID: "refused")!
    let reserved = try original.beginOnline(lifetime, method: "set", requestID: key.requestID, receiptKey: key)
    try reserved.recordRefusal(status: -20)
    let replacement = RuntimeRecoveryJournal(path: path, codec: codec)
    check(try replacement.confirmedRecoveryRequestID(for: lifetime) == key.requestID,
          "replacement can name the refused action even after ACK")
    check(try replacement.ownedMailboxRow(lifetime, requestID: key.requestID)?.refusalStatus == -20,
          "refusal status remains exact, not a successful effect")
    check(try replacement.lifecycle(bound: lifetime, verifiedReady: true, inFlight: nil).phase == .blocked,
          "known refusal still awaits its ticket release")
    check(try !replacement.settleOwnedMailbox(lifetime, key: key, receipt: ["actual": 19], release: {}),
          "known refusal cannot be converted into gameplay success")
    check(try !replacement.settleRefusedOwnedMailbox(lifetime, key: key, status: -10, release: {}),
          "different refusal status cannot release the original ticket")
    try reserved.acknowledgeRefused {}
    check(try replacement.settleRefusedOwnedMailbox(lifetime, key: key, status: -20, release: {}),
          "replacement safely retires exact recorded refusal after ACK")
    try replacement.requireClear(lifetime)
    let next = OwnedMailboxReceiptKey(generationHigh: 3, generationLow: 4, sequence: 1, requestID: "lost-before-record")!
    _ = try replacement.beginOnline(lifetime, method: "set", requestID: next.requestID, receiptKey: next)
    var releases = 0
    check(try replacement.settleRefusedOwnedMailbox(lifetime, key: next, status: -20) { releases += 1 },
          "authenticated refusal retained before recording is settled")
    check(releases == 1, "only its one exact ticket is released")
    try replacement.requireClear(lifetime)
}

/// A game folder without an application bundle, in any Steam library.
private func checkInstalledFile(_ home: URL) throws {
    let files = FileManager.default
    let steam = home.appendingPathComponent("Library/Application Support/Steam")
    let other = home.appendingPathComponent("External")
    func find() -> String { SteamBundleInstall.file("data.pak", home: home, appID: "42", directory: "Sample Game").path }
    func write(_ text: String, _ url: URL) throws -> String {
        try files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        return url.path
    }
    let usual = steam.appendingPathComponent("steamapps/common/Sample Game/data.pak")
    check(find() == usual.path, "without Steam's files, use the default library: \(find())")
    _ = try write("\"libraryfolders\" { \"0\" { \"path\" \"\(steam.path)\" } "
                  + "\"1\" { \"path\" \"\(other.path)\" \"apps\" { \"42\" \"1\" } } }",
                  steam.appendingPathComponent("steamapps/libraryfolders.vdf"))
    check(find() == usual.path, "nothing is installed yet: \(find())")
    let moved = try write("moved", other.appendingPathComponent("steamapps/common/Sample Game/data.pak"))
    check(find() == moved, "missed the second library: \(find())")
    _ = try write("\"AppState\" { \"installdir\" \"Renamed\" }", other.appendingPathComponent("steamapps/appmanifest_42.acf"))
    let renamed = try write("renamed", other.appendingPathComponent("steamapps/common/Renamed/data.pak"))
    check(find() == renamed, "ignored the folder Steam declares: \(find())")
}

/// An explicit stopped-install proof uses the same ordered Steam resolution,
/// but never treats a fallback, a selected process, or two real installs as unique.
private func checkUniqueInstall(_ home: URL) throws {
    let files = FileManager.default
    let steam = home.appendingPathComponent("Library/Application Support/Steam")
    let other = home.appendingPathComponent("External")
    let alias = home.appendingPathComponent("Alias")
    func write(_ data: Data, _ url: URL) throws {
        try files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
    }
    func install(_ library: URL) throws -> URL {
        let bundle = library.appendingPathComponent("steamapps/common/Sample Game/Sample.app")
        let plist = try PropertyListSerialization.data(fromPropertyList: [
            "CFBundleExecutable": "sample", "CFBundleIdentifier": "sample.game"
        ], format: .xml, options: 0)
        try write(plist, bundle.appendingPathComponent("Contents/Info.plist"))
        try write(Data([1]), bundle.appendingPathComponent("Contents/MacOS/sample"))
        return bundle
    }
    func resolve(_ optedIn: Bool = true, selected: URL? = nil) -> SteamBundleInstall {
        SteamBundleInstall.resolve(home: home, appID: "42", directory: "Sample Game", appName: "Sample.app",
                                   executableName: "sample", bundleID: "sample.game", selectedBundle: selected,
                                   verifyUniqueness: optedIn)
    }
    func uniqueExecutable() -> URL? {
        SteamBundleInstall.uniqueExecutable("sample", home: home, appID: "42", directory: "Sample Game")
    }
    check(!resolve().uniqueInstallation && uniqueExecutable() == nil, "fallback is not an installation")
    let first = try install(other)
    try files.createSymbolicLink(at: alias, withDestinationURL: other)
    let vdf = "\"libraryfolders\" { \"0\" { \"path\" \"\(steam.path)\" } "
        + "\"1\" { \"path\" \"\(other.path)\" \"apps\" { \"42\" \"1\" } } "
        + "\"2\" { \"path\" \"\(alias.path)\" \"apps\" { \"42\" \"1\" } } }"
    try write(Data(vdf.utf8), steam.appendingPathComponent("steamapps/libraryfolders.vdf"))
    let discovered = resolve()
    check(discovered.uniqueInstallation && discovered.bundle.resolvingSymlinksInPath().path == first.resolvingSymlinksInPath().path, "one physical bundle via aliases: \(discovered.uniqueInstallation), \(discovered.bundle.path) vs \(first.path)")
    check(!resolve(false).uniqueInstallation && resolve(false).bundle.path == first.path, "default resolution unchanged")
    check(!resolve(selected: first).uniqueInstallation, "explicit selection is not unique discovery")
    // Existing best-effort install selection must keep working with partially
    // readable Steam metadata, but it cannot establish uniqueness from it.
    let registry = steam.appendingPathComponent("steamapps/libraryfolders.vdf")
    try write(Data(vdf.dropLast().utf8), registry)
    check(!resolve().uniqueInstallation && resolve(false).bundle.path == first.path && uniqueExecutable() == nil,
          "truncated library registry is not a uniqueness proof")
    try write(Data(vdf.utf8), registry)
    let manifest = other.appendingPathComponent("steamapps/appmanifest_42.acf")
    try write(Data("\"AppState\" { \"installdir\" \"Sample Game\"".utf8), manifest)
    check(!resolve().uniqueInstallation && resolve(false).bundle.path == first.path && uniqueExecutable() == nil,
          "truncated installation manifest is not a uniqueness proof")
    try files.removeItem(at: manifest)
    check(uniqueExecutable()?.resolvingSymlinksInPath().path == first.appendingPathComponent("Contents/MacOS/sample").resolvingSymlinksInPath().path,
          "unique wrapped native executable")
    let bare = other.appendingPathComponent("steamapps/common/Sample Game/sample")
    try write(Data([2]), bare)
    check(uniqueExecutable() == nil, "distinct wrapped and bare executables are ambiguous")
    try files.removeItem(at: bare)
    _ = try install(steam)
    check(!resolve().uniqueInstallation && resolve().bundle.path == first.path && uniqueExecutable() == nil,
          "two actual installations are ambiguous; existing preferred selection stays unchanged")
}

/// The shared grant carries no staged value: only one real acquisition may
/// advance its identity, and replacement/retirement never donates that token.
private func checkMetricPreEntryAuthority() {
    var authority = MetricPreEntryAuthority<Int, String>()
    let first = ProcessLifetime(pid: 7, identity: "fixture-start")
    let replacement = ProcessLifetime(pid: 7, identity: "fixture-next-start")
    let unverified = ProcessLifetime(pid: 8, identity: nil)
    func observe(_ lifetime: ProcessLifetime?, lease: Int? = nil, owner: String? = nil,
                 context: String? = nil, acquisition: String? = "verified-install") -> MetricPreEntry? {
        authority.observe(acquisition: acquisition, lifetime: lifetime, lease: lease, owner: owner, context: context)
    }
    check(observe(nil, acquisition: nil) == nil && observe(unverified) == nil,
          "missing installation or unverified process cannot issue a token")
    check(observe(nil, lease: 1) == nil && observe(first, owner: "hero") == nil,
          "a lease without a lifetime or an owner without a lease is not positive evidence")
    let stopped = observe(nil)!
    check(stopped.phase == .awaitingOwner && observe(nil) == stopped, "stopped positive scope is stable")
    check(observe(first) == stopped && observe(first, lease: 1) == stopped &&
          observe(first, lease: 1, context: "save") == stopped,
          "only the first actual process/lease/context advances a waiting grant")
    let eligible = observe(first, lease: 1, owner: "hero", context: "save")!
    check(eligible.token == stopped.token && eligible.phase == .eligibleOwner &&
          observe(first, lease: 1, owner: "hero", context: "save") == eligible,
          "the first real owner keeps the original token")
    let changedOwner = observe(first, lease: 1, owner: "other-hero", context: "save")!
    check(changedOwner.token != eligible.token, "another native owner cannot acquire an old grant")
    let changedContext = observe(first, lease: 1, owner: "other-hero", context: "other-save")!
    check(changedContext.token != changedOwner.token, "a different context cannot inherit an old grant")
    let changedLease = observe(first, lease: 2, owner: "other-hero", context: "other-save")!
    check(changedLease.token != changedContext.token, "a different mailbox lease cannot inherit an old grant")
    let changedLifetime = observe(replacement, lease: 3, owner: "hero", context: "save")!
    check(changedLifetime.token != changedLease.token, "a recycled PID cannot inherit an old grant")
    check(observe(replacement, lease: 3, context: "save") == nil && observe(replacement) == nil,
          "loss of a pinned owner cannot grant another unknown owner of that process")
    authority.retire()
    let newStopped = observe(nil)!
    check(newStopped.token != stopped.token && newStopped.token != changedLifetime.token,
          "a new stopped verified acquisition is a new local intent scope")
    check(observe(first) == newStopped && observe(replacement) == nil,
          "a waiting intent cannot cross a selected process replacement")
}

/// The Swift byte encoder must match the v1 C header, including the cleared
/// done/status/reserved fields and UUID byte order. The game-specific tail
/// starts untouched, regardless of the module's total argument size.
private func checkArm64BootstrapHeader() {
    let helper = UUID(uuidString: "21324354-6576-8798-a9ba-cbdcedfe0f10")!
    let expected = Data([
        1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
        8, 7, 6, 5, 4, 3, 2, 1,
        0x18, 0x17, 0x16, 0x15, 0x14, 0x13, 0x12, 0x11,
        0x21, 0x32, 0x43, 0x54, 0x65, 0x76, 0x87, 0x98,
        0xa9, 0xba, 0xcb, 0xdc, 0xed, 0xfe, 0x0f, 0x10,
    ])
    check(Arm64BootstrapHeader.byteCount == expected.count &&
          Arm64BootstrapHeader.doneOffset == 4 && Arm64BootstrapHeader.statusOffset == 8,
          "native bootstrap prefix layout")
    for size in [4400, 5440] {
        let arguments = Arm64BootstrapHeader.arguments(size: size, imageBase: 0x0102030405060708,
            deadlineNanoseconds: 0x1112131415161718, helperUUID: helper)
        check(arguments.count == size && arguments.prefix(expected.count) == expected
              && arguments.dropFirst(expected.count).allSatisfy { $0 == 0 },
              "the shared bootstrap prefix and cleared module tail")
    }
}

@main
enum WorkerGameTargetTest {
    static func main() throws {
        try checkLaunchAndTarget()
        checkTargetIdentity()
        let home = URL(fileURLWithPath: CommandLine.arguments[1]).resolvingSymlinksInPath()
        #if canImport(MachO)
        try checkExecutableProof(home.appendingPathComponent("proof"))
        #if arch(arm64)
        try checkSignatureBundleAlias(home.appendingPathComponent("signature-alias"))
        #endif
        #endif
        try checkInstalledFile(home)
        try checkOnlineSession(home)
        try checkConfirmedRecoveryWithoutRetainedReceipt(home)
        try checkRefusedRecovery(home)
        let uniqueHome = home.appendingPathComponent("unique")
        try FileManager.default.createDirectory(at: uniqueHome, withIntermediateDirectories: true)
        try checkUniqueInstall(uniqueHome)
        checkMetricPreEntryAuthority()
        checkArm64BootstrapHeader()
        print("worker_game_target_ok")
    }
}
