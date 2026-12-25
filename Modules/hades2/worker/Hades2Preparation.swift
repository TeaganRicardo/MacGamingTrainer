import Foundation

/// Hades II debug-signature preparation, restoration and Steam launch (#1500).
/// Any build can be prepared. Each backup records which build it came from.
struct Hades2Preparation {
    typealias Object = [String: Any]
    typealias Launcher = (URL) throws -> Void

    private let dataDirectory: URL
    private let source: Hades2InstallSource
    private let steamAppID: String?
    private let supportedUUID: String
    private let supportedOriginalSHA256: String
    private let launcher: Launcher

    private static let launchTimeoutSeconds: TimeInterval = 10

    init(
        dataDirectory: URL,
        home: URL,
        manifest: Object,
        launcher: @escaping Launcher = Hades2Preparation.defaultLaunch
    ) throws {
        self.dataDirectory = dataDirectory
        source = try Hades2InstallSource(home: home, manifest: manifest)
        guard !source.name.isEmpty, !source.identifier.isEmpty,
              let build = manifest["supportedBuild"] as? Object,
              let uuid = build["uuid"] as? String, !uuid.isEmpty,
              let originalSHA = build["originalExecutableSHA256"] as? String, !originalSHA.isEmpty
        else { throw BackendTargetError.invalidManifest }
        supportedUUID = uuid
        supportedOriginalSHA256 = originalSHA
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
        try requireStopped(presence)
        let install = source.resolve()
        let build = try scan.inspect(install)
        return try signature(install).prepare(evidence: { original in
            var fields = compatibilityRecord(build)
            fields["original_signature_baseline"] = try signatureBaseline(bundle: install.bundle, original: original)
            return fields
        }, stopped: { try requireStopped(presence) })
    }

    func restore(presence: Hades2Presence, scan: Hades2DetachedScan) throws -> Object {
        try requireStopped(presence)
        let install = source.resolve()
        _ = try scan.inspect(install)
        return try signature(install).restore(stopped: { try requireStopped(presence) })
    }

    // MARK: - Helpers

    private func signature(_ install: SteamBundleInstall) -> DebugSignaturePreparation {
        DebugSignaturePreparation(
            install: install,
            directory: dataDirectory,
            bundleIdentifier: source.identifier,
            executableName: source.name,
            supportedUUID: supportedUUID,
            supportedOriginalSHA256: supportedOriginalSHA256
        )
    }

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

    private func compatibilityRecord(_ evidence: Hades2DetachedScan.BuildEvidence) -> Object {
        let warningKey = "hades2.error.unverifiedBuildWarning"
        let warningArgs = [evidence.version, evidence.build ?? "None", evidence.uuid]
        let warnings: [String] = evidence.verified ? [] : [warningKey]
        let warningArguments: [String: [String]] = evidence.verified ? [:] : [warningKey: warningArgs]
        return [
            "version": evidence.rawVersion ?? NSNull(),
            "steam_build": evidence.build as Any? ?? NSNull(),
            "compatible": evidence.verified,
            "warnings": warnings,
            "warningArguments": warningArguments,
        ]
    }

    private func signatureBaseline(bundle: URL, original: URL) throws -> Object {
        func verify(_ url: URL) throws -> DebugSignaturePreparation.CommandResult {
            try DebugSignaturePreparation.run(
                "/usr/bin/codesign", ["--verify", "--strict", url.path], allowed: [0, 1]
            )
        }
        let bundleSignature = try verify(bundle)
        let baseline = try verify(original)
        return [
            "bundle_returncode": Int(bundleSignature.status),
            "bundle_stderr": String(decoding: bundleSignature.stderr, as: UTF8.self),
            "returncode": Int(baseline.status),
            "strict_valid": baseline.status == 0,
            "stdout": String(decoding: baseline.stdout, as: UTF8.self),
            "stderr": String(decoding: baseline.stderr, as: UTF8.self),
            "scope": "Signature verification is diagnostic; exact executable SHA-256 and UUID are retained for restore",
        ]
    }
}
