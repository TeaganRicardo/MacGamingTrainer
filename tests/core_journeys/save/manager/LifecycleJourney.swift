@testable import TrainerCore

import AppKit
import Foundation
import Combine
import SwiftUI
import Synchronization
import TrainerCore

private func fail(_ message: String) -> Never {
    fputs(message, stderr)
    fputc(10, stderr)
    exit(1)
}

private func waitUntil(_ seconds: TimeInterval, _ predicate: @escaping () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
        if predicate() { return true }
        RunLoop.current.run(until: Date().addingTimeInterval(0.01))
    }
    return predicate()
}

/// Every change of `busy` as it happens. Observation tells before the change,
/// and only about another value, so the next value is the other one.
@MainActor
private final class BusyWitness {
    private let model: TrainerSaveManagerModel
    private var changed: ((Bool) -> Void)?

    init(_ model: TrainerSaveManagerModel, _ changed: @escaping (Bool) -> Void) {
        self.model = model
        self.changed = changed
        follow()
    }

    private func follow() {
        withObservationTracking { _ = model.busy } onChange: {
            MainActor.assumeIsolated {
                guard let changed = self.changed else { return }
                changed(!self.model.busy)
                self.follow()
            }
        }
    }

    func cancel() { changed = nil }
}

private final class StubHostModel: ObservableObject, TrainerHostModel {
    let connected = false
    let connectionStatus: TrainerConnectionStatus = .disconnected
    let connectionDetailText = TrainerTextToken(key: "")
    let hostActionsEnabled = true
    func connectFromHost(reason: TrainerHostConnectReason) {}
    func disconnectFromHost() {}
    func refreshFromHost() {}
    func prepareForTermination(completion: @escaping () -> Void) { completion() }
}

@MainActor
private func runningTargetMonitor(for descriptor: GameModuleDescriptor) -> TrainerTargetProcessMonitor {
    let monitor = TrainerTargetProcessMonitor(
        processName: descriptor.targetProcessName,
        bundleIdentifier: descriptor.targetBundleIdentifier,
        executablePathSuffix: descriptor.targetExecutablePathSuffix
    )
    guard waitUntil(1.0, { monitor.refresh(); return monitor.isRunning }) else {
        fail("fixture target process was not observed running")
    }
    return monitor
}

private enum SaveContextConfig {
    nonisolated(unsafe) static var targetSuffix = ""
}

private struct SupportedSaveTargetModule: FixtureWorkbench {
    static var descriptor: GameModuleDescriptor {
        GameModuleDescriptor(
            id: "save-target",
            displayName: "Save Target",
            targetProcessName: "mgt_save_tgt",
            targetBundleIdentifier: "",
            targetExecutablePathSuffix: SaveContextConfig.targetSuffix,
            expectedHostProtocolVersion: 6,
            expectedModuleProtocolVersion: 5,
            supportsSaveManagement: true
        )
    }
    static let presentation = TrainerGamePresentation()
    static func makeModel(services: TrainerModuleServices) -> StubHostModel { StubHostModel() }
    static func makeContent(model: StubHostModel) -> EmptyView { EmptyView() }
    static func presentationText(key: String, arguments: [String], language: TrainerPresentationLanguage) -> String { key }
}

private struct UnsupportedSaveTargetModule: FixtureWorkbench {
    static var descriptor: GameModuleDescriptor {
        GameModuleDescriptor(
            id: "no-save-target",
            displayName: "No Save Target",
            targetProcessName: "mgt_save_tgt",
            targetBundleIdentifier: "",
            targetExecutablePathSuffix: SaveContextConfig.targetSuffix,
            expectedHostProtocolVersion: 6,
            expectedModuleProtocolVersion: 5,
            supportsSaveManagement: false
        )
    }
    static let presentation = TrainerGamePresentation()
    static func makeModel(services: TrainerModuleServices) -> StubHostModel { StubHostModel() }
    static func makeContent(model: StubHostModel) -> EmptyView { EmptyView() }
    static func presentationText(key: String, arguments: [String], language: TrainerPresentationLanguage) -> String { key }
}

private struct UnsupportedSaveModule: FixtureWorkbench {
    static let descriptor = GameModuleDescriptor(
        id: "no-save",
        displayName: "No Save",
        targetProcessName: "MGTNoSuchTarget",
        targetBundleIdentifier: "",
        expectedHostProtocolVersion: 6,
        expectedModuleProtocolVersion: 5,
        supportsSaveManagement: false
    )
    static let presentation = TrainerGamePresentation()
    static func makeModel(services: TrainerModuleServices) -> StubHostModel { StubHostModel() }
    static func makeContent(model: StubHostModel) -> EmptyView { EmptyView() }
    static func presentationText(key: String, arguments: [String], language: TrainerPresentationLanguage) -> String { key }
}

