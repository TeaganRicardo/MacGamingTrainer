import AppKit
import Foundation
import SwiftUI
import TrainerCore

enum DeadCellsValue: Decodable, Equatable {
    case boolean(Bool)
    case integer(Int)
    case number(Double)
    case text(String)

    init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer()
        if let boolean = try? value.decode(Bool.self) {
            self = .boolean(boolean)
        } else if let integer = try? value.decode(Int.self) {
            self = .integer(integer)
        } else if let number = try? value.decode(Double.self), number.isFinite {
            self = .number(number)
        } else {
            self = .text(try value.decode(String.self))
        }
    }

    var payload: Any {
        switch self {
        case .boolean(let value): value
        case .integer(let value): value
        case .number(let value): value
        case .text(let value): value
        }
    }

    func matches(_ other: DeadCellsValue) -> Bool {
        switch (self, other) {
        case (.integer(let integer), .number(let number)), (.number(let number), .integer(let integer)):
            Double(integer) == number
        default: self == other
        }
    }

    var display: String {
        switch self {
        case .boolean: ""
        case .integer(let value): String(value)
        case .number(let value): String(value)
        case .text(let value): value
        }
    }
}

struct DeadCellsField: Decodable, Identifiable {
    let id: String
    let category: String
    let titleKey: String
    let nativeName: String?
    let kind: String
    let minimum: Double?
    let maximum: Double?
    let value: DeadCellsValue
    let original: DeadCellsValue?
    let staged: Bool?
    let editable: Bool?

    func parse(_ text: String) -> DeadCellsValue? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch kind {
        case "integer":
            guard let parsed = Int(trimmed), contains(Double(parsed)) else { return nil }
            return .integer(parsed)
        case "number":
            guard let parsed = Double(trimmed), contains(parsed) else { return nil }
            return .number(parsed)
        case "text": return .text(text)
        default: return nil
        }
    }

    private func contains(_ number: Double) -> Bool {
        number.isFinite && number >= (minimum ?? -.infinity) && number <= (maximum ?? .infinity)
    }
}

struct DeadCellsSaveSource: Decodable, Hashable, Identifiable {
    let rootId: String
    let relativePath: String
    let fileName: String

    var id: String { "\(rootId):\(relativePath)" }

    var identity: [String: String] { ["rootId": rootId, "relativePath": relativePath] }
}

struct DeadCellsSaveReceipt: Decodable {
    let previousSnapshotId: String
}

struct DeadCellsSaveWorkspace: Decodable {
    let workspaceId: String
    let baselineGeneration: String
    let rows: [DeadCellsField]
    let warnings: [String]
    let pendingCount: Int
    let receipt: DeadCellsSaveReceipt?
}

struct DeadCellsLiveState: Decodable {
    let phase: String
    let rows: [DeadCellsField]
    let spawnedItem: String?
    let spawnedLevel: Int?
}

private struct DeadCellsInventory: Decodable {
    let sources: [DeadCellsSaveSource]
}

struct DeadCellsWorkshopCatalog: Decodable {
    let sourcePath: String
    let rules: [DeadCellsField]
    let itemNames: [String: [String: String]]
    let equipment: [String]
}

private struct DeadCellsExportReceipt: Decodable {
    let folder: String
}

@MainActor
final class DeadCellsModel: ObservableObject, TrainerHostModel {
    @Published private(set) var catalog: DeadCellsWorkshopCatalog?
    @Published private(set) var workshopDraft: [String: DeadCellsValue] = [:]
    @Published private(set) var exportFolder: URL?
    @Published private(set) var sources: [DeadCellsSaveSource] = []
    @Published private(set) var selectedSource: DeadCellsSaveSource?
    @Published private(set) var workspace: DeadCellsSaveWorkspace?
    @Published private(set) var saveError: TrainerTextToken?
    @Published private(set) var workshopError: TrainerTextToken?
    @Published private(set) var live: DeadCellsLiveState?
    @Published private(set) var liveError: TrainerTextToken?

    private let services: TrainerModuleServices
    private let editor: TrainerStructuredSaveEditorClient
    private var statusObserver: UUID?
    private var archiveURL: URL?

    init(services: TrainerModuleServices) {
        self.services = services
        editor = TrainerStructuredSaveEditorClient(
            session: services.session,
            closeCommand: DeadCellsCommand.saveEditorClose.rawValue,
            closeTimeout: DeadCellsCommand.saveEditorClose.timeout
        )
        statusObserver = services.session.observeStatus { [weak self] _, _ in
            self?.objectWillChange.send()
        }
        editor.onLifecycleExpired = { [weak self] in
            guard let self else { return }
            if self.workspace != nil {
                self.saveError = TrainerTextToken(key: "deadcells.error.workspaceClosed")
            }
            self.workspace = nil
        }
    }

