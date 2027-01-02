import AppKit
import Combine
import Foundation
import SwiftUI
import Synchronization

@MainActor
final class StubModuleModel: TrainerHostModel, ObservableObject {
    var connected = false
    var connectionStatus: TrainerConnectionStatus { .module(.init(key: "stub.status")) }
    var connectionDetailText: TrainerTextToken { TrainerTextToken(key: "stub.detail") }
    var hostActionsEnabled: Bool { true }
    @Published var hostIssues: [TrainerCurrentIssue] = []
    var hostCurrentIssues: [TrainerCurrentIssue] { hostIssues }

    let services: TrainerModuleServices

    init(services: TrainerModuleServices) {
        self.services = services
    }

    func connectFromHost(reason: TrainerHostConnectReason) {}
    func disconnectFromHost() {}
    func refreshFromHost() {}
}

struct StubModule: FixtureWorkbench {
    @MainActor static func offlinePack() -> TrainerPackModel {
        let root = FileManager.default.temporaryDirectory
        let process = BackendProcess(executableURL: root.appendingPathComponent("missing-worker"))
        let services = TrainerModuleServices(
            descriptor: descriptor,
            session: TrainerBackendSession(client: BackendClient(process: process)),
            logSink: TrainerLogSink(gameID: "stub", homeDirectory: root),
            targetObservation: TrainerTargetObservation(isRunning: false, launchGeneration: 0)
        )
        let declaration = #"""
        {"workbenchVersion":1,"session":{"refresh":{"command":"status"}},
         "sections":[{"id":"values","title":"stub.values","icon":"chart","groups":[{"kind":"rows","rows":[
           {"kind":"toggle","id":"enabled","title":"stub.enabled","icon":"shield","shortcut":true,
            "action":{"command":"set_enabled","valueParam":"value"}},
           {"kind":"action","id":"pick","title":"stub.pick","icon":"gift","button":"stub.add","shortcut":true,
            "inputs":[{"kind":"choice","id":"item","title":"stub.item","param":"item"}],"action":{"command":"apply"}}
         ]}]}]}
        """#
        return TrainerPackModel(workbench: try! JSONDecoder().decode(GamePackWorkbench.self, from: Data(declaration.utf8)),
                                commands: try! TrainerCommandAdmissionTable(packCommands: []),
                                services: services)
    }

    static let descriptor = GameModuleDescriptor(
        id: "stub",
        displayName: "Stub Game",
        targetProcessName: "StubProcess",
        targetBundleIdentifier: "com.example.stub",
        expectedHostProtocolVersion: 6,
        expectedModuleProtocolVersion: 1,
        supportsSaveManagement: false
    )
    static let presentation = TrainerGamePresentation()
    static let presentationKeyPrefix = "stub."
    @MainActor static func makeModel(services: TrainerModuleServices) -> StubModuleModel { StubModuleModel(services: services) }
    @MainActor static func makeContent(model: StubModuleModel) -> some View { EmptyView() }
    static func presentationText(key: String, arguments: [String], language: TrainerPresentationLanguage) -> String {
        key
    }
}

@MainActor
struct HostFeedbackDiagnosticsTest {
    static func main() throws {
        if CommandLine.arguments.dropFirst() == ["--wait-before-build-identity"] {
            // The owner replaces the bundle at this path before the first read.
            // Use raw stdout so the handshake cannot be stuck in a stdio buffer.
            FileHandle.standardOutput.write(Data("ready\n".utf8))
            precondition(readLine() == "continue")
        }
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("mgt-host-feedback-diag-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let gameLogDir = tempRoot.appendingPathComponent("stub-logs")
        let logSink = TrainerLogSink(gameID: "stub", homeDirectory: tempRoot)
        let missingScript = tempRoot.appendingPathComponent("missing-backend.py")
        func missingSession() -> TrainerBackendSession {
            TrainerBackendSession(client: BackendClient(process: BackendProcess(executableURL: missingScript)))
        }
        let session = missingSession()
        let context = FixtureGameContext<StubModule>(
            session: session,
            backendScriptURL: missingScript,
            logSink: logSink
        )
        defer { session.stop(suppressTerminationError: true) }

        // 1. Observable backend status on TrainerModuleServices without manual observeStatus bridges.
        let services: TrainerModuleServices = context.services
        precondition(services.backendStatus.isStartFailure, "missing script startup failure must already be reflected on services")
        precondition(
            context.feedback.notice?.text.key == "host.backend.error.startFailed"
                && context.feedback.notice?.tone == .warning,
            "TrainerFeedbackCenter must present backend startup failures automatically"
        )
        precondition(
            context.feedback.currentIssues.contains { $0.id == "backend" && $0.text.key == "host.backend.error.startFailed" },
            "TrainerFeedbackCenter must expose backend error in currentIssues"
        )

        let isolatedSession = missingSession()
        let isolatedServices = TrainerModuleServices(
            descriptor: StubModule.descriptor,
            session: isolatedSession,
            logSink: logSink,
            targetObservation: TrainerTargetObservation(isRunning: false, launchGeneration: 0, processIdentifier: nil)
        )
        var publishedStatuses: [TrainerBackendStatus] = []
        let statusSub = isolatedServices.$backendStatus.sink { publishedStatuses.append($0) }
        precondition(!isolatedServices.backendStatus.isStartFailure, "fresh session status must not be start failure")
        do {
            try isolatedSession.start(
                descriptor: StubModule.descriptor,
                backendScriptURL: missingScript,
                applyPayload: { _ in },
                resetGameState: {},
                log: { _ in },
                backendLog: nil
            )
        } catch {
            // Expected startup error.
        }
        precondition(isolatedServices.backendStatus.isStartFailure, "services must expose startup failure cleanly")
        precondition(publishedStatuses.contains(where: \.isStartFailure), "observable backendStatus must publish updates")
        precondition(
            isolatedServices.feedback.notice?.text.key == "host.backend.error.startFailed",
            "standalone TrainerModuleServices must wire feedback center notifications"
        )

        // 2. Notice dismiss / stale-ID rejection / module issue merging & details flow.
        let startNoticeID = context.feedback.notice!.id
        context.feedback.dismiss(UUID())
        precondition(context.feedback.notice?.id == startNoticeID, "mismatched dismiss UUID must not clear notice")
        context.feedback.dismiss(startNoticeID)
        precondition(context.feedback.notice == nil, "matching dismiss UUID must clear notice")

        context.feedback.showDetails(for: UUID())
        precondition(!context.feedback.detailsPresented, "stale notice ID must not open details")

        context.model.hostIssues = [
            TrainerCurrentIssue(id: "runtime.sample", text: TrainerTextToken(key: "stub.runtimeError")),
        ]
        context.feedback.present(TrainerTextToken(key: "stub.oneShot"), tone: .warning)
        let activeID = context.feedback.notice!.id
        context.feedback.showDetails(for: activeID)
        precondition(
            context.feedback.detailsPresented && context.feedback.detailsNoticeID == activeID,
            "active notice must open feedback details when issues exist"
        )
        let issueIDs = Set(context.feedback.currentIssues.map(\.id))
        precondition(issueIDs == Set(["runtime.sample", "backend"]), "expected merged module + backend issues, got \(issueIDs)")
        // Core's own words for a module's issue still stand for the same failure in the module's words.
        let sampled = context.model.hostIssues
        context.model.hostIssues = [
            TrainerCurrentIssue(id: "runtime.sample", text: TrainerTextToken(key: "stub.runtimeError"),
                                replacedKey: "host.backend.error.startFailed"),
        ]
        precondition(context.feedback.currentIssues.map(\.id) == ["runtime.sample"], "one failure was shown twice")
        context.model.hostIssues = sampled
        context.feedback.closeDetails()
        precondition(!context.feedback.detailsPresented && context.feedback.detailsNoticeID == nil)

        // Resolving observed module issues without backend status change still notifies and retires details.
        let cleanSession = missingSession()
        defer { cleanSession.stop(suppressTerminationError: true) }
        let cleanServices = TrainerModuleServices(
            descriptor: StubModule.descriptor,
            session: cleanSession,
            logSink: logSink,
            targetObservation: TrainerTargetObservation(isRunning: false, launchGeneration: 0, processIdentifier: nil)
        )
        let cleanModel = StubModuleModel(services: cleanServices)
        // The sidebar below the sections follows the issues, never a toast.
        func sidebarChange() -> () -> Bool {
            let told = Mutex(false)
            withObservationTracking {
                _ = TrainerHostSidebarSectionStack(feedback: cleanServices.feedback, diagnostics: cleanServices.diagnostics) { EmptyView() }.body
            } onChange: { told.withLock { $0 = true } }
            return { told.withLock { $0 } }
        }
        cleanServices.feedback.setIssueProvider(observing: cleanModel) { [weak cleanModel] in
            cleanModel?.hostCurrentIssues ?? []
        }
        let issueAppeared = sidebarChange()
        cleanServices.feedback.present("stub.oneShot", tone: .success)
        cleanServices.feedback.clearNotice()
        cleanServices.feedback.present("stub.oneShot", tone: .information)
        cleanServices.feedback.syncCurrentIssues()
        precondition(cleanServices.feedback.notice != nil && !issueAppeared(), "a toast redrew the sidebar")
        cleanModel.hostIssues = [
            TrainerCurrentIssue(id: "runtime.clean", text: TrainerTextToken(key: "stub.runtimeError")),
        ]
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        precondition(issueAppeared(), "a new module issue must reach the sidebar")
        let issueCleared = sidebarChange()
        cleanServices.feedback.showDetails()
        precondition(cleanServices.feedback.detailsPresented, "clean module issue should open details")
        precondition(!issueCleared(), "opening the details redrew the sidebar sections")
        cleanModel.hostIssues = []
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        precondition(
            !cleanServices.feedback.detailsPresented && issueCleared(),
            "resolving observed module issues must reach the sidebar and retire details"
        )

        // Core must expose target admission even for modules without their own
        // Current Issues provider, and retain it across a successful read.
        let plainStatus = TrainerBackendStatus()
        let admissionFeedback = TrainerFeedbackCenter(initialStatus: plainStatus)
        var locked = plainStatus
        locked.requiresTargetRestart = true
        locked.targetOwnershipIssue = .init(key: "host.liveSession.occupied")
        let restartToken = TrainerTextToken(key: "host.backend.admission.targetRestartRequired")
        admissionFeedback.receiveBackendStatus(previous: plainStatus, current: locked)
        precondition(Set(admissionFeedback.currentIssues.map(\.id)) == ["target-restart", "target-ownership"])
        admissionFeedback.setIssueProvider { [.init(id: "legacy-restart", text: restartToken)] }
        precondition(admissionFeedback.currentIssues.filter { $0.text == restartToken }.map(\.id) == ["target-restart"],
                     "Core and module projected duplicate target blockers")
        admissionFeedback.showDetails()
        var readSucceeded = locked
        readSucceeded.notice = "host.backend.notice.completed"
        admissionFeedback.receiveBackendStatus(previous: locked, current: readSucceeded)
        precondition(admissionFeedback.detailsPresented && admissionFeedback.currentIssues.count == 2,
                     "read-only success erased the current admission issues")
        admissionFeedback.setIssueProvider { [] }
        admissionFeedback.receiveBackendStatus(previous: readSucceeded, current: plainStatus)
        precondition(admissionFeedback.currentIssues.isEmpty && !admissionFeedback.detailsPresented,
                     "resolved target blockers remained in Current Issues")

        // A module already presented a known one-shot receipt, so its trailing
        // generic error is not a persistent blocker. A different subsequent
        // failure (even with the same text) and a lost outcome stay visible.
        admissionFeedback.present("stub.actionFailed", tone: .warning)
        admissionFeedback.suppressNextStatus(error: true, transientError: true)
        var refused = plainStatus
        refused.errorCode = "failed"
        refused.error = "stub.actionFailed"
        admissionFeedback.receiveBackendStatus(previous: plainStatus, current: refused)
        precondition(admissionFeedback.currentIssues.isEmpty && admissionFeedback.notice?.text.key == "stub.actionFailed")
        var busy = plainStatus
        busy.busy = true
        admissionFeedback.receiveBackendStatus(previous: refused, current: busy)
        admissionFeedback.receiveBackendStatus(previous: busy, current: refused)
        precondition(admissionFeedback.currentIssues.map(\.id) == ["backend"], "later failure inherited suppressed receipt")
        admissionFeedback.receiveBackendStatus(previous: refused, current: busy)
        admissionFeedback.suppressNextStatus(error: true, transientError: true)
        var unknown = refused
        unknown.errorCode = "outcome_unknown"
        unknown.requiresTargetRestart = true
        admissionFeedback.receiveBackendStatus(previous: busy, current: unknown)
        precondition(Set(admissionFeedback.currentIssues.map(\.id)) == ["target-restart", "backend"],
                     "ephemeral feedback hid an unresolved runtime outcome")

        // 3. Host-rendered feedback overlay renders directly via TrainerHostView without Module.makeFeedback.
        _ = context.content
        _ = gameLogDir

        // 4. TrainerDiagnosticsService owns log clear + single Swift JSON export scoped to LogSink.
        logSink.append("host line for export", source: "HOST")
        logSink.targetLifetimeChanged(running: true, identity: .init(
            processName: "StubProcess",
            bundleIdentifier: "com.example.stub",
            processIdentifier: 4242
        ))
        logSink.append("session runtime line", source: "RUNTIME")
        logSink.flush()

        let report: [String: Any] = [
            "appIdentity": ["sourceRevision": "not the Host identity"],
            "backendVersion": "9.8-worker",
            "protocolVersion": 6,
            "moduleProtocolVersion": 34,
            "checks": [
                ["name": "stub.diagnostics.check", "nameArguments": ["arg1"], "ok": true, "detail": "ok"],
            ],
            "state": ["connected": false],
        ]
        var exportedData: Data?
        var exportedFilename: String?
        let diagnostics = context.diagnostics
        // The Worker declares rendering without exposing any game-specific
        // formatter to the Host. Keep raw evidence for the support export.
        let rawCheck: [String: Any] = ["id": "speed", "name": "stub.speed", "ok": true,
            "detail": "stub.raw", "detailArguments": ["1.125", "stub.running"],
            "detailPresentation": ["key": "stub.formatted", "arguments": [
                ["kind": "factor", "number": 1.125], ["kind": "localized", "text": "stub.running"],
            ]]]
        let canonical: [String: Any] = ["schemaVersion": 1, "checks": [rawCheck], "state": ["connected": false]]
        let envelope: [String: Any] = ["diagnostics": canonical, "connected": false]
        precondition(TrainerDiagnosticReport.isCanonical(TrainerDiagnosticReport.extract(from: envelope)))
        precondition(TrainerDiagnosticReport.extract(from: report)?["backendVersion"] as? String == "9.8-worker")
        precondition(TrainerDiagnosticReport.extract(from: ["diagnostics": NSNull(), "checks": [rawCheck]]) == nil)
        let locale = TrainerLocalizationStore(defaults: InMemoryDefaults())
        locale.registerModulePresentation(prefix: "stub.") { key, arguments, language in
            if key == "stub.running" { return language == .en ? "Running" : "运行中" }
            if key == "stub.formatted" { return arguments.joined(separator: " · ") }
            return key
        }
        let encoded = try JSONSerialization.data(withJSONObject: envelope)
        let summary = try JSONDecoder().decode(BackendDiagnosticSummary.self, from: encoded)
        let projectedCheck = TrainerDiagnosticCheck(wire: summary.checks[0])!
        precondition(projectedCheck.detail.arguments == ["1.125", "stub.running"], "raw diagnostic evidence changed")
        for (language, expected) in [(TrainerPresentationLanguage.en, "112.5% · Running"), (.zhCN, "112.5% · 运行中")] {
            locale.language = language
            precondition(TrainerDiagnosticEntry(check: projectedCheck, localization: locale).detail == expected)
            let fallback = TrainerDiagnosticCheck.decode(rawCheck)!
            precondition(TrainerDiagnosticEntry(check: fallback, localization: locale).detail == expected)
        }
        var legacyFlat = report
        var legacyCheck = rawCheck
        legacyCheck.removeValue(forKey: "detailPresentation")
        legacyFlat["checks"] = [legacyCheck]
        let flat = try JSONDecoder().decode(BackendDiagnosticSummary.self, from: JSONSerialization.data(withJSONObject: legacyFlat))
        precondition(flat.checks.count == 1 && flat.checks[0].detailPresentation == nil, "legacy flat report refused")
        precondition(TrainerDiagnosticCheck.decode((report["checks"] as! [[String: Any]])[0]) != nil,
                     "legacy check without explicit ID refused")
        precondition(!TrainerDiagnosticReport.isCanonical(["schemaVersion": true]))
        precondition(!TrainerDiagnosticReport.isLegacy(["schemaVersion": true]))
        precondition(!TrainerDiagnosticReport.isLegacy(["schemaVersion": 2]))
        precondition(!TrainerDiagnosticReport.isCanonical(["schemaVersion": 2]))
        precondition(TrainerDiagnosticReport.isLegacy(report))
        var invalidCheck = rawCheck
        invalidCheck["detailPresentation"] = ["key": "stub.formatted", "arguments": [["kind": "unknown", "text": "ignored"]]]
        precondition(TrainerDiagnosticCheck.decode(invalidCheck)?.detailPresentation == nil,
                     "unknown rendering instruction should use raw fallback")
        invalidCheck["detailPresentation"] = ["key": "stub.formatted", "arguments": [["kind": "factor", "number": true]]]
        precondition(TrainerDiagnosticCheck.decode(invalidCheck)?.detailPresentation == nil,
                     "boolean should not decode as a diagnostic factor")
        let invalidWire = try JSONDecoder().decode(BackendDiagnosticCheck.self, from: JSONSerialization.data(withJSONObject: invalidCheck))
        precondition(invalidWire.detailPresentation == nil && invalidWire.detail == "stub.raw",
                     "invalid advisory presentation should preserve the wire check")
        let legacyMissingID = try JSONDecoder().decode(BackendDiagnosticSummary.self, from: JSONSerialization.data(withJSONObject: report))
        precondition(TrainerDiagnosticCheck(wire: legacyMissingID.checks[0])?.id == "stub.diagnostics.check:arg1")
        let typedExport = try diagnostics.buildExportData(report: canonical)
        let typedJSON = try JSONSerialization.jsonObject(with: typedExport) as! [String: Any]
        precondition(NSDictionary(dictionary: (typedJSON["checks"] as! [[String: Any]])[0]) == NSDictionary(dictionary: rawCheck),
                     "typed presentation changed raw export")
        diagnostics.exportReport(report, defaultFilename: "Stub-Diagnostics.json") { data, filename, done in
            exportedData = data
            exportedFilename = filename
            done(.saved)
        }
        precondition(exportedFilename == "Stub-Diagnostics.json", "unexpected export filename")
        let exportedJSON = try JSONSerialization.jsonObject(with: exportedData!) as! [String: Any]
        let appIdentity = exportedJSON["appIdentity"] as! [String: Any]
        let workerIdentity = exportedJSON["workerIdentity"] as! [String: Any]
        precondition(workerIdentity["backendVersion"] as? String == "9.8-worker")
        precondition(workerIdentity["moduleProtocolVersion"] as? Int == 34)
        precondition(workerIdentity["sourceRevision"] == nil)
        let logs = exportedJSON["logs"] as! [String: String]
        let manifest = try JSONSerialization.jsonObject(with: Data(logs["manifest.json"]!.utf8)) as! [String: Any]
        precondition(NSDictionary(dictionary: appIdentity) == NSDictionary(dictionary: manifest["appIdentity"] as! [String: Any]))
        precondition(manifest["appVersion"] as? String == appIdentity["version"] as? String)
        precondition(manifest["appBuild"] as? String == appIdentity["build"] as? String)
        for (label, key) in [("appCDHash", "codeDirectoryHash"), ("appOrigin", "origin"), ("appRevision", "sourceRevision"),
                             ("appSourceState", "sourceState"), ("appSelection", "productSelection")] {
            precondition(logs["host.log"]!.contains("\(label)=\(appIdentity[key] as! String)"))
        }
        let identityData = try JSONSerialization.data(withJSONObject: appIdentity, options: [.sortedKeys])
        print("appIdentity: " + String(decoding: identityData, as: UTF8.self))
        precondition(logs["host.log"]?.isEmpty == false && logs["runtime.log"]?.contains("session runtime line") == true,
                     "Host export must bundle active TrainerLogSink session streams")
        let unmatched = try diagnostics.buildExportData(report: report, expectedTarget: (true, 4243))
        let unmatchedJSON = try JSONSerialization.jsonObject(with: unmatched) as! [String: Any]
        precondition((unmatchedJSON["logs"] as? [String: String])?.isEmpty == true
                     && (unmatchedJSON["logWarnings"] as? [String: String])?["scope"] == "target_log_unavailable"
                     && (unmatchedJSON["checks"] as? [[String: Any]])?.count == 1,
                     "export mixed a confirmed report with a different persisted log scope")
        let exportedChecks = exportedJSON["checks"] as! [[String: Any]]
        precondition((exportedChecks.first?["name"] as? String) == "stub.diagnostics.check")
        precondition(context.feedback.notice?.text.key == "host.backend.notice.completed" && context.feedback.notice?.tone == .success,
                     "Host diagnostics export completion must present success feedback")

        // Damaged or replaced stream attachments cannot leak files outside the
        // selected log bundle or prevent the healthy report from being saved.
        let bundle = logSink.currentSessionURL()!
        let outside = tempRoot.appendingPathComponent("outside-secret.txt")
        try "outside private marker".write(to: outside, atomically: true, encoding: .utf8)
        let backendLog = bundle.appendingPathComponent("backend.log")
        try FileManager.default.removeItem(at: backendLog)
        try FileManager.default.createSymbolicLink(at: backendLog, withDestinationURL: outside)
        let runtimeLog = bundle.appendingPathComponent("runtime.log")
        try Data([0x61, 0xff, 0x62]).write(to: runtimeLog)
        let partialData = try diagnostics.buildExportData(report: report)
        let partialJSON = try JSONSerialization.jsonObject(with: partialData) as! [String: Any]
        let partialLogs = partialJSON["logs"] as! [String: String]
        let partialWarnings = partialJSON["logWarnings"] as! [String: String]
        precondition(partialLogs["backend.log"] == nil && partialWarnings["backend.log"] != nil,
                     "symlink attachment escaped the owned log scope")
        precondition(partialLogs["host.log"]?.isEmpty == false && partialLogs["runtime.log"] == "a\u{fffd}b",
                     "damaged stream discarded the healthy or recoverable log text")
        precondition(partialWarnings["runtime.log"] == "invalid_utf8")
        precondition(!String(decoding: partialData, as: UTF8.self).contains("outside private marker"))
        precondition((partialJSON["checks"] as? [[String: Any]])?.count == 1)
        try FileManager.default.removeItem(at: backendLog)
        try FileManager.default.createDirectory(at: backendLog, withIntermediateDirectories: false)
        let nonregularData = try diagnostics.buildExportData(report: report)
        let nonregularJSON = try JSONSerialization.jsonObject(with: nonregularData) as! [String: Any]
        precondition((nonregularJSON["logs"] as! [String: String])["backend.log"] == nil)
        precondition((nonregularJSON["logWarnings"] as! [String: String])["backend.log"] == "not_regular_file")

        context.feedback.clearNotice()
        diagnostics.exportReport(report, defaultFilename: "Stub-Diagnostics.json") { _, _, done in
            done(.cancelled)
        }
        precondition(context.feedback.notice == nil, "Cancelled diagnostics export must not present a notice")

        diagnostics.exportReport(report, defaultFilename: "Stub-Diagnostics.json") { _, _, done in
            done(.failed)
        }
        precondition(
            context.feedback.notice?.text.key == "host.error.diagnosticsExport" && context.feedback.notice?.tone == .warning,
            "Failed diagnostics export must present warning feedback"
        )

        diagnostics.clearCompletedLogs()
        precondition(context.feedback.notice?.text.key == "host.logs.cleared", "clearCompletedLogs must publish host notice")

        // 5. Status suppression clears completely across either notice/error consumption or explicit reset.
        let suppressionCenter = TrainerFeedbackCenter()
        suppressionCenter.suppressNextStatus(error: true) { $0.error != "host.keep" }
        var noticeStatus = TrainerBackendStatus()
        noticeStatus.notice = "host.backend.notice.completed"
        suppressionCenter.receiveBackendStatus(previous: TrainerBackendStatus(), current: noticeStatus)
        precondition(suppressionCenter.notice == nil, "suppressed notice transition should stay suppressed")
        var laterIdleError = noticeStatus
        laterIdleError.notice = ""
        laterIdleError.error = "host.backend.error.terminated"
        suppressionCenter.receiveBackendStatus(previous: noticeStatus, current: laterIdleError)
        precondition(
            suppressionCenter.notice?.text.key == "host.backend.error.terminated" && suppressionCenter.notice?.tone == .warning,
            "consumed notice transition leaked suppressNextStatusError onto a later idle error"
        )

        suppressionCenter.clearNotice()
        suppressionCenter.suppressNextStatus(error: true)
        suppressionCenter.clearStatusSuppression()
        var resetErrorStatus = TrainerBackendStatus()
        resetErrorStatus.error = "host.backend.error.terminated"
        suppressionCenter.receiveBackendStatus(previous: TrainerBackendStatus(), current: resetErrorStatus)
        precondition(
            suppressionCenter.notice?.text.key == "host.backend.error.terminated" && suppressionCenter.notice?.tone == .warning,
            "clearStatusSuppression must clear both notice and error suppression"
        )

        withExtendedLifetime(statusSub) {}
        print("host_feedback_diagnostics_ok")
    }
}
