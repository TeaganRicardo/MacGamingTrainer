import Foundation

// Production entry point wiring Direct session acquisition, executable
// preparation/restore, launch, detached scans, profiles, and Save Editor (#1500).
// The replay build supplies a recorded reader instead of this initializer.
extension Hades2Worker {
    convenience init(dataDirectory: URL) throws {
        let manifest = try BackendFiles.moduleManifest(at: WorkerConfiguration.manifestURL)
        let home = URL(fileURLWithPath: ProcessInfo.processInfo.environment["HOME"]!, isDirectory: true)
        guard let target = manifest["targetApplication"] as? Object else { throw BackendTargetError.invalidManifest }
        let probe = try BackendTargetProbe(targetApplication: target)
        let presence = Hades2Presence(directory: dataDirectory, probe: probe)
        let installation = try Hades2Installation(home: home, manifest: manifest, probe: probe)
        let codec = Hades2SaveCodec(installation: installation, manifest: manifest)
        let saves = try WorkerSave(dataDirectory: dataDirectory, codec: codec,
                                   provider: installation.provider)
        let profiles = try Hades2Profiles(
            directory: dataDirectory, home: home, manifest: manifest, recovery: presence.recovery()
        )
        let initialText: (bundle: URL, text: Hades2InstalledText)?
        if case let .selected(bundle, text) = installation {
            initialText = (bundle, text)
        } else {
            initialText = nil
        }
        let provider = try Hades2SessionProvider(
            manifest: manifest,
            probe: probe,
            journal: presence.journal,
            initialText: initialText
        )
        let preparation = try Hades2Preparation(dataDirectory: dataDirectory, home: home, manifest: manifest)
        self.init(
            reader: nil,
            presence: presence,
            saves: (saves, codec),
            profiles: profiles,
            provider: provider,
            preparation: preparation,
            steamLaunch: WorkerSteamLaunch(manifest: manifest, probe: probe),
            declaredWorkbench: Hades2PackWorkbench.declared(in: manifest)
        )
    }
}
