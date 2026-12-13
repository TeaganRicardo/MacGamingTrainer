import Foundation

// No live attachment until the native lifecycle owner is available.
// The replay build supplies a recorded reader instead of this initializer.
extension Hades2Worker {
    convenience init(dataDirectory: URL) throws {
        let manifest = try BackendFiles.json(Data(contentsOf: WorkerConfiguration.manifestURL))
        let home = URL(fileURLWithPath: ProcessInfo.processInfo.environment["HOME"]!, isDirectory: true)
        guard let target = manifest["targetApplication"] as? Object else { throw BackendTargetError.invalidManifest }
        let probe = try BackendTargetProbe(targetApplication: target)
        let presence = Hades2Presence(directory: dataDirectory, probe: probe)
        let installation = try Hades2Installation(home: home, manifest: manifest, probe: probe)
        let codec = Hades2SaveCodec(installation: installation, manifest: manifest)
        let saves = try WorkerSave(dataDirectory: dataDirectory, codec: codec,
                                   provider: installation.provider)
        self.init(reader: nil, presence: presence, saves: (saves, codec),
                  profiles: try Hades2Profiles(directory: dataDirectory, home: home, manifest: manifest, recovery: presence.recovery()))
    }
}
