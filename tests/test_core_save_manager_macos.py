"""Consolidated macOS behavior suites for Core Save Manager lifecycle, path validation, batch delete, rename completion, and retention controls."""

MGT_PLATFORM = "macos"

from core_journey_budgets import JOURNEY_BUDGETS
from macos_fixture_policy import FixtureWorker, launch_fixture
import os
from pathlib import Path
import shutil
import subprocess
import sys
from swift_test_compiler import SWIFT_CORE_MODULE, compile_swift_test
import tempfile
import textwrap

ROOT = Path(__file__).resolve().parents[1]
SWIFTC = shutil.which("swiftc")
PYTHON = shutil.which("python3")
CLANG = shutil.which("clang")
if not SWIFTC or not PYTHON or not CLANG:
    raise SystemExit("swiftc/python3/clang required for Save Manager behavior tests")

LIFECYCLE_WORKER = r'''
import argparse, json, pathlib, sys, time
p=argparse.ArgumentParser(); p.add_argument('--game', required=True); args=p.parse_args()
policy={'maxCount':20,'maxBytes':268435456,'policyValid':True,'overBudget':False,'warning':''}
protected=False
apply_staged_calls=0
failed_replacement=False
for raw in sys.stdin:
    req=json.loads(raw)
    command=req.get('command','')
    params=req.get('params',{})
    if args.game == 'receipt-owner':
        evidence=pathlib.Path(__file__).parent/'receipt-owner'
        evidence.mkdir(exist_ok=True)
        with (evidence/'commands').open('a', encoding='utf-8') as log:
            log.write(command+'\n')
        read_attempt=evidence/'read-attempt'
        if command == 'core.save.list' and not read_attempt.exists():
            read_attempt.write_text('dispatched', encoding='utf-8')
            sys.exit(7)
        if command == 'core.save.backup':
            name=params['name']
            (evidence/name).write_text('backup bytes committed', encoding='utf-8')
            if name == 'lost-backup':
                sys.exit(7)
            if name == 'unconfirmed-backup':
                print(json.dumps({
                    'type':'result','id':req['id'],'protocolVersion':6,
                    'moduleProtocolVersion':5,'gameID':args.game,'ok':True,
                }), flush=True)
                continue
            if name == 'unknown-backup':
                print(json.dumps({
                    'type':'result','id':req['id'],'protocolVersion':6,
                    'moduleProtocolVersion':5,'gameID':args.game,'ok':False,
                    'error':{'code':'outcome_unknown','presentation':'host.backend.error.outcomeUnknown'},
                }), flush=True)
                continue
        result={'snapshots':[{'id':p.name,'name':p.name,'valid':True}
                             for p in evidence.glob('*-backup')], 'pendingRestore':None,
                'operation':{'applied':False}}
        print(json.dumps({
            'type':'result','id':req['id'],'protocolVersion':6,
            'moduleProtocolVersion':5,'gameID':args.game,'ok':True,'result':result,
        }), flush=True)
        continue
    recovery=pathlib.Path.home()/'Library/Application Support/MacGamingTrainer/test/transactions/.rollback-fixture'
    result={'snapshots': [], 'pendingRestore': {'indeterminate': True, 'indeterminateCount': 1},
            'pendingRestoreSnapshotIds': ['restore-source'], 'recoveryPaths': [str(recovery)]}
    if command == 'core.save.set_retention':
        policy.update(params)
    if command == 'core.save.protect':
        assert params['snapshotId'] == 'auto-fixture'
        protected=params['protected']
    result['retention']=dict(policy)
    result['storageUsage']={'snapshotCount':1,'snapshotBytes':4321,'automaticCount':0 if protected else 1,
                            'automaticBytes':0 if protected else 4321,'protectedCount':1 if protected else 0,
                            'protectedBytes':4321 if protected else 0,'recoveryCount':1,'recoveryBytes':55}
    result['snapshots']=[{'id':'auto-fixture','name':'Automatic','origin':'automaticPreEdit','protected':protected,
                          'retentionEligible':True,'storageBytes':4321,'valid':True}]
    if command == 'core.save.list':
        time.sleep(0.10)
        if failed_replacement:
            result['pendingRestore']=None
            failed_replacement=False
    elif command == 'core.save.backup':
        time.sleep(0.55)
        if params.get('name') == 'receipt-only':
            result={'operation': {'id': 'committed-backup'}, 'stateRefreshFailed': True}
        elif params.get('name') == 'provider-invalid':
            result['namingWarning']='provider_invalid'
    elif command == 'core.save.delete':
        snapshot_id=params.get('snapshotId')
        time.sleep(0.45 if snapshot_id == 'b' else 0.05)
        result['operation']={'deleted': True, 'id': snapshot_id}
    elif command == 'core.save.apply_staged':
        if params == {'snapshotId': 'rollback-retry'}:
            print(json.dumps({
                'type':'result','id':req['id'],'protocolVersion':6,
                'moduleProtocolVersion':5,'gameID':args.game,'ok':False,
                'error':{'code':'rollback_failed','presentation':'host.save.error.restoreFailed'},
            }), flush=True)
            continue
        if params:
            assert params == {'snapshotId': 'queued-restore'}
            result['operation']={'applied': True, 'restore': {'restored': True, 'hot': True}}
            result['pendingRestore']=None
        else:
            apply_staged_calls += 1
            result['operation']={'applied': apply_staged_calls >= 2}
    elif command == 'core.save.restore':
        snapshot_id=params.get('snapshotId')
        if snapshot_id == 'failed-replacement':
            failed_replacement=True
            print(json.dumps({
                'type':'result','id':req['id'],'protocolVersion':6,
                'moduleProtocolVersion':5,'gameID':args.game,'ok':False,
                'error':{'code':'restore_failed','presentation':'host.save.error.restoreFailed'},
            }), flush=True)
            continue
        if snapshot_id == 'rollback-with-path':
            print(json.dumps({
                'type':'result','id':req['id'],'protocolVersion':6,
                'moduleProtocolVersion':5,'gameID':args.game,'ok':False,
                'error':{
                    'code':'rollback_failed',
                    'presentation':'host.save.error.rollbackFailed',
                    'arguments':[str(recovery)],
                    'recoveryPath': str(recovery),
                },
            }), flush=True)
            continue
        if snapshot_id == 'rollback-blank-path':
            print(json.dumps({
                'type':'result','id':req['id'],'protocolVersion':6,
                'moduleProtocolVersion':5,'gameID':args.game,'ok':False,
                'error':{
                    'code':'rollback_failed',
                    'presentation':'host.save.error.restoreFailed',
                },
            }), flush=True)
            continue
        assert params.get('preserveCurrent') is True
        if snapshot_id in ('queued-restore', 'rollback-retry'):
            result['operation']={'staged': True}
            result['pendingRestore']={'snapshotId': snapshot_id, 'preserveCurrent': True, 'canRetryWhileRunning': True}
        else:
            assert snapshot_id == 'auto-fixture'
            result['operation']={'restored': True, 'hot': True}
    elif command == 'core.save.open_folder':
        if params.get('snapshotId') == 'error':
            print(json.dumps({
                'type':'result','id':req['id'],'protocolVersion':6,
                'moduleProtocolVersion':5,'gameID':args.game,'ok':False,
                'error':{'code':'save_unsafe','presentation':'host.save.error.unsafe'},
                'state':{'folder':str(pathlib.Path(__file__).parent)},
            }), flush=True)
            continue
        if params.get('snapshotId') == 'presentation-pass-through':
            print(json.dumps({
                'type':'result','id':req['id'],'protocolVersion':6,
                'moduleProtocolVersion':5,'gameID':args.game,'ok':False,
                'error':{
                    'code':'save_busy',
                    'presentation':'host.save.error.fromPython',
                    'arguments':['arg-from-python'],
                },
            }), flush=True)
            continue
        result['folder']=str(pathlib.Path(__file__).parent)
    print(json.dumps({
        'type':'result','id':req['id'],'protocolVersion':6,
        'moduleProtocolVersion':5,'gameID':args.game,'ok':True,'result':result,
    }), flush=True)
'''

