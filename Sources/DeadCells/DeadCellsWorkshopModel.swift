import Combine
import Foundation
import TrainerCore

@MainActor
final class DeadCellsWorkshopModel: ObservableObject {
    @Published private(set) var catalog: DeadCellsWorkshopCatalog?
    @Published private(set) var draft: [String: DeadCellsValue] = [:]
    @Published private(set) var exportFolder: URL?
    @Published private(set) var error: TrainerTextToken?
    @Published private(set) var busy = false

    private let session: TrainerBackendSession

    init(session: TrainerBackendSession, catalog: DeadCellsWorkshopCatalog?) {
        self.session = session
        self.catalog = catalog
    }

    func load(from archive: URL? = nil) {
        let path = archive?.path ?? catalog?.sourcePath
        let params = path.map { ["sourcePath": $0] } ?? [:]
        send(.workshopCatalog, params: params, operation: "deadcells.mod.read") { [weak self] payload in
            guard let self, let read = DeadCellsReply.decode(DeadCellsWorkshopCatalog.self, from: payload) else { return false }
            if self.catalog?.sourcePath != read.sourcePath {
                self.draft = [:]
                self.exportFolder = nil
            } else {
                let rules = Set(read.rules.map(\.id))
                self.draft = self.draft.filter { rules.contains($0.key) }
            }
            self.catalog = read
            return true
        }
    }

    func change(_ field: DeadCellsField, value: DeadCellsValue) {
        guard !busy, let original = catalog?.rules.first(where: { $0.id == field.id }) else { return }
        draft[field.id] = value.matches(original.value) ? nil : value
    }

    func reset() { if !busy { draft = [:] } }

    func export(to destination: URL) {
        guard let catalog, !draft.isEmpty else { return }
        send(.workshopExport, params: ["sourcePath": catalog.sourcePath, "destination": destination.path,
                                      "changes": draft.mapValues(\.payload)],
             operation: "deadcells.mod.export", announceSuccess: true) { [weak self] payload in
            guard let folder = payload?["folder"] as? String else { return false }
            self?.exportFolder = URL(fileURLWithPath: folder, isDirectory: true)
            return true
        }
    }

    private func send(_ command: DeadCellsCommand, params: [String: Any], operation: String,
                      announceSuccess: Bool = false, accept: @escaping ([String: Any]?) -> Bool) {
        let status = session.currentStatus
        guard !busy, status.backendAvailable, status.protocolCompatible else { return }
        busy = true
        session.send(command.rawValue, params: params, operation: operation, announceSuccess: announceSuccess,
                     timeout: command.timeout, requiresTrustedTarget: false, reply: { [weak self] reply in
            self?.error = accept(reply.result) ? nil : DeadCellsReply.error(reply.failure)
        }, failed: { [weak self] failure in
            self?.error = DeadCellsReply.error(failure)
        }, completion: { [weak self] _ in self?.busy = false })
    }
}
