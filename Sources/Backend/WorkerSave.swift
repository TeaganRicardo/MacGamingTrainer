import Foundation

extension CoreSaveService {
    convenience init(dataDirectory: URL, provider: any SaveProvider = DefaultSaveProvider(),
                     running: (() throws -> Bool)? = nil) throws {
        let selection = try Data(contentsOf: WorkerConfiguration.manifestURL)
        let manifest = try BackendFiles.json(selection)
        guard let config = manifest["saveManagement"] as? SaveObject,
              let target = manifest["targetApplication"] as? SaveObject,
              let home = ProcessInfo.processInfo.environment["HOME"] else {
            throw WorkerFailure("save_unsupported", "host.save.error.unsupported")
        }
        let probe = try BackendTargetProbe(targetApplication: target)
        let spec = try JSONDecoder().decode(SaveManagement.self, from: JSONSerialization.data(withJSONObject: config))
        try self.init(gameID: WorkerConfiguration.identity.gameID, spec: spec, dataDirectory: dataDirectory,
                      home: URL(fileURLWithPath: home, isDirectory: true), provider: provider, running: running ?? probe.isRunning)
    }
}

struct WorkerSave<Codec: SaveEditorCodec> {
    let service: CoreSaveService
    let editor: CoreSaveEditor<Codec>

    init(dataDirectory: URL, codec: Codec, provider: any SaveProvider = DefaultSaveProvider(),
         running: (() throws -> Bool)? = nil) throws {
        service = try CoreSaveService(dataDirectory: dataDirectory, provider: provider, running: running)
        editor = CoreSaveEditor(service: service, codec: codec)
    }

    func dispatch(_ command: String, params: SaveObject,
                  inspect: ((Codec, Codec.Document, String, Int) throws -> SaveObject)? = nil,
                  detail: ((Codec.Document, String, () throws -> Codec.Document) throws -> SaveObject)? = nil) throws -> SaveObject {
        do {
            if command.hasPrefix("core.save.") { return try service.manage(command, params: params) }
            return try editor.dispatch(command, params: params, inspect: inspect, detail: detail)
        } catch let error as SaveFailure {
            throw WorkerFailure(error.code, error.presentation, diagnostic: error.description,
                                arguments: error.recoveryPath.map { [$0] } ?? [], recoveryPath: error.recoveryPath)
        }
    }
}