LIFECYCLE_SWIFT = r'''
import AppKit
import Foundation
import Combine
import SwiftUI
import __CORE_MODULE__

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

private final class StubHostModel: ObservableObject, TrainerHostModel {
    let connected = false
    let statusTitle = TrainerTextToken(key: "")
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

private struct SupportedSaveTargetModule: TrainerGameModule {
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

private struct UnsupportedSaveTargetModule: TrainerGameModule {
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

private struct UnsupportedSaveModule: TrainerGameModule {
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

private struct SupportedNoTargetModule: TrainerGameModule {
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

private struct ReceiptOwnerModule: TrainerGameModule {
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
        var dispatchedDeletes = 0
        var dispatchedApplyStaged = 0
        try session.start(
            descriptor: descriptor,
            backendScriptURL: URL(fileURLWithPath: args[2]),
            applyPayload: { _ in },
            resetGameState: {},
            log: { message in
                if message.hasPrefix("request core.save.delete ·") { dispatchedDeletes += 1 }
                if message.hasPrefix("request core.save.apply_staged ·") { dispatchedApplyStaged += 1 }
            }
        )
        let model = TrainerSaveManagerModel(session: session)
        model.refresh()
        model.backup()
        if !model.busy { fail("concurrent Save requests did not enter busy state") }
        RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        if !model.busy { fail("busy cleared while a concurrent Save request was still pending") }
        if !waitUntil(2.0, { !model.busy }) { fail("concurrent Save requests did not finish") }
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
        model.protect(id: "auto-fixture", protected: true)
        if !waitUntil(2.0, { !model.busy }) || model.snapshots.first?.protected != true || model.storageUsage?.protectedBytes != 4321 {
            fail("protecting an automatic snapshot did not refresh inventory/usage")
        }
        let old = TrainerSaveSnapshot(row: ["id": "old", "name": "Unknown"])
        if old?.origin != "unclassified" || old?.protected != true || old?.storageBytes != nil {
            fail("legacy snapshot decode inferred automatic ownership or zero bytes")
        }
        let autoSnap = TrainerSaveSnapshot(row: [
            "id": "auto-1",
            "name": "自动名称",
            "nameDetails": ["默认详情"],
            "automaticName": true,
            "localizedPresentation": ["en": ["name": "Auto Name", "details": ["English detail"]]],
            "hot": true,
            "valid": true,
        ])!
        if autoSnap.displayName(for: "en") != "Auto Name" ||
            autoSnap.displayName(for: "zh-CN") != "自动名称" ||
            autoSnap.displayDetails(for: "en") != ["English detail"] ||
            autoSnap.displayDetails(for: "zh-CN") != ["默认详情"] ||
            !autoSnap.hot || !autoSnap.valid {
            fail("automatic snapshot localization or hot/valid decoding failed")
        }
        let customSnap = TrainerSaveSnapshot(row: [
            "id": "custom-1",
            "name": "Custom Name",
            "automaticName": false,
            "localizedPresentation": ["en": ["name": "Auto Name", "details": ["English detail"]]],
        ])!
        if customSnap.displayName(for: "en") != "Custom Name" ||
            customSnap.displayDetails(for: "en") != ["English detail"] ||
            customSnap.hot || customSnap.valid {
            fail("user-renamed snapshot did not preserve custom name or defaulted hot/valid")
        }
        let omittedAuto = TrainerSaveSnapshot(row: [
            "id": "omitted-auto",
            "name": "Stored Name",
            "localizedPresentation": ["en": ["name": "Localized Name"]],
        ])!
        if omittedAuto.automaticName || omittedAuto.displayName(for: "en") != "Stored Name" {
            fail("snapshot with omitted automaticName defaulted to localized automatic display")
        }
        let stagedPending = TrainerPendingRestore(row: [
            "snapshotId": "snap-1",
            "preserveCurrent": true,
            "stagedAt": "2026-11-19T00:00:00",
        ])!
        if stagedPending.indeterminate {
            fail("pending restore with omitted indeterminate defaulted to indeterminate")
        }
        var invalidFinished = false
        model.configureRetention(maxCount: 0, maxBytes: 1) { invalidFinished = !$0 }
        if !invalidFinished || model.busy { fail("invalid retention input dispatched backend work") }

        var trackingDeleteChain = false
        var prematureIdle = false
        var trackingQueuedRequest = false
        var idleWhileQueued = false
        let observation = model.$busy.sink { value in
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
        model.applyStagedIfPossible(snapshotID: "queued-restore")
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
        model.applyStagedIfPossible(snapshotID: "rollback-retry")
        if !waitUntil(2.0, { !model.busy }) || model.error != "host.save.error.restoreFailed" ||
            model.pendingRestore?.indeterminate != true || model.pendingRestore?.canRetryWhileRunning != false {
            fail("manual retry did not expose the indeterminate restore: \(model.error)")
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
            var contextA: TrainerGameContext<SupportedSaveTargetModule>? = TrainerGameContext(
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
            var contextB: TrainerGameContext<UnsupportedSaveModule>? = TrainerGameContext(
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
            let contextC = TrainerGameContext<SupportedNoTargetModule>(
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
            var contextD: TrainerGameContext<SupportedSaveTargetModule>? = TrainerGameContext(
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
            var contextE: TrainerGameContext<UnsupportedSaveTargetModule>? = TrainerGameContext(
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
            var contextF: TrainerGameContext<SupportedSaveTargetModule>? = TrainerGameContext(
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
            let context = TrainerGameContext<ReceiptOwnerModule>(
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
            _ = waitUntil(1.0) { !receiptSession.isStarted }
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
'''.replace("__CORE_MODULE__", SWIFT_CORE_MODULE)