    isolated deinit {
        if let statusObserver { services.session.removeStatusObserver(statusObserver) }
    }

    var connected: Bool { live?.phase == "ready" }
    var statusTitle: TrainerTextToken { TrainerTextToken(key: connected ? "deadcells.live.ready" : "deadcells.status.files") }
    var connectionDetailText: TrainerTextToken { TrainerTextToken(key: "deadcells.status.detail") }
    var backendReady: Bool {
        services.backendStatus.backendAvailable && services.backendStatus.protocolCompatible
    }
    var busy: Bool { services.backendStatus.busy || editor.busy }
    var hostActionsEnabled: Bool { backendReady && !busy }
    var gameRunning: Bool { services.targetObservation.isRunning }
    var canWriteSave: Bool { hostActionsEnabled && workspace != nil && editor.documentCurrent && !gameRunning }
    var recoveryPath: String? { editor.recoveryPath }

    var launchActionFromHost: (@MainActor () -> Void)? {
        {
            guard let url = URL(string: "steam://run/588650") else { return }
            NSWorkspace.shared.open(url)
        }
    }

    func backendPayloadTarget(_ payload: [String: Any]) -> TrainerBackendPayloadTarget { .independent }
    func connectFromHost(reason: TrainerHostConnectReason) {
        if reason == .manual { gameRunning ? refreshLive() : refreshFromHost() }
    }
    func disconnectFromHost() {
        live = nil
        liveError = nil
    }

    func hostTargetLifetimeChanged(observation: TrainerTargetObservation) {
        if !observation.isRunning {
            live = nil
            liveError = nil
        }
        objectWillChange.send()
    }

    func backendDidStart() { refreshFromHost() }
    func backendWillRestart() { disconnectFromHost() }

    func refreshFromHost() {
        guard backendReady else { return }
        if gameRunning, live != nil {
            refreshLive()
            return
        }
        refreshSources()
        loadWorkshop()
    }

    func launchLive() { sendLive(.liveLaunch) }

    func refreshLive() { sendLive(.liveState) }

    func changeLive(_ field: DeadCellsField, value: DeadCellsValue) {
        guard connected, !field.value.matches(value) else { return }
        sendLive(.liveSet, params: ["field": field.id, "value": value.payload])
    }

    func spawnEquipment(_ itemID: String, level: Int) {
        guard connected else { return }
        sendLive(.liveSpawn, params: ["itemId": itemID, "level": level])
    }

    private func sendLive(_ command: DeadCellsCommand, params: [String: Any] = [:]) {
        guard hostActionsEnabled else { return }
        send(command, params: params, operation: "deadcells.live.title") { [weak self] reply in
            guard let self else { return }
            if let state = Self.decode(DeadCellsLiveState.self, reply) {
                self.live = state
                self.liveError = nil
            } else {
                self.live = nil
                self.liveError = self.errorToken(reply)
            }
        }
    }

    func refreshSources() {
        guard backendReady else { return }
        send(.saveEditorInventory, operation: "deadcells.save.refresh") { [weak self] reply in
            guard let self else { return }
            if let inventory = Self.decode(DeadCellsInventory.self, reply) {
                self.sources = inventory.sources
            } else if !reply.success {
                self.saveError = self.errorToken(reply)
            }
        }
    }

    func open(_ source: DeadCellsSaveSource) {
        guard hostActionsEnabled, workspace?.pendingCount ?? 0 == 0 else { return }
        let oldID = editor.workspaceID
        let oldGeneration = editor.documentBackendGeneration
        workspace = nil
        editor.send(
            DeadCellsCommand.saveEditorOpen.rawValue,
            params: ["source": source.identity],
            operation: "deadcells.save.open",
            timeout: DeadCellsCommand.saveEditorOpen.timeout,
            bindsWorkspace: false,
            isOpenCommand: true,
            onReply: { [weak self] reply in
                guard let self else { return }
                if let opened = Self.decode(DeadCellsSaveWorkspace.self, reply) {
                    self.selectedSource = source
                    self.install(opened)
                    self.editor.releasePreviousWorkspace(oldID, capturedGeneration: oldGeneration)
                } else {
                    self.saveError = self.errorToken(reply)
                }
            },
            onTransportFailure: { [weak self] failure in self?.saveError = failure.token },
            onCompletion: { [weak self] _ in self?.objectWillChange.send() }
        )
    }