private struct SupportedNoTargetModule: FixtureWorkbench {
    static let descriptor = GameModuleDescriptor(
        id: "save-idle",
        displayName: "Save Idle",
        targetProcessName: "MGTNoSuchTarget",
        targetBundleIdentifier: "",
        expectedHostProtocolVersion: 6,
        expectedModuleProtocolVersion: 5,
        supportsSaveManagement: true
    )
    static let presentation = TrainerGamePresentation()
    static func makeModel(services: TrainerModuleServices) -> StubHostModel { StubHostModel() }
    static func makeContent(model: StubHostModel) -> EmptyView { EmptyView() }
    static func presentationText(key: String, arguments: [String], language: TrainerPresentationLanguage) -> String { key }
}

private struct ReceiptOwnerModule: FixtureWorkbench {
    static let descriptor = GameModuleDescriptor(
        id: "receipt-owner", displayName: "Receipt Owner", targetProcessName: "MGTNoSuchTarget",
        targetBundleIdentifier: "", expectedHostProtocolVersion: 6, expectedModuleProtocolVersion: 5,
        supportsSaveManagement: true
    )
    static let presentation = TrainerGamePresentation()
    static func makeModel(services: TrainerModuleServices) -> StubHostModel { StubHostModel() }
    static func makeContent(model: StubHostModel) -> EmptyView { EmptyView() }
    static func presentationText(key: String, arguments: [String], language: TrainerPresentationLanguage) -> String { key }
}