PATH_VALIDATION_SWIFT = r'''
import Darwin
import Foundation
import __CORE_MODULE__

private func fail(_ message: String) -> Never {
    fputs(message, stderr)
    fputc(10, stderr)
    exit(1)
}

private func expect(_ accepted: Bool, _ message: String) {
    if !accepted { fail(message) }
}

enum PathValidationJourney {
    static func run(_ args: [String]) throws {
        if args.count != 3 { fail("expected fixture root + outside directory") }
        let root = URL(fileURLWithPath: args[1], isDirectory: true)
        let outside = URL(fileURLWithPath: args[2], isDirectory: true)
        let manager = FileManager.default
        let insideDirectory = root.appendingPathComponent("inside", isDirectory: true)
        let insideFile = insideDirectory.appendingPathComponent("save.dat")
        try manager.createDirectory(at: insideDirectory, withIntermediateDirectories: true)
        try Data("fixture".utf8).write(to: insideFile)
        let escapedDirectory = root.appendingPathComponent("escape", isDirectory: true)
        try manager.createDirectory(at: outside.appendingPathComponent("secret"), withIntermediateDirectories: true)
        try manager.createSymbolicLink(at: escapedDirectory, withDestinationURL: outside)
        let similarRoot = root.deletingLastPathComponent().appendingPathComponent("trainer-data-extra")
        try manager.createDirectory(at: similarRoot, withIntermediateDirectories: true)
        let specialFile = insideDirectory.appendingPathComponent("save #1.dat")
        try Data("fixture".utf8).write(to: specialFile)
        // Preserve candidate spellings while comparing resolved validator results.
        let canonicalDirectoryPath = insideDirectory.resolvingSymlinksInPath().standardizedFileURL.path
        let canonicalFilePath = insideFile.resolvingSymlinksInPath().standardizedFileURL.path
        let canonicalSpecialFilePath = specialFile.resolvingSymlinksInPath().standardizedFileURL.path

        expect(
            TrainerSavePathValidator.validatedLocalURL(for: insideDirectory.path, under: root)?.path == canonicalDirectoryPath,
            "root-contained local directory should be accepted"
        )
        expect(
            TrainerSavePathValidator.validatedLocalURL(for: insideFile.path, under: root)?.path == canonicalFilePath,
            "root-contained local file should be accepted"
        )
        expect(
            TrainerSavePathValidator.validatedLocalURL(for: specialFile.path, under: root)?.path == canonicalSpecialFilePath,
            "scheme-less paths containing spaces and # should be accepted"
        )
        expect(
            TrainerSavePathValidator.validatedLocalURL(for: insideDirectory.absoluteString, under: root) != nil,
            "local file URL should be accepted"
        )
        expect(
            TrainerSavePathValidator.validatedLocalURL(for: outside.path, under: root) == nil,
            "absolute path outside trainer data root must be rejected"
        )
        expect(
            TrainerSavePathValidator.validatedLocalURL(for: similarRoot.path, under: root) == nil,
            "sibling with matching root prefix must not pass containment"
        )
        expect(
            TrainerSavePathValidator.validatedLocalURL(for: root.appendingPathComponent("../outside").path, under: root) == nil,
            "lexical traversal outside trainer data root must be rejected"
        )
        expect(
            TrainerSavePathValidator.validatedLocalURL(for: escapedDirectory.appendingPathComponent("secret").path, under: root) == nil,
            "symlink escape from trainer data root must be rejected"
        )
        expect(
            TrainerSavePathValidator.validatedLocalURL(for: "https://example.invalid/save", under: root) == nil,
            "non-file URL scheme must be rejected"
        )
        expect(
            TrainerSavePathValidator.validatedLocalURL(for: "file://remote.invalid/" + insideFile.path, under: root) == nil,
            "remote file URL must be rejected"
        )
        expect(
            TrainerSavePathValidator.validatedLocalURL(for: "relative/save", under: root) == nil,
            "relative paths must be rejected"
        )
        expect(
            TrainerSavePathValidator.validatedLocalURL(for: root.appendingPathComponent("missing").path, under: root) == nil,
            "nonexistent paths must be rejected"
        )
        expect(
            TrainerSavePathValidator.validatedDirectoryURL(for: insideFile.path, under: root) == nil,
            "regular file must not pass directory-only reveal validation"
        )
        expect(
            TrainerSavePathValidator.validatedLocalURL(for: "FILE://" + insideDirectory.path, under: root) != nil,
            "uppercase FILE scheme should be accepted"
        )
        let fifoURL = insideDirectory.appendingPathComponent("pipe")
        expect(mkfifo(fifoURL.path, 0o600) == 0, "fixture could not create FIFO")
        expect(
            TrainerSavePathValidator.validatedLocalURL(for: fifoURL.path, under: root) == nil,
            "non-regular FIFO must be rejected"
        )
        print("core_save_manager_path_validation_u02_ok")
    }
}
'''.replace("__CORE_MODULE__", SWIFT_CORE_MODULE)

BATCH_DELETE_WORKER = r'''
import argparse, json, sys, time
p=argparse.ArgumentParser(); p.add_argument('--game', required=True); args=p.parse_args()
for raw in sys.stdin:
    req=json.loads(raw)
    command=req.get('command','')
    params=req.get('params',{})
    if command == 'core.save.delete':
        snapshot_id=params.get('snapshotId')
        time.sleep(0.05 if snapshot_id == 'a' else 0.45)
        result={'operation':{'deleted':True,'id':snapshot_id},'snapshots':[],'pendingRestore':None}
    else:
        result={'snapshots':[],'pendingRestore':None}
    print(json.dumps({
        'type':'result','id':req['id'],'protocolVersion':6,
        'moduleProtocolVersion':5,'gameID':args.game,'ok':True,'result':result,
    }), flush=True)
'''

BATCH_DELETE_SWIFT = r'''
import Foundation
import __CORE_MODULE__

private func fail(_ message: String) -> Never {
    fputs("FAIL: \(message)\n", stderr)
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

enum BatchDeleteJourney {
    @MainActor
    static func run(_ args: [String]) throws {
        if args.count != 3 { fail("expected python + worker") }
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
        try session.start(
            descriptor: descriptor,
            backendScriptURL: URL(fileURLWithPath: args[2]),
            applyPayload: { _ in },
            resetGameState: {},
            log: { _ in }
        )
        let model = TrainerSaveManagerModel(session: session)
        model.delete(ids: Set(["b", "a"]))
        if !model.busy { fail("batch delete did not enter busy state") }

        RunLoop.current.run(until: Date().addingTimeInterval(0.20))
        if !model.busy { fail("batch delete became idle between queued deletions") }
        if !model.notice.isEmpty { fail("batch delete announced completion too early") }

        if !waitUntil(2.0, { !model.busy && model.notice == "host.save.notice.deletedMany" && model.noticeArguments == ["2"] }) {
            fail("batch delete did not finish coherently: busy=\(model.busy) notice=\(model.notice)")
        }
        session.stop()
        _ = waitUntil(1.0) { !session.isStarted }
        print("core_save_batch_delete_ok")
    }
}
'''.replace("__CORE_MODULE__", SWIFT_CORE_MODULE)

RENAME_WORKER = r'''
import argparse, json, sys
p=argparse.ArgumentParser(); p.add_argument('--game', required=True); args=p.parse_args()
for raw in sys.stdin:
    req=json.loads(raw)
    command=req.get('command','')
    if command == 'core.save.list':
        name='old'
    elif command == 'core.save.rename':
        name=req.get('params',{}).get('name','')
    else:
        name='old'
    print(json.dumps({
        'type':'result','id':req['id'],'protocolVersion':6,
        'moduleProtocolVersion':5,'gameID':args.game,'ok':True,
        'result':{'snapshots':[{
            'id':'snap','name':name,'createdAt':'2026-09-20T15:00:00',
            'fileCount':1,'nameDetails':[],'hot':False,'path':'/tmp/snap',
            'valid':True,'error':''
        }],'pendingRestore':None},
    }), flush=True)
'''

RENAME_SWIFT = r'''
import Foundation
import __CORE_MODULE__

private func fail(_ message: String) -> Never {
    fputs("FAIL: \(message)\n", stderr)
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

// These waits cover a Python worker round trip. They are not latency
// assertions, so do not let cold-start variance decide whether the model logic
// passes. The stopped-backend completion below stays intentionally short.
private let waitBudget: TimeInterval = 4.0

enum RenameCompletionJourney {
    @MainActor
    static func run(_ args: [String]) throws {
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
        try session.start(
            descriptor: descriptor,
            backendScriptURL: URL(fileURLWithPath: args[2]),
            applyPayload: { _ in },
            resetGameState: {},
            log: { _ in }
        )
        let model = TrainerSaveManagerModel(session: session)
        model.refresh()
        guard waitUntil(waitBudget, { model.snapshots.first?.name == "old" && !model.busy }) else {
            fail("initial snapshot did not load")
        }

        var callbackName: String?
        model.rename(id: "snap", name: "new") { _ in
            callbackName = model.snapshots.first?.name
        }
        guard waitUntil(waitBudget, { callbackName != nil && !model.busy }) else {
            fail("rename completion did not run")
        }
        if callbackName != "new" {
            fail("rename completion ran before updated snapshot was visible: \(callbackName ?? "nil")")
        }
        session.stop()
        _ = waitUntil(waitBudget) { !session.isStarted }

        // Editing may begin while the backend is alive and commit after the
        // worker exits. The completion must still fire with failure so the
        // View can discard its optimistic pendingRenameNames entry.
        var stoppedCompletion: Bool?
        model.rename(id: "snap", name: "offline") { success in
            stoppedCompletion = success
        }
        guard waitUntil(0.2, { stoppedCompletion != nil }) else {
            fail("rename completion was lost when backend was already stopped")
        }
        if stoppedCompletion != false {
            fail("stopped-backend rename did not fail its completion")
        }
        if model.error != "host.save.error.backendUnavailable" {
            fail("stopped-backend rename did not surface the expected model error")
        }

        print("core_save_rename_completion_ok")
    }
}
'''.replace("__CORE_MODULE__", SWIFT_CORE_MODULE)

