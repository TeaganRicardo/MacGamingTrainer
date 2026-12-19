import Foundation
import Observation
import SwiftUI
import TrainerCore

struct DeadCellsWorkshopPreview {
    struct Report: Decodable {
        struct Example: Decodable { let before: String; let after: String }

        let sourcePath: String
        let changed: [String: Int]
        let examples: [String: Example]
    }

    let edits: [String: DeadCellsWorkshopValue]
    let report: Report
}

struct DeadCellsWorkshopReceipt {
    let folder: URL
    let ruleCount: Int
}

@MainActor
@Observable
final class DeadCellsWorkshopWindowState {
    let model: DeadCellsModel
    private(set) var busy = false
    private(set) var catalog: DeadCellsWorkshopCatalog?
    private(set) var preview: DeadCellsWorkshopPreview?
    private(set) var receipt: DeadCellsWorkshopReceipt?
    private(set) var failure: TrainerTextToken?

    init(model: DeadCellsModel) { self.model = model }

    func read(_ source: URL) {
        guard !busy else { return }
        catalog = nil
        preview = nil
        receipt = nil
        perform(.workshopCatalog(source: source), fallback: "deadcells.workshop.readFailed") { result in
            let encoded = try JSONSerialization.data(withJSONObject: result)
            self.catalog = try JSONDecoder().decode(DeadCellsWorkshopCatalog.self, from: encoded)
        }
    }

    func previewEdits(_ source: URL, _ changes: [String: DeadCellsWorkshopValue]) {
        guard !busy else { return }
        preview = nil
        perform(.workshopPreview(source: source, changes: changes.mapValues(\.payload)),
                fallback: "deadcells.workshop.previewFailed") { result in
            let encoded = try JSONSerialization.data(withJSONObject: result)
            let report = try JSONDecoder().decode(DeadCellsWorkshopPreview.Report.self, from: encoded)
            self.preview = DeadCellsWorkshopPreview(edits: changes, report: report)
        }
    }

    func export(_ source: URL, _ folder: URL, _ changes: [String: DeadCellsWorkshopValue]) {
        guard !busy else { return }
        receipt = nil
        perform(.exportWorkshop(source: source, destination: folder, changes: changes.mapValues(\.payload)),
                fallback: "deadcells.workshop.exportFailed") { result in
            guard let path = result["folder"] as? String, let changed = result["changed"] as? [String: Int] else {
                throw CocoaError(.fileReadCorruptFile)
            }
            self.receipt = DeadCellsWorkshopReceipt(folder: URL(fileURLWithPath: path, isDirectory: true),
                                                    ruleCount: changed.count)
        }
    }

    private func perform(_ request: DeadCellsRequest, fallback: String,
                         use: @escaping ([String: Any]) throws -> Void) {
        guard !busy else { return }
        busy = true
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
            isBusy: state.busy, catalog: state.catalog, receipt: state.receipt, preview: state.preview,
            failure: state.failure, onRead: state.read, onPreview: state.previewEdits, onExport: state.export
        )
    }
}
