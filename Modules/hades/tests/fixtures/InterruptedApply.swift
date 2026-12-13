import Foundation

/// Inject a single failure in Core's resolution of the just-installed bytes.
/// The Hades provider still chooses all members and names every snapshot.
private final class InterruptedInstall: SaveProvider {
    let provider = HadesSaveProvider()
    var before: Data?
    var installed: Data?

    func resolve(roots: [String: URL], declared: [SaveFile]) throws -> [SaveKey] {
        let keys = try provider.resolve(roots: roots, declared: declared)
        if let before, installed == nil,
           let target = declared.first(where: { $0.key.relativePath == "Profile2.sav" }) {
            let bytes = try target.data()
            if bytes != before {
                installed = bytes
                throw SaveFailure.restore("Interrupted post-install verification")
            }
        }
        return keys
    }

    func describeSnapshot(files: [SaveFile], createdAt: String) -> SaveObject? {
        provider.describeSnapshot(files: files, createdAt: createdAt)
    }
}

typealias SelectedWorkerAdapter = InterruptedApply

/// Test-only entry point. The Host uses ordinary Save commands and the actual
/// Hades editor, with an always-running fixture and no live process probe.
final class InterruptedApply: WorkerAdapter {
    private let fault = InterruptedInstall()
    private let saves: WorkerSave<HadesSaveResources>
    private let home: URL

    init(dataDirectory: URL) throws {
        home = URL(fileURLWithPath: ProcessInfo.processInfo.environment["HOME"]!)
        let directory = WorkerConfiguration.manifestURL.deletingLastPathComponent()
        let catalog = try HadesCatalog(directory: directory.appendingPathComponent("backend"))
        saves = try WorkerSave(dataDirectory: dataDirectory, codec: HadesSaveResources(catalog: catalog),
                               provider: fault, running: { true })
        precondition(saves.service.spec.roots.map(\.path) == ["~/saves"])
    }

    func dispatch(_ command: String, params: SaveObject, requestID: String) throws -> WorkerReply {
        let root = home.appendingPathComponent("saves")
        if requestID == "interrupt" {
            // A new source, destination and active slot arrive after Stage.
            precondition(fault.before == nil)
            for name in ["Profile1.sav", "Profile2.sav", "activeProfile"] {
                let data = try Data(contentsOf: home.appendingPathComponent("new-" + name))
                try data.write(to: root.appendingPathComponent(name), options: .atomic)
                if name == "Profile2.sav" { fault.before = data }
            }
        }
        if requestID == "retry" {
            guard let candidate = fault.installed else { fatalError("No post-install fault") }
            try candidate.write(to: home.appendingPathComponent("attempt.sav"))
            try FileManager.default.copyItem(at: root, to: home.appendingPathComponent("rolled-back"))
        }
        return WorkerReply(try saves.hades(command, params: params))
    }

    func close() { saves.editor.close() }
}