RETENTION_WORKER = r'''
import argparse, json, pathlib, sys, time
sys.path.insert(0, BACKEND_PATH)
from core.adapter import GameAdapter, GameAdapterContext
from core.module_manifest import SaveManagementSpec, SaveRootSpec
from core.protocol import JsonlRequestRouter
from core.save_resolution import ResolvedSaveFile, DefaultSaveProvider, SaveProviderContext

p = argparse.ArgumentParser(); p.add_argument('--game', required=True); args = p.parse_args()
folder = pathlib.Path(__file__).parent.resolve()
saves = folder / 'saves'; saves.mkdir()
(saves / 'Profile1.sav').write_bytes(b'original temporary fixture')
replacement = folder / 'replacement.sav'; replacement.write_bytes(b'edited temporary fixture')

running = [False]


class Provider(DefaultSaveProvider):
    def describe_snapshot(self, files, created_at):
        return {
            'defaultName': '自动快照',
            'nameDetails': ['默认详情'],
            'localizedPresentation': {
                'en': {'name': 'Auto Snapshot', 'details': ['Localized detail']},
            },
        }


class FixtureAdapter(GameAdapter):
    def dispatch(self, command, params, request_id):
        if command == 'fixture.interrupted_restore':
            claim = self.save_service.store.ensure_storage_root() / '.staged-restore-applying-invalid.json'
            claim.write_text('{interrupted', encoding='utf-8')
        elif command == 'fixture.set_running':
            running[0] = bool(params.get('running', False))
        elif command == 'fixture.seed_recovery':
            recovery_dir = self.save_service.store.ensure_storage_root() / 'transactions' / '.rollback-fixture'
            recovery_dir.mkdir(parents=True, exist_ok=True)
            (recovery_dir / 'save.bak').write_bytes(b'recovery')
        else:
            assert command == 'fixture.observe_policy'
            self.save_service.configure_retention(9, 8 * 1024 * 1024)
        return {}
    def close(self):
        pass

spec = SaveManagementSpec((SaveRootSpec('main', str(saves), ('*.sav',)),), None,
                          True, 'stoppedOnly', True)
adapter = FixtureAdapter(GameAdapterContext(args.game, 'Fixture', 1, folder, {}, save_management=spec))
data_root = pathlib.Path.home() / 'Library/Application Support/MacGamingTrainer'
router = JsonlRequestRouter(adapter, save_data_root=data_root, target_running_probe=lambda: running[0])
router.save_service.provider = Provider(SaveProviderContext(folder))
router.save_service.replace_files((ResolvedSaveFile('main', 'Profile1.sav', replacement),))
for raw in sys.stdin:
    request = json.loads(raw)
    with (folder / 'commands.jsonl').open('a') as log:
        log.write(json.dumps(request) + '\n')
    reply = router.handle_encoded(request)
    if request['command'] in ('core.save.set_retention', 'core.save.protect', 'core.save.rename'):
        time.sleep(0.35 if request['command'] == 'core.save.rename' else 0.25)  # Prove UI waits / renders optimistic rename before reply.
    print(reply, flush=True)
'''

