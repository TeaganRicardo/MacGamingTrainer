import AppKit
import CoreFoundation
import Foundation
import UniformTypeIdentifiers

package struct TrainerDiagnosticCheck: Identifiable, Equatable {
    package let id: String
    package let name: TrainerTextToken
    package let status: TrainerDiagnosticStatus
    package var ok: Bool { status == .passed }
    package let detail: TrainerTextToken
    package let namePresentation: BackendDiagnosticPresentation?
    package let detailPresentation: BackendDiagnosticPresentation?

    package init(
        id: String, name: TrainerTextToken, ok: Bool, detail: TrainerTextToken, status: TrainerDiagnosticStatus? = nil,
        namePresentation: BackendDiagnosticPresentation? = nil, detailPresentation: BackendDiagnosticPresentation? = nil
    ) {
        self.id = id
        self.namePresentation = namePresentation?.token == nil ? nil : namePresentation
        self.detailPresentation = detailPresentation?.token == nil ? nil : detailPresentation
        self.name = name
        self.status = status ?? (ok ? .passed : .failed)
        self.detail = detail
    }

    package init(
        name: String,
        nameArguments: [String] = [],
        ok: Bool,
        detail: String,
        detailArguments: [String] = []
    ) {
        self.init(
            id: ([name] + nameArguments).joined(separator: ":"),
            name: TrainerTextToken(key: name, arguments: nameArguments),
            ok: ok,
            detail: TrainerTextToken(key: detail, arguments: detailArguments)
        )
    }

    package init?(wire row: BackendDiagnosticCheck) {
        guard !row.name.isEmpty else { return nil }
        let labels = row.nameArguments ?? []
        self.init(
            id: row.id.isEmpty ? ([row.name] + labels).joined(separator: ":") : row.id,
            name: TrainerTextToken(key: row.name, arguments: labels),
            ok: row.ok,
            detail: TrainerTextToken(key: row.detail, arguments: row.detailArguments ?? []),
            status: row.status.flatMap(TrainerDiagnosticStatus.init(rawValue:)),
            namePresentation: row.namePresentation, detailPresentation: row.detailPresentation
        )
    }

    package static func decode(_ row: [String: Any]) -> TrainerDiagnosticCheck? {
        guard let name = row["name"] as? String, !name.isEmpty else { return nil }
        let nameArguments = (row["nameArguments"] as? [Any])?.map { String(describing: $0) } ?? []
        let detailKey = row["detail"] as? String ?? row["detail"].map { String(describing: $0) } ?? ""
        let detailArguments = (row["detailArguments"] as? [Any])?.map { String(describing: $0) } ?? []
        let id = (row["id"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            ?? ([name] + nameArguments).joined(separator: ":")
        return TrainerDiagnosticCheck(
            id: id,
            name: TrainerTextToken(key: name, arguments: nameArguments),
            ok: row["ok"] as? Bool ?? false,
            detail: TrainerTextToken(key: detailKey, arguments: detailArguments),
            status: (row["status"] as? String).flatMap(TrainerDiagnosticStatus.init(rawValue:)),
            namePresentation: BackendDiagnosticPresentation.decode(row["namePresentation"]),
            detailPresentation: BackendDiagnosticPresentation.decode(row["detailPresentation"])
        )
    }
}

private extension BackendDiagnosticPresentation {
    static func decode(_ raw: Any?) -> Self? {
        guard let raw = raw as? [String: Any], let data = try? JSONSerialization.data(withJSONObject: raw) else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }

    var token: TrainerTextToken? {
        guard !key.isEmpty else { return nil }
        let values = arguments.compactMap { argument -> String? in
            switch argument.kind {
            case "text", "localized": return argument.text
            case "factor": return argument.number.flatMap { $0.isFinite ? TrainerPercentField.gameSpeed.display($0) : nil }
            default: return nil
            }
        }
        guard values.count == arguments.count else { return nil }
        return .init(key: key, arguments: values)
    }
}

extension TrainerDiagnosticCheck {
    @MainActor func renderedName(using localization: TrainerLocalizationStore) -> String {
        render(name, presentation: namePresentation, localization: localization)
    }
    @MainActor func renderedDetail(using localization: TrainerLocalizationStore) -> String {
        render(detail, presentation: detailPresentation, localization: localization)
    }
    @MainActor private func render(_ token: TrainerTextToken, presentation: BackendDiagnosticPresentation?,
                                   localization: TrainerLocalizationStore) -> String {
        guard let presentation, let rendered = presentation.token else { return localization.string(token) }
        let arguments = zip(rendered.arguments, presentation.arguments).map { value, argument in
            argument.kind == "localized" ? localization.string(value) : value
        }
        return localization.string(rendered.key, arguments: arguments)
    }
}

/// Normalize only the report envelope. Legacy Worker reports may be flat or
/// nested without a schema field. Their contents remain opaque and untouched.
package enum TrainerDiagnosticReport {
    package static func extract(from payload: [String: Any]) -> [String: Any]? {
        if let nested = payload["diagnostics"] {
            guard let report = nested as? [String: Any], report["checks"] is [[String: Any]] else { return nil }
            return report
        }
        return payload["checks"] is [[String: Any]] ? payload : nil
    }
    /// Only unversioned reports use a module's compatibility bridge.
    /// Unknown/malformed versioned reports retain their raw checks rather
    /// than being reinterpreted as an older report.
    package static func isLegacy(_ report: [String: Any]?) -> Bool { report?["schemaVersion"] == nil }

    package static func isCanonical(_ report: [String: Any]?) -> Bool {
        guard let version = report?["schemaVersion"] as? NSNumber,
              CFGetTypeID(version) != CFBooleanGetTypeID() else { return false }
        return version.doubleValue == 1
    }
}

package enum TrainerDiagnosticsExportOutcome: Equatable {
    case saved, cancelled, failed
}

/// Host-owned log access, retention cleanup, and diagnostic report export.
///
/// The Host reads only its own `TrainerLogSink` session bundle or fallback
/// log file and serializes module-supplied read-only check/state payloads into
/// one JSON report, keeping module Workers independent of Host log layout.
@MainActor
package final class TrainerDiagnosticsService {
    package typealias ExportSaveHandler = @MainActor (
        Data,
        String,
        @escaping @MainActor (TrainerDiagnosticsExportOutcome) -> Void
    ) -> Void

    package let descriptor: GameModuleDescriptor
    package let session: TrainerBackendSession
    package let logSink: TrainerLogSink
    package let feedback: TrainerFeedbackCenter
    private let defaultFilename: String

    package init(
        descriptor: GameModuleDescriptor,
        session: TrainerBackendSession,
        logSink: TrainerLogSink,
        feedback: TrainerFeedbackCenter
    ) {
        self.descriptor = descriptor
        self.session = session
        self.logSink = logSink
        self.feedback = feedback
        self.defaultFilename = Self.defaultExportFilename(for: descriptor.displayName)
    }

    package func openLog() {
        session.flushDiagnostics()
        logSink.flush()
        NSWorkspace.shared.open(logSink.currentSessionURL() ?? logSink.currentLogURL())
    }

    package func openLogHistory() {
        do {
            logSink.flush()
            try FileManager.default.createDirectory(at: logSink.historyURL, withIntermediateDirectories: true)
            NSWorkspace.shared.open(logSink.historyURL)
        } catch {
            feedback.present(TrainerTextToken(key: "host.error.logOpen"), tone: .warning)
        }
    }

    package func clearCompletedLogs() {
        let cleared = logSink.clearCompletedSessions()
        feedback.present(
            TrainerTextToken(key: cleared ? "host.logs.cleared" : "host.logs.clearFailed"),
            tone: cleared ? .success : .warning
        )
    }

    package func buildExportData(
        report: [String: Any], expectedTarget: (running: Bool, pid: Int?)? = nil
    ) throws -> Data {
        session.flushDiagnostics()
        var payload = report
        // The exporter identity belongs to this App, even if a log session
        // started under another build. Keep that original manifest intact.
        payload["appIdentity"] = logSink.appIdentity.jsonObject
        payload["workerIdentity"] = nil
        if let version = TrainerAppBuildIdentity.token(report["backendVersion"]) {
            var worker: [String: Any] = ["backendVersion": version]
            if let gameID = report["gameID"] as? String { worker["gameID"] = gameID }
            for key in ["protocolVersion", "moduleProtocolVersion"] {
                worker[key] = report[key] as? Int
            }
            payload["workerIdentity"] = worker
        }
        if let target = expectedTarget {
            var hostObservation: [String: Any] = ["running": target.running]
            hostObservation["pid"] = target.pid
            payload["hostObservation"] = hostObservation
            let state = report["state"] as? [String: Any] ?? report
            // Older support reports expose these fields at the top level.
            // The Worker supplies the connection evidence; OS presence belongs to the Host.
            if let liveAvailable = state["liveAvailable"] as? Bool,
               let workerConnected = state["connected"] as? Bool {
                let connected = target.running && workerConnected
                payload["gameRunning"] = target.running
                payload["connected"] = connected
                payload["liveControlsAvailable"] = connected && liveAvailable
            }
        }
        let snapshot = logSink.exportSnapshot(expectedTarget: expectedTarget)
        payload["logs"] = snapshot.logs
        if !snapshot.warnings.isEmpty { payload["logWarnings"] = snapshot.warnings }
        if payload["gameID"] == nil { payload["gameID"] = descriptor.id }
        if payload["generatedAt"] == nil {
            let formatter = ISO8601DateFormatter()
            payload["generatedAt"] = formatter.string(from: Date())
        }
        return try JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys])
    }

    package func exportReport(
        _ report: [String: Any],
        defaultFilename: String? = nil,
        expectedTarget: (running: Bool, pid: Int?)? = nil,
        saveHandler: ExportSaveHandler? = nil
    ) {
        do {
            let data = try buildExportData(report: report, expectedTarget: expectedTarget)
            let filename = defaultFilename ?? self.defaultFilename
            let handler = saveHandler ?? Self.defaultSaveHandler
            handler(data, filename) { [feedback] outcome in
                switch outcome {
                case .saved:
                    feedback.present(TrainerTextToken(key: "host.backend.notice.completed"), tone: .success)
                case .failed:
                    feedback.present(TrainerTextToken(key: "host.error.diagnosticsExport"), tone: .warning)
                case .cancelled:
                    break
                }
            }
        } catch {
            feedback.present(TrainerTextToken(key: "host.error.diagnosticsExport"), tone: .warning)
        }
    }

    private static func defaultExportFilename(for displayName: String) -> String {
        let trimmed = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let sanitized = trimmed
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
        let prefix = sanitized.isEmpty ? "Trainer" : sanitized
        return "\(prefix)-Diagnostics.json"
    }

    @MainActor
    private static let defaultSaveHandler: ExportSaveHandler = { data, filename, completion in
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = filename
        panel.begin { response in
            guard response == .OK, let url = panel.url else {
                completion(.cancelled)
                return
            }
            do {
                try data.write(to: url, options: .atomic)
                completion(.saved)
            } catch {
                completion(.failed)
            }
        }
    }
}