enum LifecycleJourney {
    @MainActor
    static func run(_ args: [String]) throws {
        _ = NSApplication.shared
        if args.count != 6 { fail("expected python + worker + recovery fixture + target binary + target suffix") }
        SaveContextConfig.targetSuffix = args[5]
        let fixtureHome = URL(fileURLWithPath: args[2]).deletingLastPathComponent()
        func fixtureLog(for descriptor: GameModuleDescriptor) -> TrainerLogSink {
            TrainerLogSink(gameID: descriptor.id, homeDirectory: fixtureHome)
        }
        let process = BackendProcess(
            executableURL: URL(fileURLWithPath: args[1]),
            argumentsPrefix: ["-u"],
            forceKillDelay: 0.10
        )
        let session = TrainerBackendSession(client: BackendClient(process: process))
        let descriptor = GameModuleDescriptor(
            id: "test", displayName: "Test", targetProcessName: "", targetBundleIdentifier: "",
            expectedHostProtocolVersion: 6, expectedModuleProtocolVersion: 5, supportsSaveManagement: true
        )
        var initialRequests: [String] = []
        var dispatchedDeletes = 0
        var dispatchedApplyStaged = 0
        try session.start(
            descriptor: descriptor,
            backendScriptURL: URL(fileURLWithPath: args[2]),
            applyPayload: { _ in },
            resetGameState: {},
            log: { message in
                if initialRequests.count < 2 {
                    if message.hasPrefix("request core.save.list ·") { initialRequests.append("list") }
                    if message.hasPrefix("request core.save.backup ·") { initialRequests.append("backup") }
                }
                if message.hasPrefix("request core.save.delete ·") { dispatchedDeletes += 1 }
                if message.hasPrefix("request core.save.apply_staged ·") { dispatchedApplyStaged += 1 }
            }
        )
        let model = TrainerSaveManagerModel(session: session)
        model.refresh()
        model.backup()
        if !model.busy { fail("concurrent Save requests did not enter busy state") }
        // Observe every published transition, including a transient idle
        // between replies that a timed sample of a cold Worker could miss.
        var idleBeforeBackup = false
        let initialActivity = BusyWitness(model) { busy in
            if !busy && model.notice != "host.save.notice.created" { idleBeforeBackup = true }
        }
        guard waitUntil(8.0, { !model.busy }) else {
            fail("concurrent Save requests did not finish: \(initialRequests)")
        }
        initialActivity.cancel()
        guard initialRequests == ["list", "backup"], !idleBeforeBackup,
              model.notice == "host.save.notice.created" else {
            fail("busy cleared before the queued backup was confirmed: \(initialRequests), \(model.notice)")
        }
        let rawRecoveryPath = args[3]
        // Resolved recovery URLs have Foundation's canonical spelling. Error
        // arguments retain the original path received from the backend.
        let canonicalRecoveryPath = URL(fileURLWithPath: rawRecoveryPath)
            .resolvingSymlinksInPath().standardizedFileURL.path
        if model.recoveryPaths != [canonicalRecoveryPath] { fail("alternate HOME hid a valid recovery copy") }
        if TrainerSavePathValidator.validatedDirectoryURL(for: rawRecoveryPath)?.path != canonicalRecoveryPath {
            fail("alternate HOME rejected a valid directory reveal")
        }

        if model.pendingRestore?.indeterminate != true || model.pendingRestore?.snapshotID != nil {
            fail("an undecodable interrupted claim did not retain explicit recovery state")
        }
        let observedSnapshots = model.snapshots
        model.backup(name: "receipt-only")
        if !waitUntil(2.0, { !model.busy }) { fail("committed backup did not complete") }
        if !model.error.isEmpty || model.notice != "host.save.notice.created" ||
            model.observationWarning != "host.save.warning.refreshFailed" {
            fail("post-commit observation loss erased successful operation feedback")
        }
        if model.snapshots != observedSnapshots || model.recoveryPaths != [canonicalRecoveryPath] ||
            model.pendingRestore?.indeterminate != true {
            fail("an absent observation erased retained inventory or recovery state")
        }
        model.refresh()
        if !waitUntil(2.0, { !model.busy }) || !model.observationWarning.isEmpty {
            fail("a successful observation did not clear its warning")
        }
        model.backup(name: "provider-invalid")
        if !waitUntil(2.0, { !model.busy }) || !model.error.isEmpty ||
            model.notice != "host.save.notice.created" || model.observationWarning != "host.save.warning.providerName" {
            fail("invalid automatic naming did not preserve the backup receipt with visible maintenance feedback")
        }
        model.refresh()
        if !waitUntil(2.0, { !model.busy }) || !model.observationWarning.isEmpty {
            fail("a refreshed valid presentation did not clear its maintenance warning")
        }

        if model.retention?.maxCount != 20 || model.storageUsage?.snapshotBytes != 4321 {
            fail("Save retention/actual byte usage did not decode")
        }
        var policySaved = false
        model.configureRetention(maxCount: 2, maxBytes: 1048576) { policySaved = $0 }
        if !waitUntil(2.0, { !model.busy }) || !policySaved || model.retention?.maxCount != 2 || model.retention?.maxBytes != 1048576 {
            fail("Save policy commit did not refresh acknowledged values")
        }
        guard let automatic = model.snapshots.first(where: { $0.id == "auto-fixture" }) else {
            fail("observed automatic backup missing")
        }
        model.protect(automatic, protected: true)
        if !waitUntil(2.0, { !model.busy }) || model.snapshots.first?.protected != true || model.storageUsage?.protectedBytes != 4321 {
            fail("protecting an automatic snapshot did not refresh inventory/usage")
        }
        let old = TrainerSaveSnapshot(wire: ["id": .string("old"), "name": .string("Unknown")])
        if old?.origin != "unclassified" || old?.protected != true || old?.storageBytes != nil {
            fail("legacy snapshot decode inferred automatic ownership or zero bytes")
        }
        let autoSnap = TrainerSaveSnapshot(wire: [
            "id": .string("auto-1"),
            "name": .string("自动名称"),
            "nameDetails": .array([.string("默认详情")]),
            "automaticName": .bool(true),
            "localizedPresentation": .object(["en": .object(["name": .string("Auto Name"), "details": .array([.string("English detail")])])]),
            "hot": .bool(true),
            "valid": .bool(true),
        ])!
        if autoSnap.displayName(for: "en") != "Auto Name" ||
            autoSnap.displayName(for: "zh-CN") != "自动名称" ||
            autoSnap.displayDetails(for: "en") != ["English detail"] ||
            autoSnap.displayDetails(for: "zh-CN") != ["默认详情"] ||
            !autoSnap.hot || !autoSnap.valid {
            fail("automatic snapshot localization or hot/valid decoding failed")
        }
        let customSnap = TrainerSaveSnapshot(wire: [
            "id": .string("custom-1"),
            "name": .string("Custom Name"),
            "automaticName": .bool(false),
            "localizedPresentation": .object(["en": .object(["name": .string("Auto Name"), "details": .array([.string("English detail")])])]),
        ])!
        if customSnap.displayName(for: "en") != "Custom Name" ||
            customSnap.displayDetails(for: "en") != ["English detail"] ||
            customSnap.hot || customSnap.valid {
            fail("user-renamed snapshot did not preserve custom name or defaulted hot/valid")
        }
        let omittedAuto = TrainerSaveSnapshot(wire: [
            "id": .string("omitted-auto"),
            "name": .string("Stored Name"),
            "localizedPresentation": .object(["en": .object(["name": .string("Localized Name")])]),
        ])!
        if omittedAuto.automaticName || omittedAuto.displayName(for: "en") != "Stored Name" {
            fail("snapshot with omitted automaticName defaulted to localized automatic display")
        }
        let stagedPending = TrainerPendingRestore(wire: [
            "snapshotId": .string("snap-1"),
            "preserveCurrent": .bool(true),
            "stagedAt": .string("2026-11-19T00:00:00"),
        ])!
        if stagedPending.indeterminate {
            fail("pending restore with omitted indeterminate defaulted to indeterminate")
        }
        var invalidFinished = false
        model.configureRetention(maxCount: 0, maxBytes: 1) { invalidFinished = !$0 }
        if !invalidFinished || model.busy { fail("invalid retention input dispatched backend work") }

        model.delete(ids: ["a", "b", "restore-source"])
        if model.busy || dispatchedDeletes != 0 { fail("a partial restore inventory allowed batch deletion") }
        model.cancelStaged(reviewID: model.pendingReviewID)
        if !waitUntil(2.0, { !model.busy && model.pendingRestore == nil }) {
            fail("explicit recovery did not clear the indeterminate restore")
        }
        // The next inventory has an ordinary queue with one protected ID.
        model.refresh()
        if !waitUntil(2.0, { !model.busy && model.pendingRestore?.snapshotID == "restore-source" }) {
            fail("ordinary queued source did not refresh")
        }
        var trackingDeleteChain = false
        var prematureIdle = false
        var trackingQueuedRequest = false
        var idleWhileQueued = false
        let observation = BusyWitness(model) { value in
            if trackingDeleteChain && !value { prematureIdle = true }
            if trackingQueuedRequest && !value { idleWhileQueued = true }
        }
        trackingDeleteChain = true
        model.delete(ids: Set(["b", "a", "restore-source"]))
        if !waitUntil(1.0, { dispatchedDeletes == 2 }) {
            fail("second delete request did not start")
        }
        if prematureIdle { fail("busy published idle between recursive delete requests") }
        if !model.busy { fail("recursive delete chain became idle before its last request completed") }
        trackingDeleteChain = false
        model.refresh() // Queue another request behind the final delete.
        trackingQueuedRequest = true
        if !waitUntil(2.0, { model.notice == "host.save.notice.deletedMany" && model.noticeArguments == ["2"] }) {
            fail("recursive delete chain did not finish coherently")
        }
        trackingQueuedRequest = false
        if idleWhileQueued { fail("busy published idle while a queued Save request was still pending") }
        if !model.busy { fail("busy cleared while a queued Save request was still pending") }
        if !waitUntil(2.0, { !model.busy }) { fail("queued Save request did not finish") }
        observation.cancel()

        model.reveal(id: "error")
        if !waitUntil(2.0, { !model.busy }) { fail("failed reveal did not finish") }
        if model.error != "host.save.error.unsafe" { fail("failed reveal did not map stable Save error code") }
        model.reveal(id: "unsafe")
        if !waitUntil(2.0, { !model.busy }) { fail("unsafe reveal did not finish") }
        if model.error != "host.save.error.invalidFolder" {
            fail("unsafe backend folder was not rejected")
        }

        model.applyStagedIfPossible()
        if !waitUntil(2.0, { !model.busy }) { fail("applyStaged (unapplied) did not finish") }
        if !model.notice.isEmpty || !model.error.isEmpty {
            fail("unapplied applyStagedIfPossible emitted notice/error: \(model.notice) / \(model.error)")
        }
        model.applyStagedIfPossible()
        if !waitUntil(2.0, { !model.busy }) { fail("applyStaged (applied) did not finish") }
        if model.notice != "host.save.notice.pendingApplied" {
            fail("applied applyStagedIfPossible did not emit notice: \(model.notice)")
        }
        model.restore(id: "auto-fixture", preserveCurrent: true)
        if !waitUntil(2.0, { !model.busy }) || model.notice != "host.save.notice.restored" {
            fail("verified restore did not emit completed notice: \(model.notice)")
        }
        model.restore(id: "queued-restore", preserveCurrent: true)
        if !waitUntil(2.0, { !model.busy }) || model.notice != "host.save.notice.restoreStaged" ||
            model.pendingRestore?.canRetryWhileRunning != true {
            fail("queued restore did not expose the hot retry: \(model.notice)")
        }
        model.retryStaged(reviewID: model.pendingReviewID)
        if !waitUntil(2.0, { !model.busy }) || model.notice != "host.save.notice.pendingApplied" || model.pendingRestore != nil {
            fail("manual retry did not finish and clear the pending restore: \(model.notice)")
        }
        model.restore(id: "queued-restore", preserveCurrent: true)
        if !waitUntil(2.0, { !model.busy && model.pendingRestore?.canRetryWhileRunning == true }) {
            fail("restore did not expose the queued replacement fixture")
        }
        model.restore(id: "failed-replacement", preserveCurrent: true)
        if !waitUntil(2.0, { !model.busy }) || model.error != "host.save.error.restoreFailed" || model.pendingRestore != nil {
            fail("failed replacement did not update the queue and keep the restore error: \(model.error)")
        }
        model.restore(id: "rollback-retry", preserveCurrent: true)
        if !waitUntil(2.0, { !model.busy && model.pendingRestore?.canRetryWhileRunning == true }) {
            fail("restore did not expose the queued rollback fixture")
        }
        model.retryStaged(reviewID: model.pendingReviewID)
        if !waitUntil(2.0, { !model.busy }) || model.error != "host.save.error.restoreFailed" ||
            model.pendingRestore?.indeterminate != true || model.pendingRestore?.canRetryWhileRunning != false {
            fail("manual retry did not expose the indeterminate restore: \(model.error)")
        }
        model.restore(id: "rollback-with-path", preserveCurrent: true)
        if model.busy { fail("dispatched another restore during an unresolved interruption") }
        model.refresh()
        if !waitUntil(2.0, { !model.busy && model.pendingRestore?.blocksRestore != true }) {
            fail("did not observe the resolution of the interruption")
        }
        model.restore(id: "rollback-with-path", preserveCurrent: true)
        if !waitUntil(2.0, { !model.busy }) ||
            model.error != "host.save.error.rollbackFailed" ||
            model.errorArguments != [rawRecoveryPath] {
            fail("rollback_failed with recoveryPath did not surface arguments: \(model.error) \(model.errorArguments)")
        }
        model.restore(id: "rollback-blank-path", preserveCurrent: true)
        if !waitUntil(2.0, { !model.busy }) ||
            model.error != "host.save.error.restoreFailed" ||
            !model.errorArguments.isEmpty {
            fail("rollback_failed with blank path did not fall back to restoreFailed: \(model.error) \(model.errorArguments)")
        }
        model.reveal(id: "presentation-pass-through")
        if !waitUntil(2.0, { !model.busy }) ||
            model.error != "host.save.error.fromPython" ||
            model.errorArguments != ["arg-from-python"] {
            fail("SaveManager remapped failure.code instead of forwarding Python presentation: \(model.error) \(model.errorArguments)")
        }

        // TrainerGameContext owns event-driven staged restore application on
        // backend availability and target exit only when Save management is enabled.
        if !session.currentStatus.backendAvailable { fail("fixture worker is not available") }
        do {
            let targetProcess = Process()
            targetProcess.executableURL = URL(fileURLWithPath: args[4])
            targetProcess.standardInput = FileHandle.nullDevice
            targetProcess.standardOutput = FileHandle.nullDevice
            targetProcess.standardError = FileHandle.nullDevice
            try targetProcess.run()
            defer {
                if targetProcess.isRunning {
                    targetProcess.terminate()
                    targetProcess.waitUntilExit()
                }
            }
            let monitor = runningTargetMonitor(for: SupportedSaveTargetModule.descriptor)
            let beforeA = dispatchedApplyStaged
            var contextA: FixtureGameContext<SupportedSaveTargetModule>? = FixtureGameContext(
                session: session, logSink: fixtureLog(for: SupportedSaveTargetModule.descriptor), targetMonitor: monitor
            )
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
            if dispatchedApplyStaged != beforeA {
                fail("running target allowed staged restore apply on backend availability")
            }
            targetProcess.terminate()
            targetProcess.waitUntilExit()
            contextA!.targetMonitor.refresh()
            if !waitUntil(2.0, { dispatchedApplyStaged == beforeA + 1 }) {
                fail("target exit did not trigger staged restore apply")
            }
            if !waitUntil(2.0, { !contextA!.saveManager.busy }) {
                fail("staged restore apply on target exit did not settle")
            }
            contextA = nil
        }

        do {
            let beforeB = dispatchedApplyStaged
            var contextB: FixtureGameContext<UnsupportedSaveModule>? = FixtureGameContext(
                session: session, logSink: fixtureLog(for: UnsupportedSaveModule.descriptor)
            )
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
            if dispatchedApplyStaged != beforeB {
                fail("supportsSaveManagement=false dispatched staged restore apply")
            }
            withExtendedLifetime(contextB) {}
            contextB = nil
        }

        do {
            let process = BackendProcess(
                executableURL: URL(fileURLWithPath: args[1]), argumentsPrefix: ["-u"], forceKillDelay: 0.10
            )
            let freshSession = TrainerBackendSession(client: BackendClient(process: process))
            defer { freshSession.stop() }
            let contextC = FixtureGameContext<SupportedNoTargetModule>(
                session: freshSession, backendScriptURL: URL(fileURLWithPath: args[2]),
                logSink: fixtureLog(for: SupportedNoTargetModule.descriptor)
            )
            if !waitUntil(2.0, { contextC.saveManager.pendingRestore?.indeterminate == true }) {
                fail("backend availability without target did not trigger staged restore apply")
            }
            if !waitUntil(2.0, { !contextC.saveManager.busy }) {
                fail("staged restore apply on backend availability did not settle")
            }
        }

        // targetChanged(_:) guards: target start while backend available must not apply;
        // target exit with supportsSaveManagement=false or backendAvailable=false must not apply.
        do {
            let initBefore = dispatchedApplyStaged
            var contextD: FixtureGameContext<SupportedSaveTargetModule>? = FixtureGameContext(
                session: session, logSink: fixtureLog(for: SupportedSaveTargetModule.descriptor)
            )
            if !waitUntil(2.0, { dispatchedApplyStaged == initBefore + 1 && !contextD!.saveManager.busy }) {
                fail("contextD initial backend availability apply did not settle")
            }
            let targetProcess = Process()
            targetProcess.executableURL = URL(fileURLWithPath: args[4])
            targetProcess.standardInput = FileHandle.nullDevice
            targetProcess.standardOutput = FileHandle.nullDevice
            targetProcess.standardError = FileHandle.nullDevice
            try targetProcess.run()
            defer {
                if targetProcess.isRunning {
                    targetProcess.terminate()
                    targetProcess.waitUntilExit()
                }
            }
            let beforeStart = dispatchedApplyStaged
            if !waitUntil(1.0, { contextD!.targetMonitor.refresh(); return contextD!.targetMonitor.isRunning }) {
                fail("contextD did not observe launched target")
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.15))
            if dispatchedApplyStaged != beforeStart {
                fail("targetChanged dispatched staged restore apply while target became running")
            }
            targetProcess.terminate()
            targetProcess.waitUntilExit()
            contextD = nil
        }

