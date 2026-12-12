import Foundation

/// Fail the first post-install verification in the disposable target tree.
private final class VerifyOnce: SaveProvider {
    let names: Hades2SaveProvider
    let baseline: Data
    var failed = false

    init(base: URL, text: Hades2InstalledText) throws {
        baseline = try Data(contentsOf: base.appendingPathComponent("newer.sav"))
        names = Hades2SaveProvider(locationName: text.locationName)
    }

    func resolve(roots: [String: URL], declared: [SaveFile]) throws -> [SaveKey] {
        if !failed, let target = declared.first(where: { $0.key.relativePath == "Profile3.sav" }),
           try target.data() == baseline {
            // Newer game publication has arrived, arm verification for the exchange.
            armed = true
        } else if armed, !failed {
            failed = true
            throw SaveFailure.restore("Fixture interrupted the first install.")
        }
        return declared.map(\.key)
    }

    private var armed = false

    func describeSnapshot(files: [SaveFile], createdAt: String) -> [String: Any]? {
        names.describeSnapshot(files: files, createdAt: createdAt)
    }
}

private extension WorkerSave where Codec == Hades2SaveCodec {
    init(fixture service: CoreSaveService, text: Hades2InstalledText) {
        self.service = service
        editor = CoreSaveEditor(service: service, codec: Hades2SaveCodec(text: text))
    }
}

extension Hades2Worker {
    convenience init(dataDirectory: URL) throws {
        let base = WorkerConfiguration.manifestURL.deletingLastPathComponent()
        let raw = try BackendFiles.json(Data(contentsOf: WorkerConfiguration.manifestURL))
        let spec = try JSONDecoder().decode(SaveManagement.self,
            from: JSONSerialization.data(withJSONObject: raw["saveManagement"]!))
        precondition(spec.roots.map(\.path) == ["~/saves"])
        let text = Hades2InstalledText(game: base.appendingPathComponent("Fixture.app"))
        let service = try CoreSaveService(gameID: "hades2", spec: spec, dataDirectory: dataDirectory,
            home: base, provider: VerifyOnce(base: base, text: text), running: { true })
        self.init(reader: nil, saves: WorkerSave(fixture: service, text: text))
    }
}
