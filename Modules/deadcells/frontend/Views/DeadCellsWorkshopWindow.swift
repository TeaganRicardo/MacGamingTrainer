import Foundation
import Observation
import SwiftUI
import TrainerCore

@MainActor
@Observable
final class DeadCellsWorkshopWindowState {
    let model: DeadCellsModel
    private(set) var busy = false
    private(set) var catalog: DeadCellsWorkshopCatalog?
    private(set) var receipt: URL?
    private(set) var failure: TrainerTextToken?

    init(model: DeadCellsModel) { self.model = model }

    func read(_ source: URL) {
        catalog = nil
        perform(.workshopCatalog(source: source), fallback: "deadcells.workshop.readFailed") { result in
            let encoded = try JSONSerialization.data(withJSONObject: result)
            self.catalog = try JSONDecoder().decode(DeadCellsWorkshopCatalog.self, from: encoded)
        }
    }

    func export(_ source: URL, _ folder: URL, _ changes: [String: DeadCellsWorkshopValue]) {
        perform(.exportWorkshop(source: source, destination: folder, changes: changes.mapValues(\.payload)),
                fallback: "deadcells.workshop.exportFailed") { result in
            guard let path = result["folder"] as? String else { throw CocoaError(.fileReadCorruptFile) }
            self.receipt = URL(fileURLWithPath: path, isDirectory: true)
        }
    }

    private func perform(_ request: DeadCellsRequest, fallback: String,
                         use: @escaping ([String: Any]) throws -> Void) {
        guard !busy else { return }
        busy = true
        receipt = nil
        failure = nil
        model.send(request, operation: "deadcells.workshop.title", announceSuccess: false,
                   reply: { [weak self] reply in
            guard let self else { return }
            if let problem = reply.failure {
                failure = TrainerTextToken(key: problem.presentation, arguments: problem.presentationArguments)
                return
            }
            do {
                guard reply.success, let result = reply.result else { throw CocoaError(.fileReadCorruptFile) }
                try use(result)
            } catch {
                failure = TrainerTextToken(key: fallback)
            }
        }, completion: { [weak self] success in
            guard let self else { return }
            if !success && failure == nil { failure = TrainerTextToken(key: fallback) }
            busy = false
        })
    }
}

struct DeadCellsWorkshopWindow: View {
    let state: DeadCellsWorkshopWindowState

    var body: some View {
        DeadCellsWorkshopExportView(
            backendReady: state.model.hostActionsEnabled,
            isBusy: state.busy, catalog: state.catalog, receipt: state.receipt,
            failure: state.failure, onRead: state.read, onExport: state.export
        )
    }
}
