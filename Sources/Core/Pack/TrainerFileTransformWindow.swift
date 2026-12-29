import Foundation
import Observation
import SwiftUI

package struct TrainerFileTransformPreview {
    struct Report: Decodable {
        struct Example: Decodable { let before: String; let after: String }

        let sourcePath: String
        let changed: [String: Int]
        let examples: [String: Example]
    }

    package let edits: [String: TrainerFileTransformValue]
    let report: Report
}

package struct TrainerFileTransformReceipt {
    let folder: URL
    package let ruleCount: Int

    /// Finder can be opened much later, after the directory has moved.
    var currentFolder: URL? {
        guard let current = TrainerSavePathValidator.validatedDirectoryURL(for: folder.path, under: folder),
              current.path.utf8.elementsEqual(folder.path.utf8) else { return nil }
        return current
    }
}

extension TrainerPackModel {
    func fileTransformIssue(_ tool: GamePackWorkbench.Management.FileTransform) -> TrainerTextToken? {
        issue(tool.catalog, afterBarrier: true) ?? issue(tool.export, afterBarrier: true)
    }

    func makeFileTransform(_ tool: GamePackWorkbench.Management.FileTransform) -> TrainerFileTransformWindowState {
        TrainerFileTransformWindowState(tool: tool, backendReady: { self.fileTransformIssue(tool) == nil }) { request, reply, completion in
            let (command, params) = request.invocation(tool)
            self.services.session.send(commandName: command, using: self.commands, connected: self.connected,
                params: params, operation: tool.key("title"), announceSuccess: false, reply: reply, completion: completion)
        }
    }
}

package enum TrainerFileTransformRequest {
    case catalog(URL), preview(URL, [String: Any]), export(URL, URL, [String: Any])

    func invocation(_ tool: GamePackWorkbench.Management.FileTransform) -> (String, [String: Any]) {
        switch self {
        case .catalog(let source): (tool.catalog, ["source": source.path])
        case .preview(let source, let changes): (tool.catalog, ["source": source.path, "preview": changes])
        case .export(let source, let destination, let changes):
            (tool.export, ["source": source.path, "destination": destination.path, "changes": changes])
        }
    }
}

@MainActor
@Observable
package final class TrainerFileTransformWindowState {
    package typealias Send = (TrainerFileTransformRequest, @escaping (BackendReply) -> Void, @escaping (Bool) -> Void) -> Void
    let tool: GamePackWorkbench.Management.FileTransform
    let backendReady: () -> Bool
    let send: Send
    package private(set) var busy = false
    package private(set) var catalog: TrainerFileTransformCatalog?
    package private(set) var preview: TrainerFileTransformPreview?
    package private(set) var receipt: TrainerFileTransformReceipt?
    package private(set) var failure: TrainerTextToken?

    package init(tool: GamePackWorkbench.Management.FileTransform, backendReady: @escaping () -> Bool, send: @escaping Send) {
        self.tool = tool
        self.backendReady = backendReady
        self.send = send
    }

    package func read(_ source: URL) {
        guard !busy else { return }
        catalog = nil
        preview = nil
        receipt = nil
        perform(.catalog(source), fallback: tool.key("readFailed")) { result in
            let encoded = try JSONSerialization.data(withJSONObject: result)
            let report = try JSONDecoder().decode(TrainerFileTransformCatalog.self, from: encoded)
            // This is an echo of the selected path, never permission to edit a different file.
            guard report.sourcePath.utf8.elementsEqual(source.path.utf8) else { throw CocoaError(.fileReadCorruptFile) }
            self.catalog = report
        }
    }

    func previewEdits(_ source: URL, _ changes: [String: TrainerFileTransformValue]) {
        guard !busy, catalog?.sourcePath.utf8.elementsEqual(source.path.utf8) == true else { return }
        preview = nil
        perform(.preview(source, changes.mapValues(\.payload)), fallback: tool.key("previewFailed")) { result in
            let encoded = try JSONSerialization.data(withJSONObject: result)
            let report = try JSONDecoder().decode(TrainerFileTransformPreview.Report.self, from: encoded)
            guard report.sourcePath.utf8.elementsEqual(source.path.utf8) else { throw CocoaError(.fileReadCorruptFile) }
            self.preview = TrainerFileTransformPreview(edits: changes, report: report)
        }
    }

    package func export(_ source: URL, _ folder: URL, _ changes: [String: TrainerFileTransformValue]) {
        guard !busy, catalog?.sourcePath.utf8.elementsEqual(source.path.utf8) == true else { return }
        receipt = nil
        let destination = folder.standardizedFileURL.resolvingSymlinksInPath().standardizedFileURL
        perform(.export(source, folder, changes.mapValues(\.payload)), fallback: tool.key("exportFailed")) { result in
            guard let echoed = result["sourcePath"] as? String, echoed.utf8.elementsEqual(source.path.utf8),
                  let path = result["folder"] as? String, path.hasPrefix("/"), !path.utf8.contains(0),
                  destination.resolvingSymlinksInPath().standardizedFileURL.path.utf8.elementsEqual(destination.path.utf8),
                  let output = TrainerSavePathValidator.validatedDirectoryURL(for: path, under: destination),
                  let changed = result["changed"] as? [String: Int] else {
                throw CocoaError(.fileReadCorruptFile)
            }
            self.receipt = TrainerFileTransformReceipt(folder: output, ruleCount: changed.count)
        }
    }

    private func perform(_ request: TrainerFileTransformRequest, fallback: String,
                         use: @escaping ([String: Any]) throws -> Void) {
        guard !busy else { return }
        busy = true
        failure = nil
        send(request, { [weak self] reply in
            guard let self else { return }
            if let problem = reply.failure {
                failure = TrainerTextToken(key: problem.presentation, arguments: problem.presentationArguments)
                return
            }
            do {
                guard reply.success, reply.isForCurrentTarget, let result = reply.result else { throw CocoaError(.fileReadCorruptFile) }
                try use(result)
            } catch {
                failure = TrainerTextToken(key: fallback)
            }
        }, { [weak self] success in
            guard let self else { return }
            if !success && failure == nil { failure = TrainerTextToken(key: fallback) }
            busy = false
        })
    }
}

package struct TrainerFileTransformWindow: View {
    package init(state: TrainerFileTransformWindowState) { self.state = state }
    let state: TrainerFileTransformWindowState

    package var body: some View {
        TrainerFileTransformEditor(tool: state.tool,
            backendReady: state.backendReady(),
            isBusy: state.busy, catalog: state.catalog, receipt: state.receipt, preview: state.preview,
            failure: state.failure, onRead: state.read, onPreview: state.previewEdits, onExport: state.export
        )
    }
}