        do {
            let targetProcess = Process()
            targetProcess.executableURL = URL(fileURLWithPath: args[4])
            targetProcess.standardInput = FileHandle.nullDevice
            targetProcess.standardOutput = FileHandle.nullDevice
            targetProcess.standardError = FileHandle.nullDevice
            try targetProcess.run()
            defer {
                if targetProcess.isRunning {
                    targetProcess.terminate()
                    targetProcess.waitUntilExit()
                }
            }
            let monitor = runningTargetMonitor(for: UnsupportedSaveTargetModule.descriptor)
            var contextE: FixtureGameContext<UnsupportedSaveTargetModule>? = FixtureGameContext(
                session: session, logSink: fixtureLog(for: UnsupportedSaveTargetModule.descriptor), targetMonitor: monitor
            )
            RunLoop.current.run(until: Date().addingTimeInterval(0.20))
            let beforeExitE = dispatchedApplyStaged
            targetProcess.terminate()
            targetProcess.waitUntilExit()
            contextE!.targetMonitor.refresh()
            RunLoop.current.run(until: Date().addingTimeInterval(0.20))
            if dispatchedApplyStaged != beforeExitE {
                fail("targetChanged dispatched staged restore apply when supportsSaveManagement is false")
            }
            contextE = nil
        }

