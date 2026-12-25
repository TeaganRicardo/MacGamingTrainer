#if canImport(Darwin)
import Foundation

/// Debug-signature preparation and restoration for DAVE THE DIVER, which also
/// removes the Unity plug-in that earlier versions installed.
struct DavePreparation {
    typealias State = DebugSignaturePreparation.State

    private let install: SteamBundleInstall
    private let helper: URL
    private let directory: URL
    private let signature: DebugSignaturePreparation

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
        signature = DebugSignaturePreparation(
            install: install,
            directory: directory,
            bundleIdentifier: bundleIdentifier,
            executableName: executableName,
            supportedUUID: expectedUUID.uuidString,
            supportedOriginalSHA256: originalExecutableSHA256,
            extraEntitlements: [[
                "com.apple.security.cs.allow-unsigned-executable-memory",
                "com.apple.security.cs.disable-executable-page-protection",
            ]]
        )
    }

    private var legacyPlugin: DaveUnityPlugin? {
        try? DaveUnityPlugin(install: install, helper: helper, directory: directory)
    }

    var state: State {
        let legacyState = legacyPlugin?.state ?? .stock
        if legacyState == .conflict { return .conflict }
        let (state, opaqueRecords) = signature.inspect()
        switch (state, legacyState) {
        case (.prepared, .repair): return .repair
        // With opaque records this exact original supports a fresh
        // preparation, but no matching record authorizes Restore.
        case (.stock, .prepared), (.stock, .repair): return opaqueRecords ? .stock : .repair
        default: return state
        }
    }

    func prepare(stopped: () throws -> Void) throws {
        try signature.prepare(beforeChange: { needsBackup, supported in
            guard supported || !needsBackup else {
                throw WorkerFailure("incompatible", "daveTheDiver.status.incompatible")
            }
            try restoreLegacyPluginIfNeeded(stopped: stopped)
        }, stopped: stopped)
    }

    func restore(stopped: () throws -> Void) throws {
        try signature.restore(restoreOther: { try restoreLegacyPluginIfNeeded(stopped: stopped) }, stopped: stopped)
    }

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
            throw DaveUnityPlugin.conflict
        }
    }
}
#endif