RETENTION_SWIFT = r'''
import AppKit
import SwiftUI
import __CORE_MODULE__

private func check(_ condition: @autoclosure () -> Bool, _ message: String) {
    if !condition() { fputs(message + "\n", stderr); exit(1) }
}
private func pump(_ seconds: TimeInterval = 0.08) {
    RunLoop.current.run(until: Date().addingTimeInterval(seconds))
}
private func wait(_ description: String, _ condition: () -> Bool) {
    let deadline = Date().addingTimeInterval(8)
    while !condition() && Date() < deadline { pump(0.01) }
    check(condition(), description)
}
private func fields(in view: NSView) -> [NSTextField] {
    if let field = view as? NSTextField { return [field] }
    return view.subviews.flatMap(fields)
}
private func edit(_ field: NSTextField, in window: NSWindow, text: String, submit: Bool) {
    check(window.makeFirstResponder(field), "could not focus \(field.placeholderString ?? "field")")
    guard let editor = field.currentEditor() as? NSTextView else { check(false, "missing actual field editor"); return }
    editor.selectAll(nil)
    editor.insertText(text, replacementRange: editor.selectedRange())
    if submit { editor.doCommand(by: #selector(NSResponder.insertNewline(_:))) }
    pump()
}
private func requests(_ command: String, log: URL) -> [[String: Any]] {
    let data = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
    return data.split(separator: "\n").compactMap {
        (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: Any]
    }.filter { $0["command"] as? String == command }
}
private func press(_ root: Any, title: String) {
    guard let control = namedNativeControl(root, role: "AXButton", name: title) else {
        print(nativeAccessibilityControls(root).map { "\($0.role ?? "?") | \($0.label ?? "") | \($0.text ?? "")" }.joined(separator: "\n"))
        check(false, "missing actual button \(title)"); return
    }
    check(control.enabled && control.press(), "actual button did not press: \(title)")
    pump()
}
private func hasText(_ root: Any, _ text: String) -> Bool {
    nativeAccessibilityControls(root).contains { $0.role == "AXStaticText" && $0.text == text }
}
private func hostRect(_ control: NativeAccessibilityControl, in host: NSView, window: NSWindow) -> NSRect {
    host.convert(window.convertFromScreen(control.frame), from: nil)
}

private final class HostSaveStubModel: ObservableObject, TrainerHostModel {
    let connected = false
    let statusTitle = TrainerTextToken(key: "host.disconnected")
    let connectionDetailText = TrainerTextToken(key: "host.gameLibrary")
    let hostActionsEnabled = false
    func connectFromHost(reason: TrainerHostConnectReason) {}
    func disconnectFromHost() {}
    func refreshFromHost() {}
    func prepareForTermination(completion: @escaping () -> Void) { completion() }
}

private struct ManagementProbeView: View {
    @Environment(\.trainerManagementGroups) private var managementGroups
    let onCapture: ([TrainerManagementGroup]) -> Void

    var body: some View {
        TrainerManagementGroups(groups: managementGroups)
            .onAppear { onCapture(managementGroups?.groups ?? []) }
    }
}

private enum HostSaveProbeBridge {
    nonisolated(unsafe) static var captured: [TrainerManagementGroup]?
    nonisolated(unsafe) static var supplySaveOverride = false
    nonisolated(unsafe) static var moduleSaveActionCalls = 0
}

private struct HostUnsupportedSaveModule: TrainerGameModule {
    static let descriptor = GameModuleDescriptor(
        id: "host-no-save", displayName: "Host No Save",
        targetProcessName: "MGTNoSuchTarget", targetBundleIdentifier: "",
        expectedHostProtocolVersion: 6, expectedModuleProtocolVersion: 1,
        supportsSaveManagement: false
    )
    static let presentation = TrainerGamePresentation()
    static func makeModel(services: TrainerModuleServices) -> HostSaveStubModel { HostSaveStubModel() }
    static func makeManagementCatalog(
        model: HostSaveStubModel,
        localization: TrainerLocalizationStore,
        toolWindows: TrainerToolWindowActions
    ) -> TrainerManagementCatalog? {
        TrainerManagementCatalog(saveManagement: TrainerManagementAction(
            id: "module-save", title: "Module bypass", icon: .controls,
            action: { HostSaveProbeBridge.moduleSaveActionCalls += 1 }
        ))
    }
    static func makeContent(model: HostSaveStubModel) -> some View {
        ManagementProbeView { HostSaveProbeBridge.captured = $0 }
    }
    static let presentationKeyPrefix = "hostNoSaveFixture."
    static func presentationText(key: String, arguments: [String], language: TrainerPresentationLanguage) -> String { key }
}

private struct HostSupportedSaveModule: TrainerGameModule {
    static let descriptor = GameModuleDescriptor(
        id: "host-save", displayName: "Host Save",
        targetProcessName: "MGTNoSuchTarget", targetBundleIdentifier: "",
        expectedHostProtocolVersion: 6, expectedModuleProtocolVersion: 1,
        supportsSaveManagement: true
    )
    static let presentation = TrainerGamePresentation()
    static func makeModel(services: TrainerModuleServices) -> HostSaveStubModel { HostSaveStubModel() }
    static func makeManagementCatalog(
        model: HostSaveStubModel,
        localization: TrainerLocalizationStore,
        toolWindows: TrainerToolWindowActions
    ) -> TrainerManagementCatalog? {
        guard HostSaveProbeBridge.supplySaveOverride else { return nil }
        return TrainerManagementCatalog(saveManagement: TrainerManagementAction(
            id: "module-save", title: "Module bypass", icon: .controls,
            action: { HostSaveProbeBridge.moduleSaveActionCalls += 1 }
        ))
    }
    static func makeContent(model: HostSaveStubModel) -> some View {
        ManagementProbeView { HostSaveProbeBridge.captured = $0 }
    }
    static let presentationKeyPrefix = "hostSaveFixture."
    static func presentationText(key: String, arguments: [String], language: TrainerPresentationLanguage) -> String { key }
}

enum RetentionJourney {
    @MainActor
    static func run(_ args: [String]) throws {
        check(args.count == 3, "expected python and worker")
        _ = NSApplication.shared
        enableNativeAccessibility()
        let session = TrainerBackendSession(client: BackendClient(process: BackendProcess(
            executableURL: URL(fileURLWithPath: args[1]), argumentsPrefix: ["-u"], forceKillDelay: 0.1)))
        let descriptor = GameModuleDescriptor(id: "fixture", displayName: "Fixture",
            targetProcessName: "", targetBundleIdentifier: "", expectedHostProtocolVersion: 6,
            expectedModuleProtocolVersion: 1, supportsSaveManagement: true)
        try session.start(descriptor: descriptor, backendScriptURL: URL(fileURLWithPath: args[2]),
                          applyPayload: { _ in }, resetGameState: {}, log: { _ in })
        defer { session.stop(suppressTerminationError: true) }
        let model = TrainerSaveManagerModel(session: session)
        model.refresh()
        wait("initial real Save state did not arrive") { !model.busy && model.snapshots.count == 1 }
        check(model.error.isEmpty && model.storageUsage?.automaticCount == 1, "fixture backup was not automatic")
        let log = URL(fileURLWithPath: args[2]).deletingLastPathComponent().appendingPathComponent("commands.jsonl")
        let localization = TrainerLocalizationStore(defaults: InMemoryDefaults())
        localization.language = .en
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 830, height: 1000),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: TrainerSaveManagerView(model: model)
            .environmentObject(localization).trainerTheme(.standard))
        window.contentView = host
        window.orderFront(nil)
        pump()
        host.layoutSubtreeIfNeeded()
        press(host, title: localization.localized("host.save.retention.title"))
        wait("Automatic Backups did not open its native sheet") { window.attachedSheet != nil }
        let sheet = window.attachedSheet!
        let sheetContent = sheet.contentView!
        wait("retention sheet did not mount both native number fields") { fields(in: sheetContent).filter { $0.isEditable }.count == 2 }
        let count = fields(in: sheetContent).first { $0.placeholderString == localization.localized("host.save.retention.count") }!
        let bytes = fields(in: sheetContent).first { $0.placeholderString == localization.localized("host.save.retention.bytes") }!
        check(count.stringValue == "20" && bytes.stringValue == "256", "initial policy did not render")
        edit(count, in: sheet, text: "0", submit: true)
        let saveTitle = localization.localized("host.save.retention.save")
        let saveButton = namedNativeControl(sheetContent, role: "AXButton", name: saveTitle)
        check(saveButton?.enabled == false,
              "invalid count left the actual Save Policy button enabled")
        let invalidPolicy = localization.localized("host.save.retention.invalid")
        check(saveButton?.help == invalidPolicy,
              "disabled Save Policy button missing invalid policy AXHelp: \(String(describing: saveButton?.help))")
        check(hasText(sheetContent, invalidPolicy), "invalid policy reason is not visible without hover")
        check(requests("core.save.set_retention", log: log).isEmpty, "Return unexpectedly saved invalid policy")
        edit(count, in: sheet, text: "3", submit: true)
        check(count.currentEditor() == nil && count.stringValue == "3", "Return did not commit the native count field")
        edit(bytes, in: sheet, text: "2", submit: false)
        sheet.makeFirstResponder(nil)
        pump()
        check(bytes.currentEditor() == nil && bytes.stringValue == "2", "blur did not commit native byte budget")
        check(requests("core.save.set_retention", log: log).isEmpty, "editing policy dispatched before Save")

        // A real backend observation changes both values while one input owns a draft.
        edit(count, in: sheet, text: "4", submit: false)
        var observationDone = false
        session.send("fixture.observe_policy", operation: "fixture observation", announceSuccess: false,
                     completion: { observationDone = $0 })
        wait("background policy observation did not finish") { observationDone }
        model.refresh()
        wait("Save state refresh did not finish") { !model.busy && model.retention?.maxCount == 9 }
        pump()
        check((count.currentEditor() as? NSTextView)?.string == "4" && count.stringValue == "4",
              "background observation replaced the focused native draft")
        check(bytes.stringValue == "8", "unfocused native value did not refresh from observation")
        check(requests("core.save.set_retention", log: log).isEmpty, "background observation committed the draft")
        press(sheetContent, title: saveTitle)
        check(model.busy && window.attachedSheet != nil, "Save sheet closed before the backend acknowledgement")
        wait("Save acknowledgement did not close the sheet") { !model.busy && window.attachedSheet == nil }
        check(model.retention?.maxCount == 4 && model.retention?.maxBytes == 8 * 1024 * 1024,
              "actual Save button did not commit focused draft and refreshed byte budget")
        let commits = requests("core.save.set_retention", log: log)
        let params = commits.last?["params"] as? [String: Any]
        check(commits.count == 1 && params?["maxCount"] as? Int == 4 && params?["maxBytes"] as? Int == 8 * 1024 * 1024,
              "native Save dispatched unexpected policy values")
        wait("acknowledged policy feedback was not presented") {
            hasText(host, localization.localized("host.save.notice.retentionSaved"))
        }

        // Exercise the actual popup and NSMenuItem target/action. The timer
        // selects its item inside AppKit's native tracking run loop.
        func popups(_ view: NSView) -> [NSPopUpButton] {
            if let popup = view as? NSPopUpButton { return [popup] }
            return view.subviews.flatMap(popups)
        }
        func selectBackupAction(_ title: String) {
            check(nativeAccessibilityControls(host).contains {
                $0.role == "AXMenuButton" && $0.help == localization.localized("host.more") && $0.enabled
            }, "missing enabled actual backup overflow control")
            guard let popup = popups(host).first, let menu = popup.menu else {
                check(false, "missing actual backup overflow popup"); return
            }
            var selected = false
            let choose: @MainActor () -> Void = {
                guard let index = menu.items.firstIndex(where: { $0.title == title }) else {
                    check(false, "missing actual menu item \(title)"); return
                }
                check(menu.items[index].isEnabled, "actual menu item was disabled: \(title)")
                menu.performActionForItem(at: index)
                selected = true
                menu.cancelTrackingWithoutAnimation()
            }
            let timer = Timer(timeInterval: 0.15, repeats: false) { _ in
                MainActor.assumeIsolated { choose() }
            }
            RunLoop.main.add(timer, forMode: .common)
            RunLoop.main.add(timer, forMode: .eventTracking)
            popup.performClick(nil)
            wait("actual menu item was not selected: \(title)") { selected }
        }
        selectBackupAction(localization.localized("host.save.keepBackup"))
        wait("protection acknowledgement did not refresh") { !model.busy && model.snapshots.first?.protected == true }
        check(model.storageUsage?.automaticCount == 0 && model.storageUsage?.protectedCount == 1,
              "protection did not refresh automatic/protected usage")
        check(requests("core.save.protect", log: log).count == 1,
              "actual protection menu did not dispatch once")
        wait("protection feedback was not presented") {
            hasText(host, localization.localized("host.save.notice.protectionSaved"))
        }
        let usage = model.storageUsage!
        let usageText = localization.localized("host.save.usage.automatic", arguments: ["0",
            ByteCountFormatter.string(fromByteCount: 0, countStyle: .binary), "1",
            ByteCountFormatter.string(fromByteCount: Int64(usage.protectedBytes), countStyle: .binary)])
        check(hasText(host, usageText), "actual automatic/protected usage text did not refresh")
        selectBackupAction(localization.localized("host.save.allowAutomaticCleanup"))
        wait("return-to-cleanup acknowledgement did not refresh") {
            !model.busy && model.snapshots.first?.protected == false
        }
        check(model.storageUsage?.automaticCount == 1 && model.storageUsage?.protectedCount == 0,
              "allowing cleanup did not restore automatic pool usage")
        let protectionRequests = requests("core.save.protect", log: log)
        let protectionParams = protectionRequests.compactMap { $0["params"] as? [String: Any] }
        check(protectionParams.count == 2 && protectionParams[0]["protected"] as? Bool == true &&
              protectionParams[1]["protected"] as? Bool == false,
              "native protection actions did not dispatch their explicit intent")

        var interrupted = false
        session.send("fixture.interrupted_restore", operation: "fixture interruption", announceSuccess: false,
                     completion: { interrupted = $0 })
        wait("interrupted restore fixture did not complete") { interrupted }
        model.refresh()
        wait("malformed restore claim hid the complete inventory") {
            !model.busy && model.pendingRestore?.indeterminate == true && !model.snapshots.isEmpty
        }
        check(model.pendingRestore?.snapshotID == nil && model.error.isEmpty,
              "unavailable restore intent was required to display recovery state")
        check(hasText(host, localization.localized("host.save.pendingIndeterminate")),
              "indeterminate pending restore text missing")
        press(host, title: localization.localized("host.clearStatus"))
        wait("actual Clear status did not clear the unresolved claim") {
            !model.busy && model.pendingRestore == nil
        }
        check(requests("core.save.cancel_staged", log: log).count == 1,
              "recovery button did not send the explicit cancellation once")

        // History section, localized snapshot presentation, and header/footer button order.
        check(hasText(host, localization.localized("host.save.history")), "Backup History section title missing")
        check(hasText(host, "Auto Snapshot"), "English localized automatic snapshot name missing")
        check(hasText(host, "Localized detail"), "English localized snapshot detail missing")
        check(hasText(host, localization.localized("host.save.fileCount", arguments: ["1"])),
              "snapshot file count missing")

        let refreshBtn = namedNativeControl(host, role: "AXButton", name: localization.localized("host.refresh"))
        let createBackupBtn = namedNativeControl(host, role: "AXButton", name: localization.localized("host.save.createBackup"))
        let openFolderBtn = namedNativeControl(host, role: "AXButton", name: localization.localized("host.save.openFolder"))
        let doneBtn = namedNativeControl(host, role: "AXButton", name: localization.localized("host.done"))
        check(refreshBtn?.enabled == true && createBackupBtn?.enabled == true &&
              openFolderBtn?.enabled == true && doneBtn?.enabled == true,
              "Save Manager header/footer buttons missing or disabled")
        let refreshRect = hostRect(refreshBtn!, in: host, window: window)
        let createBackupRect = hostRect(createBackupBtn!, in: host, window: window)
        let doneRect = hostRect(doneBtn!, in: host, window: window)
        check(refreshRect.maxX <= createBackupRect.minX,
              "Refresh button was not ordered before Create Backup in header")
        check(doneRect.minY > createBackupRect.maxY,
              "Done button was not positioned in footer below header")

        // Overflow menu items + inline rename with optimistic pendingRenameNames.
        do {
            guard let popup = popups(host).first, let menu = popup.menu else {
                check(false, "missing backup overflow menu"); return
            }
            for itemTitle in [
                localization.localized("host.rename"),
                localization.localized("host.showInFinder"),
                localization.localized("host.delete"),
            ] {
                guard let item = menu.items.first(where: { $0.title == itemTitle }), item.isEnabled else {
                    check(false, "overflow menu missing enabled item: \(itemTitle)"); return
                }
            }
        }
        selectBackupAction(localization.localized("host.rename"))
        wait("inline rename editor did not mount") { fields(in: host).contains { $0.isEditable } }
        let renameField = fields(in: host).first { $0.isEditable }!
        edit(renameField, in: window, text: "Renamed Backup", submit: true)
        check(model.busy, "rename completed before optimistic display check")
        check(hasText(host, "Renamed Backup"),
              "optimistic rename name did not render while rename request was in flight")
        wait("rename did not finish") { !model.busy }
        let renameRequests = requests("core.save.rename", log: log)
        check(renameRequests.count == 1 && (renameRequests.last?["params"] as? [String: Any])?["name"] as? String == "Renamed Backup",
              "inline rename did not dispatch expected name")
        check(hasText(host, "Renamed Backup"), "renamed snapshot name missing after reply")
        check(hasText(host, localization.localized("host.save.notice.renamed")),
              "rename confirmation notice missing")

        // Bulk selection control and Delete Selected bar.
        press(host, title: localization.localized("host.selection.select"))
        wait("bulk selection bar did not render") {
            hasText(host, localization.localized("host.selectedCount", arguments: ["1"]))
        }
        check(namedNativeControl(host, role: "AXButton", name: localization.localized("host.deleteSelected"))?.enabled == true,
              "Delete Selected action missing or disabled")
        press(host, title: localization.localized("host.selection.deselect"))
        wait("bulk selection bar did not dismiss") {
            namedNativeControl(host, role: "AXButton", name: localization.localized("host.deleteSelected")) == nil
        }

        // Hot backup badge, Restore confirmation sheet, and non-indeterminate staged pending banner.
        var setRunningDone = false
        session.send("fixture.set_running", params: ["running": true], operation: "set running", announceSuccess: false,
                     completion: { setRunningDone = $0 })
        wait("fixture.set_running(true) did not complete") { setRunningDone }
        let backupBefore = requests("core.save.backup", log: log).count
        press(host, title: localization.localized("host.save.createBackup"))
        wait("Create Backup did not add hot snapshot") { !model.busy && model.snapshots.count == 2 }
        check(requests("core.save.backup", log: log).count == backupBefore + 1,
              "Create Backup button did not dispatch backup command")
        check(hasText(host, localization.localized("host.save.hotBackup")),
              "Live Backup pill badge missing on hot snapshot")

        press(host, title: localization.localized("host.restore"))
        wait("Restore confirmation sheet did not open") { window.attachedSheet != nil }
        let restoreSheet = window.attachedSheet!
        let restoreSheetContent = restoreSheet.contentView!
        wait("Preserve Current checkbox did not mount in restore confirmation sheet") {
            namedNativeControl(restoreSheetContent, role: "AXCheckBox",
                             name: localization.localized("host.save.preserveCurrent")) != nil
        }
        press(restoreSheetContent, title: localization.localized("host.restore"))
        wait("Restore confirmation did not stage restore") {
            window.attachedSheet == nil && !model.busy &&
                model.pendingRestore != nil && model.pendingRestore?.indeterminate == false
        }
        let restoreRequests = requests("core.save.restore", log: log)
        check(restoreRequests.count == 1 && (restoreRequests.last?["params"] as? [String: Any])?["preserveCurrent"] as? Bool == true,
              "Restore confirmation did not dispatch preserveCurrent=true")
        check(namedNativeControl(host, role: "AXButton", name: localization.localized("host.cancel"))?.enabled == true,
              "Cancel button missing on non-indeterminate staged restore")
        check(hasText(host, localization.localized("host.save.pendingWaiting", arguments: ["Auto Snapshot"])),
              "staged pending waiting notice with snapshot name missing")
        press(host, title: localization.localized("host.cancel"))
        wait("Cancel did not clear staged restore") { !model.busy && model.pendingRestore == nil }
        var clearRunningDone = false
        session.send("fixture.set_running", params: ["running": false], operation: "clear running", announceSuccess: false,
                     completion: { clearRunningDone = $0 })
        wait("fixture.set_running(false) did not complete") { clearRunningDone }

        // Recovery paths warning banner + Save error banner.
        var seedRecoveryDone = false
        session.send("fixture.seed_recovery", operation: "seed recovery", announceSuccess: false,
                     completion: { seedRecoveryDone = $0 })
        wait("fixture.seed_recovery did not complete") { seedRecoveryDone }
        model.refresh()
        wait("recovery paths did not populate on refresh") { !model.busy && !model.recoveryPaths.isEmpty }
        check(hasText(host, localization.localized("host.save.recoveryCopiesWarning")),
              "recovery copies warning missing")
        check(hasText(host, model.recoveryPaths.joined(separator: "\n")),
              "recovery paths list missing")
        check(namedNativeControl(host, role: "AXButton", name: localization.localized("host.show"))?.enabled == true,
              "Show button missing or disabled for recovery copies")

        model.restore(id: "snap-20261107-000000-00000000", preserveCurrent: true)
        wait("missing snapshot restore did not surface error") {
            !model.busy && model.error == "host.save.error.notFound"
        }
        check(hasText(host, localization.presentation("host.save.error.notFound")),
              "error banner did not render localized Save error")

        model.delete(ids: Set(model.snapshots.map(\.id)))
        wait("batch delete notice did not render") {
            !model.busy && model.notice == "host.save.notice.deletedMany"
        }
        check(hasText(host, localization.presentation("host.save.notice.deletedMany", arguments: ["2"])),
              "notice banner did not render formatted noticeArguments")

        window.close()

        // TrainerHostView + TrainerHostSidebarCard Save Management wiring.
        let fixtureHome = log.deletingLastPathComponent()
        HostSaveProbeBridge.captured = nil
        let unsupportedContext = TrainerGameContext<HostUnsupportedSaveModule>(session: session,
            logSink: TrainerLogSink(gameID: HostUnsupportedSaveModule.descriptor.id, homeDirectory: fixtureHome))
        check(unsupportedContext.resolvedManagementCatalog(localization: localization)?.saveManagement == nil,
              "module override exposed the unsupported Host Save slot")
        let unsupportedWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 820, height: 780),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        unsupportedWindow.isReleasedWhenClosed = false
        let unsupportedHost = NSHostingView(
            rootView: TrainerHostView(context: unsupportedContext)
                .environmentObject(localization)
                .trainerTheme(.standard)
        )
        unsupportedWindow.contentView = unsupportedHost
        unsupportedWindow.orderFront(nil)
        wait("unsupported TrainerHostView did not mount management environment") {
            HostSaveProbeBridge.captured != nil
        }
        check(HostSaveProbeBridge.captured?.flatMap(\.actions).contains(where: { $0.id == "saveManagement" }) == false,
              "supportsSaveManagement=false exposed saveManagement action")
        unsupportedWindow.close()

        HostSaveProbeBridge.captured = nil
        let supportedContext = TrainerGameContext<HostSupportedSaveModule>(session: session,
            logSink: TrainerLogSink(gameID: HostSupportedSaveModule.descriptor.id, homeDirectory: fixtureHome))
        let defaultCatalog = supportedContext.resolvedManagementCatalog(localization: localization)
        check(defaultCatalog?.saveManagement != nil && defaultCatalog?.log != nil &&
                defaultCatalog?.logHistory != nil && defaultCatalog?.clearLogs != nil,
              "nil module catalog omitted Host management capabilities")
        HostSaveProbeBridge.supplySaveOverride = true
        let reservedSaveAction = supportedContext.resolvedManagementCatalog(localization: localization)?.saveManagement
        check(reservedSaveAction?.id == "saveManagement",
              "module override replaced the Host Save action")
        HostSaveProbeBridge.supplySaveOverride = false
        let hostWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 820, height: 780),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        hostWindow.isReleasedWhenClosed = false
        let supportedHost = NSHostingView(
            rootView: TrainerHostView(context: supportedContext)
                .environmentObject(localization)
                .trainerTheme(.standard)
        )
        hostWindow.contentView = supportedHost
        hostWindow.orderFront(nil)

        let sidebarWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 280, height: 400),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        sidebarWindow.isReleasedWhenClosed = false
        let sidebarHost = NSHostingView(
            rootView: TrainerHostSidebarCard(context: supportedContext, selected: true, onSelect: {})
                .environmentObject(localization)
                .trainerTheme(.standard)
        )
        sidebarWindow.contentView = sidebarHost
        sidebarWindow.orderFront(nil)
        pump()
        sidebarHost.layoutSubtreeIfNeeded()
        let saveMgmtTitle = localization.localized("host.saveManagement")
        check(!hasText(sidebarHost, saveMgmtTitle) &&
              namedNativeControl(sidebarHost, role: "AXButton", name: saveMgmtTitle) == nil,
              "Host sidebar unexpectedly presented Save Management")

        var capturedSaveAction: TrainerManagementAction? {
            HostSaveProbeBridge.captured?.flatMap(\.actions).first(where: { $0.id == "saveManagement" })
        }
        wait("supported TrainerHostView did not mount management environment") {
            capturedSaveAction != nil
        }
        let listsBeforeOpen = requests("core.save.list", log: log).count
        capturedSaveAction?.perform()
        wait("Save Management tool window did not open and refresh") {
            requests("core.save.list", log: log).count == listsBeforeOpen + 1 &&
                !supportedContext.saveManager.busy &&
                NSApp.windows.contains(where: {
                    $0.title == saveMgmtTitle &&
                        $0.contentView.map { hasText($0, localization.localized("host.save.history")) } == true
                })
        }
        supportedContext.toolWindows.closeAll()
        pump()
        // The page frame does not redraw for Host state, so the mounted group
        // list must follow it alone.
        var mountedSaveEnabled: Bool? {
            supportedHost.layoutSubtreeIfNeeded()
            return nativeAccessibilityControls(supportedHost)
                .first { $0.identifier == "trainer.management.saveManagement" }?.enabled
        }
        wait("mounted Save Management button did not become available") { mountedSaveEnabled == true }
        supportedContext.beginTermination()
        supportedContext.objectWillChange.send()
        wait("mounted Save Management button ignored a Host-only change") { mountedSaveEnabled == false }
        let listsBeforeTermination = requests("core.save.list", log: log).count
        check(reservedSaveAction?.isEnabled == false, "captured Host Save action ignored shutdown")
        reservedSaveAction?.perform()
        pump()
        check(requests("core.save.list", log: log).count == listsBeforeTermination &&
                HostSaveProbeBridge.moduleSaveActionCalls == 0,
              "captured reserved action bypassed Host shutdown")
        sidebarWindow.close()
        hostWindow.close()
        print("core_save_retention_controls_ok")
    }
}
'''.replace("__CORE_MODULE__", SWIFT_CORE_MODULE)