        do {
            let targetProcess = Process()
            targetProcess.executableURL = URL(fileURLWithPath: args[4])
            targetProcess.standardInput = FileHandle.nullDevice
            targetProcess.standardOutput = FileHandle.nullDevice
            targetProcess.standardError = FileHandle.nullDevice
            try targetProcess.run()
            defer {
                if targetProcess.isRunning {
                    targetProcess.terminate()
                    targetProcess.waitUntilExit()
                }
            }
            let monitor = runningTargetMonitor(for: SupportedSaveTargetModule.descriptor)
            let missingExecutable = URL(fileURLWithPath: args[4]).appendingPathExtension("missing")
            let unavailableSession = TrainerBackendSession(
                client: BackendClient(process: BackendProcess(executableURL: missingExecutable, argumentsPrefix: []))
            )
            var contextF: FixtureGameContext<SupportedSaveTargetModule>? = FixtureGameContext(
                session: unavailableSession, backendScriptURL: URL(fileURLWithPath: args[2]),
                logSink: fixtureLog(for: SupportedSaveTargetModule.descriptor), targetMonitor: monitor
            )
            if unavailableSession.currentStatus.backendAvailable { fail("missing executable started a worker") }
            targetProcess.terminate()
            targetProcess.waitUntilExit()
            contextF!.targetMonitor.refresh()
            RunLoop.current.run(until: Date().addingTimeInterval(0.20))
            if !contextF!.saveManager.error.isEmpty || contextF!.saveManager.busy {
                fail("targetChanged tried to apply a staged restore while the worker was unavailable")
            }
            contextF = nil
        }