    func stage(_ field: DeadCellsField, value: DeadCellsValue) {
        guard canWriteSave, !field.value.matches(value) else { return }
        sendEditor(.saveEditorStage, params: ["entryId": field.id, "operation": "set", "value": value.payload],
                   operation: "deadcells.save.stage")
    }

    func discard() {
        guard hostActionsEnabled, editor.documentCurrent else { return }
        sendEditor(.saveEditorCancel, operation: "deadcells.save.discard")
    }

    func apply() {
        guard canWriteSave, (workspace?.pendingCount ?? 0) > 0 else { return }
        sendEditor(.saveEditorApply, operation: "deadcells.save.apply")
    }

    func loadWorkshop(from archive: URL? = nil) {
        guard backendReady else { return }
        let selection = archive ?? archiveURL
        let params = selection.map { ["sourcePath": $0.path] } ?? [:]
        send(.workshopCatalog, params: params, operation: "deadcells.mod.read") { [weak self] reply in
            guard let self else { return }
            if let read = Self.decode(DeadCellsWorkshopCatalog.self, reply) {
                if self.catalog?.sourcePath != read.sourcePath {
                    self.workshopDraft = [:]
                    self.exportFolder = nil
                } else {
                    let available = Set(read.rules.map(\.id))
                    self.workshopDraft = self.workshopDraft.filter { available.contains($0.key) }
                }
                self.archiveURL = selection
                self.catalog = read
                self.workshopError = nil
            } else {
                self.workshopError = self.errorToken(reply)
            }
        }
    }

    func changeWorkshop(_ field: DeadCellsField, value: DeadCellsValue) {
        if value.matches(field.value) {
            workshopDraft.removeValue(forKey: field.id)
        } else {
            workshopDraft[field.id] = value
        }
    }

    func resetWorkshop() { workshopDraft = [:] }

    func export(to destination: URL) {
        guard hostActionsEnabled, let catalog, !workshopDraft.isEmpty else { return }
        send(
            .workshopExport,
            params: ["sourcePath": catalog.sourcePath, "destination": destination.path,
                     "changes": workshopDraft.mapValues(\.payload)],
            operation: "deadcells.mod.export",
            announceSuccess: true
        ) { [weak self] reply in
            guard let self else { return }
            if let receipt = Self.decode(DeadCellsExportReceipt.self, reply) {
                self.exportFolder = URL(fileURLWithPath: receipt.folder, isDirectory: true)
                self.workshopError = nil
            } else {
                self.workshopError = self.errorToken(reply)
            }
        }
    }

    private func sendEditor(_ command: DeadCellsCommand, params: [String: Any] = [:], operation: String) {
        let applying = command == .saveEditorApply
        editor.send(
            command.rawValue,
            params: params,
            operation: operation,
            announceSuccess: applying,
            timeout: command.timeout,
            sendBaseline: true,
            isApplyCommand: applying,
            onReply: { [weak self] reply in
                guard let self else { return }
                if let updated = Self.decode(DeadCellsSaveWorkspace.self, reply) {
                    self.install(updated)
                } else {
                    self.saveError = self.errorToken(reply)
                }
            },
            onTransportFailure: { [weak self] failure in
                guard let self else { return }
                if applying && failure.outcomeUnknown { self.workspace = nil }
                self.saveError = failure.token
            },
            onCompletion: { [weak self] _ in self?.objectWillChange.send() }
        )
    }

    private func install(_ document: DeadCellsSaveWorkspace) {
        editor.bind(workspaceID: document.workspaceId, baselineGeneration: document.baselineGeneration)
        if document.receipt != nil { editor.clearRecoveryPath() }
        workspace = document
        saveError = nil
    }

    private func send(
        _ command: DeadCellsCommand,
        params: [String: Any] = [:],
        operation: String,
        announceSuccess: Bool = false,
        reply: @escaping (BackendReply) -> Void
    ) {
        services.session.send(
            command.rawValue, params: params, operation: operation,
            announceSuccess: announceSuccess, timeout: command.timeout,
            requiresTrustedTarget: command.requiresTrustedTarget(connected: false), reply: reply
        )
    }

    private func errorToken(_ reply: BackendReply) -> TrainerTextToken {
        guard let failure = reply.failure else { return TrainerTextToken(key: "deadcells.error.invalidReply") }
        return TrainerTextToken(key: failure.presentation, arguments: failure.presentationArguments)
    }

    private static func decode<T: Decodable>(_ type: T.Type, _ reply: BackendReply) -> T? {
        guard reply.success, let result = reply.result else { return nil }
        return TrainerStructuredSaveEditorClient.decode(type, from: result)
    }
}
