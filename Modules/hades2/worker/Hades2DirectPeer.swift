import Darwin
import Foundation
import MachO
import MGTMailboxClient

/// Product Direct peer for a verified running Hades II executable (#1500).
/// Reuses a healthy resident mailbox on warm Connect and falls back to the
/// short-lived `--bootstrap-mailbox` worker on cold Connect.
final class Hades2DirectPeer: Hades2PreparedPeer {
    typealias Handoff = (MailboxBootstrapRequest, BackendTarget) throws -> [String: Any]

    let target: BackendTarget
    private let expectedGameUUID: UUID
    private let mailboxLibrary: URL
    private let endpoint: MailboxEndpoint
    private let journal: RuntimeRecoveryJournal
    private let resident: Hades2ResidentProgram
    private let speedHelper: UUID?
    private let handoff: Handoff

    var socketPath: String { endpoint.path }

    init(
        target: BackendTarget,
        expectedGameUUID: UUID,
        mailboxLibrary: URL,
        journal: RuntimeRecoveryJournal,
        resident: Hades2ResidentProgram,
        speedHelper: UUID?,
        handoff: @escaping Handoff = Hades2Direct.handoff
    ) throws {
        guard FileManager.default.fileExists(atPath: mailboxLibrary.path) else {
            throw WorkerFailure(
                "incompatible",
                "hades2.error.commandConnectionUnavailable",
                diagnostic: "Missing packaged Hades II mailbox library."
            )
        }
        self.target = target
        self.expectedGameUUID = expectedGameUUID
        self.mailboxLibrary = mailboxLibrary
        self.journal = journal
        self.resident = resident
        self.speedHelper = speedHelper
        self.handoff = handoff

        let owner = target.lifetime
        let expectedExecutable = target.executable.url
        do {
            endpoint = try MailboxEndpoint(
                tag: "h2",
                pid: owner.pid,
                game: expectedGameUUID,
                helperFile: mailboxLibrary,
                cpu: CPU_TYPE_ARM64
            ) {
                guard let live = ProcessLifetime.identify(owner.pid), live.same(owner),
                      let path = TrainerTargetExecutable.path(for: live.pid) else { return false }
                return TrainerTargetExecutable(path).url == expectedExecutable
            }
        } catch MailboxFailure.incompatible {
            throw WorkerFailure(
                "incompatible",
                "hades2.error.commandConnectionUnavailable",
                diagnostic: "Packaged Hades II mailbox library UUID is unreadable."
            )
        }
    }

    static func liveIdentity(for target: BackendTarget) -> ProcessLifetime? {
        let owner = target.lifetime
        guard let live = ProcessLifetime.identify(owner.pid), live.same(owner),
              let path = TrainerTargetExecutable.path(for: live.pid),
              TrainerTargetExecutable(path).url == target.executable.url else { return nil }
        return live
    }

    func current() -> ProcessLifetime? {
        Self.liveIdentity(for: target)
    }

    var currentProvider: () -> ProcessLifetime? {
        let boundTarget = target
        return { Self.liveIdentity(for: boundTarget) }
    }

    func warmPing(until deadline: ContinuousClock.Instant) throws -> MailboxReply? {
        guard ContinuousClock.now < deadline else { throw MailboxFailure.notSent(ETIMEDOUT) }
        do {
            return try endpoint.ping()
        } catch MailboxFailure.incompatible {
            throw WorkerFailure(
                "incompatible",
                "hades2.error.commandConnectionUnavailable",
                diagnostic: "Hades II already has a different mailbox library; restart the game."
            )
        }
    }

    func bootstrap(_ request: MailboxBootstrapRequest) throws -> [String: Any] {
        guard request.lifetime.same(target.lifetime), request.socketPath == socketPath,
              current() != nil, ContinuousClock.now < request.deadline else {
            throw MailboxBootstrapPipes.NotSent(request)
        }
        return try handoff(request, target)
    }

    func ping(until deadline: ContinuousClock.Instant) throws -> MailboxReply? {
        guard ContinuousClock.now < deadline else { throw MailboxFailure.notSent(ETIMEDOUT) }
        return try endpoint.ping()
    }

    func acquire(
        until deadline: ContinuousClock.Instant,
        isCurrent: @escaping () -> Bool
    ) throws -> any Hades2ConnectingSource {
        guard ContinuousClock.now < deadline, isCurrent() else { throw MailboxFailure.notSent(ESRCH) }
        let leaseEndpoint = try MailboxEndpoint(
            tag: "h2",
            pid: target.lifetime.pid,
            game: expectedGameUUID,
            helperFile: mailboxLibrary,
            cpu: CPU_TYPE_ARM64,
            isCurrent: isCurrent
        )
        return try Hades2Mailbox(
            endpoint: leaseEndpoint,
            lifetime: target.lifetime,
            journal: journal,
            timeout: 2,
            speedHelper: speedHelper,
            resident: resident,
            connectDeadline: deadline
        )
    }
}

/// Resolves the live Hades II process and constructs a build-verified Direct
/// connection on each Connect without holding stale target state across launches.
protocol Hades2SessionProviding: AnyObject {
    func prepare(presence: Hades2Presence, profiles: Hades2Profiles) throws -> (connection: Hades2Connection, target: BackendTarget)
}