MAIN_SWIFT = """import AppKit
import Foundation

@main
struct SaveManagerBehaviorRunner {
    @MainActor
    static func main() throws {
        let raw = CommandLine.arguments
        guard raw.count >= 2 else {
            fputs("expected subcommand\\n", stderr)
            exit(2)
        }
        let args = [raw[0]] + Array(raw.dropFirst(2))
        switch raw[1] {
        case "lifecycle":
            try LifecycleJourney.run(args)
        case "path-validation":
            try PathValidationJourney.run(args)
        case "batch-delete":
            try BatchDeleteJourney.run(args)
        case "rename":
            try RenameCompletionJourney.run(args)
        case "retention":
            try RetentionJourney.run(args)
        default:
            fputs("unknown subcommand: \\(raw[1])\\n", stderr)
            exit(2)
        }
    }
}
"""


def _run_journey(argv: list[str], *, journey: str, home: Path, failures: list[str]) -> None:
    env = dict(os.environ, HOME=str(home), CFFIXED_USER_HOME=str(home))
    try:
        proc = launch_fixture(
            argv,
            cwd=ROOT,
            env=env,
            text=True,
            capture_output=True,
            journey=journey,
            budgets=JOURNEY_BUDGETS,
        )
        if proc.returncode != 0:
            if proc.stdout:
                print(proc.stdout)
            if proc.stderr:
                print(proc.stderr, file=sys.stderr)
            raise RuntimeError(f"{journey} exited with status {proc.returncode}")
        print(proc.stdout.strip())
    except (Exception, SystemExit) as exc:
        print(f"FAILED {journey}: {exc}", file=sys.stderr, flush=True)
        failures.append(f"{journey}: {exc}")


