import CoreFoundation
import Foundation
import MachO

/// Scan updates the detached snapshot used by subsequent desired-state replies.
/// Unlike observe_status, it inspects the selected installation and establishes a delta baseline.
struct Hades2DetachedScan {
    private let source: Hades2InstallSource
    private var selection: Result<SteamBundleInstall, Error>?
    let symbols: URL?
    private let expectedVersion: String
    private let expectedBuild: String
    private let expectedUUID: String
    private let supported: [String: Any]
    private(set) var version: String
    private(set) var recovery: [String: Any]?
    private(set) var fields: [String: Any] = [:]
    private(set) var pid: Int32?
    struct MetricInstallation {
        let bundle: URL
        let executable: URL
        let lifetime: ProcessLifetime?
        let uniqueStopped: Bool
    }
    private(set) var metricInstallation: MetricInstallation?

    init(home: URL, manifest: [String: Any], recovery: [String: Any]?) throws {
        source = try Hades2InstallSource(home: home, manifest: manifest)
        guard let build = manifest["supportedBuild"] as? [String: Any],
              let bundle = build["bundleVersion"] as? String, let steam = build["steamBuildID"] as? String,
              let uuid = build["uuid"] as? String else { throw BackendTargetError.invalidManifest }
        let destinations: [String]?
        if manifest["packSchemaVersion"] != nil {
            destinations = manifest["resources"] as? [String]
        } else {
            destinations = (manifest["appResources"] as? [[String: Any]])?.compactMap { $0["destination"] as? String }
        }
        symbols = destinations?.first { $0 == "backend/symbols.json" }.map {
            WorkerConfiguration.manifestURL.deletingLastPathComponent().appendingPathComponent($0)
        }
        expectedVersion = bundle
        expectedBuild = steam
        expectedUUID = uuid
        supported = build
        version = "1." + bundle
        self.recovery = recovery
    }

    mutating func refresh(_ presence: Hades2Presence, migrationWarning: Bool) throws {
        // Selection failures preserve diagnostic history, not future-owner authority.
        metricInstallation = nil
        let current: (lifetime: ProcessLifetime, bundle: URL?)?
        do {
            current = try presence.observedApplication()
            if current != nil && current?.bundle == nil { throw BackendTargetError.replaced }
        } catch {
            selection = .failure(error)
            throw error
        }
        let install = source.resolve(bundle: current?.bundle, verifyUniqueness: current == nil)
        selection = .success(install)
        let identity: BuildEvidence
        do { identity = try inspect(install) }
        catch {
            fields["status"] = (error as? WorkerFailure)?.code == "not_installed" ? "not_installed" : "incompatible"
            throw error
        }

        var warnings = migrationWarning ? ["hades2.warning.dataMigrationFailed"] : []
        var arguments: [String: [String]] = [:]
        let reported = identity.version
        let unsupported = identity.uuid != expectedUUID ? install.build(like: supported) : nil
        if !identity.verified && unsupported == nil {
            let key = "hades2.error.unverifiedBuildWarning"
            warnings.append(key)
            arguments[key] = [reported, identity.build ?? "None", identity.uuid]
        }
        version = reported.hasPrefix("1.") ? reported : "1." + reported
        pid = current?.lifetime.pid
        if identity.verified, install.matches(executableName: source.name, bundleID: source.identifier) {
            metricInstallation = .init(bundle: install.bundle.resolvingSymlinksInPath(),
                executable: install.executable.resolvingSymlinksInPath(), lifetime: current?.lifetime,
                uniqueStopped: current == nil && install.uniqueInstallation)
        }
        recovery = presence.recovery(observing: current?.lifetime)
        fields.merge([
            "pid": pid as Any? ?? NSNull(), "warnings": warnings, "warningArguments": arguments,
            "steamBuild": identity.build as Any? ?? NSNull(), "unsupportedBuild": unsupported as Any? ?? NSNull(), "runtimeImageRequired": presence.requiresImage(current?.lifetime),
            "status": recovery != nil && recovery?["outcome"] as? String != "unconfirmed" ? "restart_required" : pid == nil ? "not_running" : "disconnected",
        ]) { _, current in current }
    }

    mutating func markRuntimeImageRequired() {
        fields["runtimeImageRequired"] = true
    }

    mutating func refreshRecovery(from presence: Hades2Presence) {
        recovery = presence.recovery()
        if recovery != nil && recovery?["outcome"] as? String != "unconfirmed" {
            fields["status"] = "restart_required"
        } else if fields["status"] as? String == "restart_required" {
            fields["status"] = pid == nil ? "not_running" : "disconnected"
        }
    }

    // A manual disconnect keeps the last recovery evidence. A failed status
    // read refreshes it and gives any pending operation precedence.
    mutating func disconnect(refreshRecoveryFrom presence: Hades2Presence? = nil) {
        fields["catalogGeneration"] = NSNull()
        fields["status"] = "disconnected"
        if let presence {
            recovery = presence.recovery()
            if recovery != nil && recovery?["outcome"] as? String != "unconfirmed" { fields["status"] = "restart_required" }
        }
    }

    // A failed selection leaves the operation snapshot alone but makes its
    // former installation unsuitable evidence for a fresh diagnostic report.
    func diagnosticInstall(_ startup: Hades2Installation) -> SteamBundleInstall? {
        if let selection { return try? selection.get() }
        switch startup {
        case let .selected(bundle, _): return source.resolve(bundle: bundle)
        case .missing: return source.resolve()
        case .unavailable: return nil
        }
    }

    struct BuildEvidence {
        let rawVersion: Any?
        let build: String?
        let uuid: String
        let verified: Bool

        var version: String {
            guard let rawVersion else { return "None" }
            if let number = rawVersion as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() {
                return number.boolValue ? "True" : "False"
            }
            return String(describing: rawVersion)
        }

        // Scan preserves the literal metadata; diagnostics mark an empty value as absent.
        var diagnosticVersion: String {
            if rawVersion == nil || (rawVersion as? NSNumber) == 0 || (rawVersion as? String) == "" { return "—" }
            return version
        }
    }

    func inspect(_ install: SteamBundleInstall) throws -> BuildEvidence {
        let info = install.bundle.appendingPathComponent("Contents/Info.plist")
        guard [info, install.executable].allSatisfy({
            (try? $0.resolvingSymlinksInPath().resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
        }) else {
            let name = WorkerConfiguration.displayName
            throw WorkerFailure("not_installed", "hades2.error.gameNotInstalled",
                                diagnostic: "\(name) is not installed (expected at \(install.bundle.path)).", arguments: [name])
        }
        let data = try Data(contentsOf: info)
        guard let metadata = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else { throw WorkerFailure.invalid("Invalid file") }
        let version = metadata["CFBundleVersion"]
        let manifest = (try? Data(contentsOf: install.manifest)).map { String(decoding: $0, as: UTF8.self) } ?? ""
        let build = manifest.firstMatch(of: #/\"buildid\"\s+\"([0-9]+)\"/#).map { String($0.1) }
        guard let uuid = install.sliceUUID(cpu: CPU_TYPE_ARM64) else {
            throw WorkerFailure("invalid_request", "hades2.error.uuidLookupFailed",
                                diagnostic: "No Mach-O UUID matched the arm64 architecture.", arguments: [" (arm64)"])
        }
        let verified = version as? String == expectedVersion && build == expectedBuild && uuid == expectedUUID
        return BuildEvidence(rawVersion: version, build: build, uuid: uuid, verified: verified)
    }
}