final class Hades2SessionProvider: Hades2SessionProviding {
    private let moduleDirectory: URL
    private let probe: BackendTargetProbe
    private let journal: RuntimeRecoveryJournal
    private let expectedGameUUID: UUID
    private let mailboxLibrary: URL
    private let speedHelper: UUID?
    private let handoff: Hades2DirectPeer.Handoff
    private var cachedResident: Hades2ResidentProgram?
    private var cachedText: (bundle: URL, text: Hades2InstalledText)?

    init(
        moduleDirectory: URL = WorkerConfiguration.manifestURL.deletingLastPathComponent(),
        manifest: [String: Any],
        probe: BackendTargetProbe,
        journal: RuntimeRecoveryJournal,
        initialText: (bundle: URL, text: Hades2InstalledText)? = nil,
        handoff: @escaping Hades2DirectPeer.Handoff = Hades2Direct.handoff
    ) throws {
        guard let build = manifest["supportedBuild"] as? [String: Any],
              let rawUUID = build["uuid"] as? String,
              let parsedUUID = UUID(uuidString: rawUUID)
        else { throw BackendTargetError.invalidManifest }
        self.moduleDirectory = moduleDirectory
        self.probe = probe
        self.journal = journal
        expectedGameUUID = parsedUUID
        mailboxLibrary = moduleDirectory.appendingPathComponent("native/libMGTCommandMailbox.dylib")
        speedHelper = Self.discoverTimeWarpUUID(from: moduleDirectory)
        cachedText = initialText
        self.handoff = handoff
    }

    func prepare(presence: Hades2Presence, profiles: Hades2Profiles) throws -> (connection: Hades2Connection, target: BackendTarget) {
        _ = try profiles.refresh(presence)

        let located: BackendTarget?
        do {
            located = try probe.locate { _ in }
        } catch BackendTargetError.ambiguous {
            let name = WorkerConfiguration.displayName
            throw WorkerFailure(
                "invalid_request",
                "hades2.error.multipleProcesses",
                diagnostic: "More than one running instance of \(name) was found.",
                arguments: [name]
            )
        } catch BackendTargetError.identityUnavailable, BackendTargetError.replaced {
            throw WorkerFailure("disconnected", "hades2.error.notAttached")
        }

        guard let target = located else {
            let name = WorkerConfiguration.displayName
            throw WorkerFailure(
                "not_running",
                "hades2.error.gameNotRunning",
                diagnostic: "No active game session was found for \(name).",
                arguments: [name]
            )
        }

        presence.clearRefusedImage(ifReplacedBy: target.lifetime)
        if presence.requiresImage(target.lifetime) {
            profiles.markRuntimeImageRequired()
            throw WorkerFailure(
                "incompatible",
                "hades2.error.unsupportedBuild",
                diagnostic: "The current Hades II process was already rejected for this runtime image.",
                arguments: [WorkerConfiguration.displayName]
            )
        }

        let execURL = target.executable.url
        let uuidProbe = SteamBundleInstall(bundle: target.executable.bundle ?? execURL, executable: execURL, manifest: execURL)
        guard let actualUUID = uuidProbe.sliceUUID(cpu: CPU_TYPE_ARM64),
              actualUUID.uppercased() == expectedGameUUID.uuidString.uppercased()
        else {
            presence.recordRefusedImage(target.lifetime)
            profiles.markRuntimeImageRequired()
            throw WorkerFailure(
                "incompatible",
                "hades2.error.unsupportedBuild",
                diagnostic: "Running Hades II executable UUID does not match supported build.",
                arguments: [WorkerConfiguration.displayName]
            )
        }

        let resident = try loadResident()
        let bundle = (target.executable.bundle ?? execURL.deletingLastPathComponent()).resolvingSymlinksInPath()
        let text = installedText(for: bundle)
        let peer = try Hades2DirectPeer(
            target: target,
            expectedGameUUID: expectedGameUUID,
            mailboxLibrary: mailboxLibrary,
            journal: journal,
            resident: resident,
            speedHelper: speedHelper,
            handoff: handoff
        )
        let connection = Hades2Connection(peer: peer, journal: journal, text: text, now: { .now })
        return (connection, target)
    }

    private func loadResident() throws -> Hades2ResidentProgram {
        if let cachedResident { return cachedResident }
        do {
            let loaded = try Hades2ResidentProgram(moduleDirectory: moduleDirectory)
            cachedResident = loaded
            return loaded
        } catch {
            throw WorkerFailure(
                "incompatible",
                "hades2.error.commandConnectionUnavailable",
                diagnostic: "Cannot load Hades II resident Lua runtime: \(error)"
            )
        }
    }

    private func installedText(for bundle: URL) -> Hades2InstalledText {
        if let cachedText, cachedText.bundle == bundle { return cachedText.text }
        let index = Hades2InstalledText(game: bundle)
        cachedText = (bundle, index)
        return index
    }

    private static func discoverTimeWarpUUID(from moduleDirectory: URL) -> UUID? {
        let resources = moduleDirectory.deletingLastPathComponent().deletingLastPathComponent()
        let helper = resources.appendingPathComponent("Backend/core/native/libMGTTimeWarp.dylib")
        var raw = UUID().uuid
        let ok = withUnsafeMutableBytes(of: &raw) {
            mgtRdvReadFileUuid(
                helper.path,
                UInt32(CPU_TYPE_ARM64),
                UInt32(MH_DYLIB),
                $0.bindMemory(to: UInt8.self).baseAddress
            )
        }
        return ok != 0 ? UUID(uuid: raw) : nil
    }
}