        // Read failures never own mutation state. A lost write receipt remains
        // attached to that operation across recovery and automatic no-op reads.
        do {
            let receiptSession = TrainerBackendSession(client: BackendClient(process: BackendProcess(
                executableURL: URL(fileURLWithPath: args[1]), argumentsPrefix: ["-u"], forceKillDelay: 0.10
            )))
            let context = FixtureGameContext<ReceiptOwnerModule>(
                session: receiptSession, backendScriptURL: URL(fileURLWithPath: args[2]),
                logSink: fixtureLog(for: ReceiptOwnerModule.descriptor)
            )
            let receipts = context.saveManager
            let evidence = fixtureHome.appendingPathComponent("receipt-owner")
            func commands() -> [String] {
                ((try? String(contentsOf: evidence.appendingPathComponent("commands"), encoding: .utf8)) ?? "")
                    .split(separator: "\n").map(String.init)
            }
            func pendingChecks() -> Int { commands().filter { $0 == "core.save.apply_staged" }.count }
            if !waitUntil(3.0, { pendingChecks() >= 1 && !receipts.busy && receiptSession.isRunning }) {
                fail("receipt fixture startup did not settle")
            }
            let checksBeforeRead = pendingChecks()
            receipts.refresh()
            if !waitUntil(3.0, { pendingChecks() > checksBeforeRead && !receipts.busy && receiptSession.isRunning }) {
                fail("lost listing did not recover through the real pending-restore hook")
            }
            if !receipts.unconfirmedWrites.isEmpty || receiptSession.currentStatus.requiresTargetRestart {
                fail("lost read acquired write or game-target ownership")
            }
            receipts.refresh()
            if !waitUntil(2.0, { !receipts.busy }) || !receipts.error.isEmpty ||
                receiptSession.currentStatus.errorCode != nil {
                fail("successful listing retained the prior read failure")
            }
            try Data().write(to: evidence.appendingPathComponent("malformed-list"))
            receipts.refresh()
            if !waitUntil(2.0, { !receipts.busy }) || receipts.error != "host.save.error.incomplete" ||
                !receipts.unconfirmedWrites.isEmpty || !receiptSession.isRunning || receiptSession.currentStatus.requiresTargetRestart {
                fail("an unreadable business read looked successful or invented a write")
            }
            receipts.refresh()
            if !waitUntil(2.0, { !receipts.busy }) || !receipts.error.isEmpty {
                fail("a fresh listing did not settle the observation")
            }
            let checksBeforeWrite = pendingChecks()
            receipts.backup(name: "lost-backup")
            if !waitUntil(3.0, { pendingChecks() > checksBeforeWrite && !receipts.busy && receiptSession.isRunning }) {
                fail("lost backup did not recover through the real pending-restore hook")
            }
            if !FileManager.default.fileExists(atPath: evidence.appendingPathComponent("lost-backup").path) ||
                receipts.unconfirmedWrites.count != 1 ||
                receipts.unconfirmedWrites.first?.operation != "host.save.operation.create" {
                fail("the automatic no-op erased the committed backup's unknown receipt")
            }
            let firstOwner = receipts.unconfirmedWrites[0].id
            receipts.refresh()
            if !waitUntil(2.0, { !receipts.busy }) || receipts.unconfirmedWrites.first?.id != firstOwner ||
                !receipts.snapshots.contains(where: { $0.id == "lost-backup" }) {
                fail("a refreshed inventory confirmed an unrelated write receipt")
            }
            receipts.applyStagedIfPossible()
            if !waitUntil(2.0, { !receipts.busy }) || receipts.unconfirmedWrites.first?.id != firstOwner {
                fail("an explicit pending no-op replaced the unknown write owner")
            }
            var offlineDone: Bool?
            receiptSession.send("offline-intent", operation: "fixture intent", requiresTrustedTarget: false,
                completion: { offlineDone = $0 })
            if !waitUntil(2.0, { offlineDone != nil }) || offlineDone != true ||
                receiptSession.currentStatus.requiresTargetRestart || receiptSession.currentStatus.errorCode != nil ||
                receipts.unconfirmedWrites.first?.id != firstOwner {
                fail("disk uncertainty leaked into the runtime gate or was erased by an offline intent")
            }
            receipts.backup(name: "unknown-backup")
            if !waitUntil(2.0, { !receipts.busy }) || receipts.unconfirmedWrites.count != 2 ||
                receipts.unconfirmedWrites[0].id == receipts.unconfirmedWrites[1].id {
                fail("a backend unknown reply did not retain its own write owner")
            }
            let secondOwner = receipts.unconfirmedWrites[1].id
            receipts.backup(name: "confirmed-backup")
            if !waitUntil(2.0, { !receipts.busy }) || receipts.notice != "host.save.notice.created" ||
                receipts.unconfirmedWrites.map(\.id) != [firstOwner, secondOwner] {
                fail("a new confirmed write replaced unrelated unknown receipts")
            }
            let beforeAcknowledgement = commands()
            receipts.acknowledgeUnconfirmedWrite(id: firstOwner)
            if receipts.unconfirmedWrites.map(\.id) != [secondOwner] {
                fail("acknowledgement cleared another operation's receipt")
            }
            receipts.acknowledgeUnconfirmedWrite(id: secondOwner)
            if !receipts.unconfirmedWrites.isEmpty || commands() != beforeAcknowledgement ||
                commands().filter({ $0 == "core.save.backup" }).count != 3 {
                fail("acknowledgement replayed an unknown write or retained its presentation")
            }
            for defect in ["malformed-delete", "wrong-operation"] {
                let deletesBefore = commands().filter { $0 == "core.save.delete" }.count
                receipts.delete(ids: [defect + "-a", defect + "-b"])
                if !waitUntil(2.0, { !receipts.busy }) ||
                    receipts.unconfirmedWrites.count != 1 || receipts.unconfirmedWrites[0].operation != "host.save.operation.delete" ||
                    !FileManager.default.fileExists(atPath: evidence.appendingPathComponent(defect + "-a").path) ||
                    FileManager.default.fileExists(atPath: evidence.appendingPathComponent(defect + "-b").path) ||
                    commands().filter({ $0 == "core.save.delete" }).count != deletesBefore + 1 ||
                    !receipts.notice.isEmpty || receiptSession.currentStatus.requiresTargetRestart {
                    fail("a wrong business receipt was announced, replayed, or continued the delete batch")
                }
                receipts.acknowledgeUnconfirmedWrite(id: receipts.unconfirmedWrites[0].id)
            }
            let checksBeforeMalformed = pendingChecks()
            receipts.backup(name: "unconfirmed-backup")
            if !waitUntil(3.0, { pendingChecks() > checksBeforeMalformed && !receipts.busy && receiptSession.isRunning }) {
                fail("a backup without a confirmed receipt did not recover its worker")
            }
            if !FileManager.default.fileExists(atPath: evidence.appendingPathComponent("unconfirmed-backup").path) ||
                receipts.unconfirmedWrites.count != 1 ||
                receipts.unconfirmedWrites.first?.operation != "host.save.operation.create" ||
                receiptSession.currentStatus.requiresTargetRestart ||
                commands().filter({ $0 == "core.save.backup" }).count != 4 {
                fail("an unconfirmed backup lost its receipt, replayed the write, or blocked the game target")
            }
            receiptSession.stop()
            _ = waitUntil(1.0) { !receiptSession.isStarted && !receiptSession.currentStatus.backendAvailable }
            // The player can clear the warning although the worker is gone.
            if receiptSession.currentStatus.backendAvailable || !context.canOpenSaveManagementFromHost {
                fail("a lost worker hid the unconfirmed write")
            }
            // With the Worker stopped, only the first and last unknown writes
            // change the Host hold or its management permission. The manager
            // itself must keep all individual receipts.
            let localization = TrainerLocalizationStore(defaults: UserDefaults(suiteName: UUID().uuidString)!)
            let management = context.managementSource(localization: localization)
            guard waitUntil(1, { management.allows(.saveManagement) }) else {
                fail("the published Save Management permission lost the outstanding write")
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.08))
            var lifecycleNotifications = 0
            let lifecycleWitness = context.lifecycleChanges.sink { lifecycleNotifications += 1 }
            defer { lifecycleWitness.cancel() }
            let permissionChanged = Mutex(false)
            withObservationTracking {
                _ = context.canOpenSaveManagementFromHost
            } onChange: {
                permissionChanged.withLock { $0 = true }
            }
            let extra = UUID()
            receipts.recordUnconfirmedWrite(id: extra, operation: "host.save.operation.create")
            guard receipts.unconfirmedWrites.count == 2, receipts.hasUnconfirmedWrites else {
                fail("a second unknown receipt was not retained")
            }
            receipts.acknowledgeUnconfirmedWrite(id: extra)
            RunLoop.current.run(until: Date().addingTimeInterval(0.08))
            guard lifecycleNotifications == 0, !permissionChanged.withLock({ $0 }),
                  management.allows(.saveManagement), receipts.unconfirmedWrites.count == 1 else {
                fail("an interior receipt change reached the Host or hid its management action")
            }
            receipts.acknowledgeUnconfirmedWrite(id: receipts.unconfirmedWrites[0].id)
            guard !context.canOpenSaveManagementFromHost, !receipts.hasUnconfirmedWrites,
                  waitUntil(1, { lifecycleNotifications > 0 && !management.allows(.saveManagement) }),
                  permissionChanged.withLock({ $0 }) else {
                fail("the last receipt did not retire the published Save Management permission")
            }
        }

        model.backup()
        model.refresh()
        if !model.busy { fail("concurrent Save requests did not start before restart") }
        session.restart()
        if model.busy { fail("restarting the backend left cancelled Save requests busy") }
        if model.unconfirmedWrites.count != 1 || model.unconfirmedWrites.first?.operation != "host.save.operation.create" {
            fail("restart did not retain the active write's uncertainty")
        }
        if !waitUntil(3.0, { session.currentStatus.notice == "host.backend.notice.restarted" && session.isRunning }) {
            fail("backend did not recover after restart")
        }
        model.refresh()
        if !waitUntil(2.0, { !model.busy }) { fail("Save requests did not recover after restart") }
        model.backup()
        if !model.busy { fail("backup did not start before stop") }
        session.stop()
        _ = waitUntil(1.0) { !session.isStarted }
        if model.busy { fail("stopping the backend left Save busy") }
        if model.unconfirmedWrites.count != 2 { fail("stopped write did not retain its own uncertainty") }
        print("core_save_manager_lifecycle_u01_ok")
    }
}
