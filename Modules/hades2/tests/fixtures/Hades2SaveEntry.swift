import Foundation

/// Interrupt verification only after the selected bytes have reached the disposable target.
private final class VerifyOnce: SaveProvider {
    let base: URL
    let names: Hades2SaveProvider
    let baseline: Data
    var failed = false

    init(base: URL, installation: Hades2Installation) throws {
        self.base = base
        baseline = try Data(contentsOf: base.appendingPathComponent("newer.sav"))
        names = installation.provider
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
        if let layout = declared.first(where: { $0.key.relativePath == "Profile16.sav" }) {
            let bytes = try layout.data()
            let version = try Hades2SaveHeader(bytes).version
            let trigger = base.appendingPathComponent("interrupt-layout-\(version)")
            if FileManager.default.fileExists(atPath: trigger.path) {
                try FileManager.default.removeItem(at: trigger)
                try bytes.write(to: base.appendingPathComponent("interrupted-layout-\(version).sav"))
                throw SaveFailure.restore("Fixture interrupted layout verification.")
            }
        }
        return declared.map(\.key)
    }

    private var armed = false

    func describeSnapshot(files: [SaveFile], createdAt: String) -> [String: Any]? {
        names.describeSnapshot(files: files, createdAt: createdAt)
    }
}

private extension WorkerSave where Codec == Hades2SaveCodec {
    init(fixture service: CoreSaveService, codec: Hades2SaveCodec) {
        self.service = service
        editor = CoreSaveEditor(service: service, codec: codec)
    }
}

extension Hades2Worker {
    convenience init(dataDirectory: URL) throws {
        let base = WorkerConfiguration.manifestURL.deletingLastPathComponent()
        let raw = try BackendFiles.json(Data(contentsOf: WorkerConfiguration.manifestURL))
        let spec = try JSONDecoder().decode(SaveManagement.self,
            from: JSONSerialization.data(withJSONObject: raw["saveManagement"]!))
        precondition(spec.roots.map(\.path) == ["~/saves"])
        let target = raw["targetApplication"] as! SaveObject
        let name = target["processName"] as! String
        let path = base.appendingPathComponent("Running.app/Contents/MacOS/" + name).path
        func select(_ pids: [Int32], replaced: Bool = false, readable: Bool = true) throws -> Hades2Installation {
            var seen = false
            let probe = try BackendTargetProbe(targetApplication: target,
                candidates: { pids.map { .init(pid: $0, command: name) } },
                path: { _ in readable ? path : nil }, identify: { pid in
                    defer { seen = true }
                    return ProcessLifetime(pid: pid, identity: seen && replaced ? "new" : "original")
                })
            return try Hades2Installation(home: base, manifest: raw, probe: probe)
        }
        let installation = try select([])
        let active = try select([10])
        precondition(active.provider.locationName("MetaCurrency", "en") == "Running copy")
        precondition(installation.provider.locationName("MetaCurrency", "en") == "Ashes")
        guard case .unavailable(BackendTargetError.ambiguous) = try select([10, 11]),
              case .unavailable(BackendTargetError.identityUnavailable) = try select([10], readable: false),
              case .unavailable(BackendTargetError.replaced) = try select([10], replaced: true) else {
            fatalError("Invalid targets must not borrow Steam text.")
        }
        let service = try CoreSaveService(gameID: "hades2", spec: spec, dataDirectory: dataDirectory,
            home: base, provider: VerifyOnce(base: base, installation: installation), running: { true })
        let codec = Hades2SaveCodec(installation: installation, manifest: raw)
        let idle = try BackendTargetProbe(targetApplication: target, candidates: { [] },
                                          path: { _ in nil }, identify: { _ in nil })
        self.init(reader: nil, presence: Hades2Presence(directory: dataDirectory, probe: idle),
                  saves: (WorkerSave(fixture: service, codec: codec), codec))
    }
}
