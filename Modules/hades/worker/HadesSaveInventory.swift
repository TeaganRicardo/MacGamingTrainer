import Foundation

extension HadesWorker {
    func saveReply(_ command: String, params: SaveObject) throws -> WorkerReply {
        do {
            if command == "save_editor_inventory" {
                if let snapshot = params["snapshotId"], !(snapshot is NSNull || snapshot is String) {
                    throw WorkerFailure("save_editor_invalid", "hades.saveEditor.error.operationFailed",
                                        diagnostic: "Save Editor snapshot identity must be a string.")
                }
                return WorkerReply(try inventory(snapshotID: params["snapshotId"] as? String))
            }
            return WorkerReply(try saves.manage(command, params: params))
        } catch let error as SaveFailure {
            throw WorkerFailure(error.code, error.presentation, diagnostic: error.description,
                                arguments: error.recoveryPath.map { [$0] } ?? [], recoveryPath: error.recoveryPath)
        }
    }

    /// Only sources come from a backup. Targets always name live physical saves.
    private func inventory(snapshotID: String?) throws -> SaveObject {
        let files = try saves.sourceFiles(snapshotID: snapshotID)
        let sources = HadesSaveProvider.editorFiles(files)
        var defaults: [SaveKey] = []
        for file in files where file.key.relativePath == "activeProfile" {
            let marker: Data
            do { marker = try saves.read(file.key, snapshotID: snapshotID) }
            catch is SaveFailure where snapshotID == nil { continue }
            guard let slot = HadesSaveProvider.activeSlot(marker) else { continue }
            let key = SaveKey(rootID: file.key.rootID, relativePath: "Profile\(slot).sav")
            if sources.contains(where: { $0["rootId"] == key.rootID && $0["relativePath"] == key.relativePath }) {
                defaults.append(key)
            }
        }
        let selected = defaults.count == 1 ? defaults.first?.identity : nil
        return ["sources": sources, "targets": try HadesSaveProvider.editorFiles(saves.resolve()),
                "defaultSource": selected as Any]
    }
}
