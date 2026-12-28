import Foundation

struct DeadCellsWorkshop {
    private let rules: [WorkshopRule]
    private let invalid = WorkerFailure("invalid_value", "deadcells.error.invalidValue")

    init(rulesURL: URL) throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        rules = try decoder.decode([WorkshopRule].self, from: Data(contentsOf: rulesURL))
    }

    func catalog(_ params: [String: Any]) throws -> WorkerReply {
        guard let source = params["source"] as? String else { throw invalid }
        if let preview = params["preview"] {
            guard let changes = preview as? [String: Any] else { throw invalid }
            do {
                let (_, applied) = try prepare(source, changes: changes, preview: true)
                return WorkerReply(["sourcePath": source, "changed": applied.mapValues(\.count),
                                    "examples": applied.compactMapValues(\.example)])
            } catch {
                throw WorkerFailure("workshop_preview_failed", "deadcells.workshop.previewFailed",
                                    diagnostic: String(describing: error))
            }
        }
        do {
            let database = try CastleDatabase(DeadCellsPak(URL(fileURLWithPath: source)).read("data.cdb"))
            let offered = try rules.filter(database.hasEffect)
            return WorkerReply(["sourcePath": source, "rules": offered.map(\.row)])
        } catch {
            throw WorkerFailure("workshop_read_failed", "deadcells.workshop.readFailed", diagnostic: String(describing: error))
        }
    }

    func export(_ params: [String: Any]) throws -> WorkerReply {
        guard let source = params["source"] as? String, let destination = params["destination"] as? String,
              let changes = params["changes"] as? [String: Any] else { throw invalid }
        do {
            var directory: ObjCBool = false
            guard destination.hasPrefix("/"), FileManager.default.fileExists(atPath: destination, isDirectory: &directory),
                  directory.boolValue else { throw WorkshopError("Choose an existing folder for the exported mod.") }
            let (database, applied) = try prepare(source, changes: changes, preview: false)
            let folder = try publish(database.encoded(), into: URL(fileURLWithPath: destination))
            return WorkerReply(["folder": folder.path, "changed": applied.mapValues(\.count), "sourcePath": source])
        } catch {
            throw WorkerFailure("workshop_export_failed", "deadcells.workshop.exportFailed", diagnostic: String(describing: error))
        }
    }

    private func prepare(_ source: String, changes: [String: Any], preview: Bool) throws
        -> (CastleDatabase, [String: CastleDatabase.AppliedRule]) {
        guard !changes.isEmpty else { throw WorkshopError("Choose at least one Workshop effect.") }
        var database = try CastleDatabase(DeadCellsPak(URL(fileURLWithPath: source)).read("data.cdb"))
        var applied = [String: CastleDatabase.AppliedRule]()
        for (name, change) in changes {
            guard let rule = rules.first(where: { $0.name == name }) else {
                throw WorkshopError("Unknown Workshop rule \(name).")
            }
            let edit = try database.apply(rule, change: change, preview: preview)
            if edit.count > 0 { applied[name] = edit }
        }
        guard !applied.isEmpty else {
            throw WorkshopError("The selected controls produce no changes for this game database.")
        }
        return (database, applied)
    }

    private func publish(_ data: Data, into destination: URL) throws -> URL {
        try AtomicFilePublication.publishNewDirectory(in: destination, nameTemplate: "Dead Cells Trainer XXXXXX") { stage in
            let archive = stage.appendingPathComponent("res.pak")
            try BackendFiles.write(DeadCellsPak.workshop(database: data), to: archive, exclusive: true)
            let metadata = #"{"name":"Mac Gaming Trainer","category":"Gameplay","visibility":"Private"}"# + "\n"
            try BackendFiles.write(Data(metadata.utf8), to: stage.appendingPathComponent("settings.json"), exclusive: true)
            guard try DeadCellsPak(archive).read("data.cdb") == data else {
                throw WorkshopError("The exported Workshop archive failed verification.")
            }
        }
    }
}