with tempfile.TemporaryDirectory(prefix="mgt-save-manager-suite-") as build_dir:
    build_root = Path(build_dir)
    for language in ("en", "zh-CN"):
        localized = build_root / f"{language}.lproj"
        localized.mkdir()
        shutil.copy2(ROOT / f"Resources/Localization/{language}.lproj/Host.strings", localized / "Host.strings")

    sources = []
    for name, body in (
        ("LifecycleJourney.swift", LIFECYCLE_SWIFT),
        ("PathValidationJourney.swift", PATH_VALIDATION_SWIFT),
        ("BatchDeleteJourney.swift", BATCH_DELETE_SWIFT),
        ("RenameCompletionJourney.swift", RENAME_SWIFT),
        ("RetentionJourney.swift", RETENTION_SWIFT),
        ("Main.swift", MAIN_SWIFT),
    ):
        path = build_root / name
        path.write_text(body, encoding="utf-8")
        sources.append(path)

    binary = build_root / "save_manager_fixture"
    compile_swift_test(
        harness_sources=[
            ROOT / "tests/fixtures/swift/InMemoryDefaults.swift",
            ROOT / "tests/fixtures/swift/NativeAccessibility.swift",
            *sources,
        ],
        output=binary,
        swiftc=SWIFTC,
        cwd=ROOT,
    )

    failures: list[str] = []

    with tempfile.TemporaryDirectory(prefix="mgt-save-manager-behavior-") as td:
        base = Path(td)
        worker_path = base / "worker.py"
        target_source = base / "target.c"
        target_binary = base / "FixtureTarget" / "mgt_save_tgt"
        target_binary.parent.mkdir(parents=True)
        target_source.write_text(
            "#include <unistd.h>\nint main(void) { for (int i = 0; i < 30; ++i) sleep(1); return 0; }\n",
            encoding="utf-8",
        )
        subprocess.run([CLANG, str(target_source), "-o", str(target_binary)], check=True)
        target_suffix = f"{base.resolve().name}/FixtureTarget/mgt_save_tgt"
        worker_path.write_text(textwrap.dedent(LIFECYCLE_WORKER), encoding="utf-8")
        home = base / "effective-home"
        recovery = home / "Library/Application Support/MacGamingTrainer/test/transactions/.rollback-fixture"
        recovery.mkdir(parents=True)
        _run_journey(
            [str(binary), "lifecycle", FixtureWorker(PYTHON), str(worker_path), str(recovery), FixtureWorker(str(target_binary)), target_suffix],
            journey="native.core_save_manager_lifecycle_u01_u02.1",
            home=home,
            failures=failures,
        )

    with tempfile.TemporaryDirectory(prefix="mgt-save-path-validation-") as td:
        base = Path(td)
        root = base / "trainer-data"
        outside = base / "outside"
        home = base / "home"
        root.mkdir()
        outside.mkdir()
        home.mkdir()
        _run_journey(
            [str(binary), "path-validation", str(root), str(outside)],
            journey="native.core_save_manager_lifecycle_u01_u02.2",
            home=home,
            failures=failures,
        )

    with tempfile.TemporaryDirectory(prefix="mgt-save-batch-delete-") as td:
        base = Path(td)
        worker_path = base / "worker.py"
        home = base / "home"
        home.mkdir()
        worker_path.write_text(textwrap.dedent(BATCH_DELETE_WORKER), encoding="utf-8")
        _run_journey(
            [str(binary), "batch-delete", FixtureWorker(PYTHON), str(worker_path)],
            journey="native.core_save_batch_delete",
            home=home,
            failures=failures,
        )

    with tempfile.TemporaryDirectory(prefix="mgt-save-rename-completion-") as td:
        base = Path(td)
        worker_path = base / "worker.py"
        home = base / "home"
        home.mkdir()
        worker_path.write_text(textwrap.dedent(RENAME_WORKER), encoding="utf-8")
        _run_journey(
            [str(binary), "rename", FixtureWorker(PYTHON), str(worker_path)],
            journey="native.core_save_rename_completion",
            home=home,
            failures=failures,
        )

    with tempfile.TemporaryDirectory(prefix="mgt-retention-controls-") as td:
        base = Path(td)
        worker_path = base / "worker.py"
        home = base / "home"
        home.mkdir()
        worker_path.write_text("BACKEND_PATH = " + repr(str(ROOT / "Backend")) + "\n" + RETENTION_WORKER, encoding="utf-8")
        _run_journey(
            [str(binary), "retention", FixtureWorker(PYTHON), str(worker_path)],
            journey="native.core_save_retention_controls",
            home=home,
            failures=failures,
        )

    if failures:
        raise SystemExit(
            f"{len(failures)} core save manager journey(s) failed: " + "; ".join(failures)
        )
