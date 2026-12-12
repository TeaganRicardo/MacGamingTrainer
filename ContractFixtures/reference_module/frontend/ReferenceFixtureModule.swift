import Foundation
import SwiftUI
import TrainerCore

enum ReferenceFixturePresentation {
    private static let table = TrainerModuleStringTable(
        moduleID: ReferenceFixtureGameModule.descriptor.id,
        resolveArgumentKeys: true
    )

    static func text(
        _ key: String,
        arguments: [String] = [],
        language: TrainerPresentationLanguage
    ) -> String {
        table.string(key, language: language, arguments: arguments)
    }
}

enum ReferenceFixtureShortcutAction: String, CaseIterable {
    case toggleFeature
    case disableAll

    var labelKey: String {
        "referenceFixture.shortcut.\(rawValue)"
    }

    var icon: String {
        switch self {
        case .toggleFeature: TrainerSemanticIcon.Concept.controls
        case .disableAll: TrainerSemanticIcon.Tool.disableAll
        }
    }

    var isEditable: Bool {
        self != .disableAll
    }
}

/// The module's standard cheats, declared once and drawn by Core's cheat
/// renderers. The backend declares the same entries in `cheats.py`.
enum ReferenceFixtureCheats {
    static let sampleFeature = TrainerCheatDefinition(
        id: "sampleFeature",
        kind: .toggle,
        label: .key("referenceFixture.feature.sample"),
        icon: TrainerSemanticIcon.Concept.controls,
        action: TrainerCheatActionSpec(command: ReferenceFixtureCommand.setEnabled.rawValue, valueParam: "value"),
        shortcutID: ReferenceFixtureShortcutAction.toggleFeature.rawValue
    )

    static let catalog = TrainerCheatCatalog(definitions: [sampleFeature])
}

/// Sections run Values, Common Controls, any game-specific sections, then
/// Game Management. Section IDs follow `<id>-workbench-<section>`.
enum ReferenceFixtureWorkbenchSection: String, CaseIterable {
    case values
    case common
    case management

    var id: String { "\(ReferenceFixtureGameModule.descriptor.id)-workbench-\(rawValue)" }
    var titleKey: String { "referenceFixture.section.\(rawValue)" }

    var item: TrainerWorkbenchSectionItem {
        switch self {
        case .values:
            TrainerWorkbenchSectionItem(id: id, titleKey: titleKey, icon: TrainerSemanticIcon.Section.metrics)
        case .common:
            TrainerWorkbenchSectionItem(id: id, titleKey: titleKey, icon: TrainerSemanticIcon.Section.general)
        case .management:
            TrainerWorkbenchSectionItem(
                id: id,
                titleKey: titleKey,
                icon: TrainerSemanticIcon.Section.settings,
                separatedFromPrevious: true
            )
        }
    }
}

struct ReferenceFixtureShortcutStore {
    static let orderedActions = ReferenceFixtureCheats.catalog.definitions.compactMap { definition in
        definition.shortcutID.map { ReferenceFixtureShortcutAction(rawValue: $0)! }
    } + [.disableAll]
    private var core: TrainerShortcutStore<ReferenceFixtureShortcutAction>

    static func defaultLayout() -> [ReferenceFixtureShortcutAction: HotkeyChord] {
        TrainerHotkeyLayout.defaultLayout(
            orderedActions: orderedActions,
            dedicated: [.disableAll: TrainerHotkeyLayout.disableAllChord]
        )
    }

    init(defaults: UserDefaults = .standard) {
        self.core = TrainerShortcutStore(
            orderedActions: Self.orderedActions,
            defaultLayout: Self.defaultLayout(),
            lockedActions: [.disableAll: TrainerHotkeyLayout.disableAllChord],
            storage: TrainerShortcutStorage(
                moduleID: ReferenceFixtureGameModule.descriptor.id,
                defaults: defaults
            )
        )
    }

    func chord(_ action: ReferenceFixtureShortcutAction) -> HotkeyChord {
        core.chord(action)
    }

    mutating func set(
        _ action: ReferenceFixtureShortcutAction,
        chord proposed: HotkeyChord
    ) -> TrainerShortcutSetResult<ReferenceFixtureShortcutAction> {
        core.set(action, chord: proposed)
    }

    var canEdit: Bool { core.canEdit }

    @discardableResult
    mutating func reset() -> Bool {
        core.reset()
    }

    func payload() -> [String: Any] {
        core.payload()
    }

    @discardableResult
    mutating func applyProfile(_ values: [String: Any]) -> TrainerShortcutProfileApplyResult {
        core.applyProfile(values)
    }
}

enum ReferenceFixtureRequest {
    case status
    case connect
    case disconnect
    case setEnabled(Bool)
    case disableAll
    case listProfiles
    case saveProfile(name: String, shortcuts: [String: Any])
    case loadProfile(name: String)
    case deleteProfile(name: String)
    case diagnostics
    case fail

    var command: ReferenceFixtureCommand {
        switch self {
        case .status: .status
        case .connect: .connect
        case .disconnect: .disconnect
        case .setEnabled: .setEnabled
        case .disableAll: .disableAll
        case .listProfiles: .listProfiles
        case .saveProfile: .saveProfile
        case .loadProfile: .loadProfile
        case .deleteProfile: .deleteProfile
        case .diagnostics: .diagnostics
        case .fail: .fail
        }
    }

    var params: [String: Any] {
        switch self {
        case .setEnabled(let value):
            return ["value": value]
        case .saveProfile(let name, let shortcuts):
            return ["name": name, "shortcuts": shortcuts]
        case .loadProfile(let name), .deleteProfile(let name):
            return ["name": name]
        case .status, .connect, .disconnect, .disableAll, .listProfiles, .diagnostics, .fail:
            return [:]
        }
    }
}

/// Observation tracks each stored property a view reads, so a change redraws
/// only the views that read it. The Host tracks only the `TrainerHostModel`
/// requirements. Mark bookkeeping that no view shows `@ObservationIgnored`.
@Observable
final class ReferenceFixtureModel: TrainerHostModel {
    private(set) var connected = false
    /// What the backend last reported.
    private(set) var enabled = false
    /// Queued toggles; each request settles only its own entry.
    private var pendingFeature: TrainerDesiredIntents<Bool>?
    private(set) var profiles: [TrainerProfileEntry] = []
    private(set) var diagnostics: [TrainerDiagnosticCheck] = []
    private(set) var shortcutRegistrationFailure: TrainerHotkeyRegistrationFailure?
    private(set) var profileShortcutWarning: TrainerTextToken?
    private(set) var sampleIssueArgument: String?
    /// The session's status, copied so that only views showing busy state or
    /// errors redraw when it changes.
    private(set) var backendStatus: TrainerBackendStatus
    var searchQuery = ""
    var shortcutSettingsPresented = false
    var profilesPresented = false
    var diagnosticsPresented = false

    private let services: TrainerModuleServices
    @ObservationIgnored private var statusObserver: UUID?
    private var shortcuts: ReferenceFixtureShortcutStore
    @ObservationIgnored private lazy var hotkeys = services.makeHotkeys(registrationChanged: { [weak self] failure in
        self?.shortcutRegistrationFailure = failure
    }) { [weak self] action in
        self?.performShortcut(action)
    }

    private var backendSession: TrainerBackendSession { services.session }
    func makeSaveEditorWindow(snapshotID: String? = nil) -> TrainerToolWindowContent {
        TrainerSaveEditorModel.makeWindow(
            session: backendSession,
            snapshotID: snapshotID,
            titleKey: "referenceFixture.saveEditor.title"
        )
    }

    var feedbackCenter: TrainerFeedbackCenter { services.feedback }
    var diagnosticsService: TrainerDiagnosticsService { services.diagnostics }
    var backendAvailable: Bool { backendStatus.backendAvailable }
    var busy: Bool { backendStatus.busy }
    var canUseBackend: Bool { saveEditorUnavailableKey == nil }

    var saveEditorUnavailableKey: String? {
        if !backendAvailable { return "host.backend.error.unavailable" }
        if !backendStatus.protocolCompatible { return "host.backend.error.protocolMismatch" }
        return nil
    }

    // Language-neutral tokens resolved against the Host / module presentation layer.
    var statusTitle: TrainerTextToken {
        TrainerTextToken(key: connected ? "host.connected" : "host.disconnected")
    }
    var connectionDetailText: TrainerTextToken { TrainerTextToken(key: "host.gameLibrary") }
    var hostActionsEnabled: Bool { backendActionUnavailableKey == nil }
    var canAcceptRuntimeAction: Bool { !busy && !backendStatus.requiresTargetRestart }

    var backendActionUnavailableKey: String? {
        if !backendAvailable { return "host.backend.error.unavailable" }
        if !backendStatus.protocolCompatible { return "host.backend.error.protocolMismatch" }
        if busy { return "referenceFixture.action.backendBusy" }
        return nil
    }

    /// Core answers from the command contract for the backend, target
    /// ownership and an unknown outcome. The module adds its own request lane.
    /// A control, its shortcut and its search result all read this.
    func unavailableReason(_ command: ReferenceFixtureCommand) -> TrainerTextToken? {
        backendStatus.admissionIssue(for: command, connected: connected)
            ?? (busy ? TrainerTextToken(key: "referenceFixture.action.backendBusy") : nil)
    }

    /// A desired edit queues behind requests in flight, so only Core's answer
    /// holds it back.
    var featureUnavailableReason: TrainerTextToken? {
        backendStatus.admissionIssue(for: ReferenceFixtureCommand.setEnabled, connected: connected)
    }

    /// The newest queued value, else what the backend reported.
    var featureEnabled: Bool { pendingFeature?.visible ?? enabled }

    var hostCurrentIssues: [TrainerCurrentIssue] {
        guard let sampleIssueArgument else { return [] }
        return [
            TrainerCurrentIssue(
                id: "referenceFixture.sampleIssue",
                text: TrainerTextToken(key: "referenceFixture.issue.sample", arguments: [sampleIssueArgument])
            ),
        ]
    }

    init(services: TrainerModuleServices, defaults: UserDefaults = .standard) {
        self.services = services
        self.shortcuts = ReferenceFixtureShortcutStore(defaults: defaults)
        backendStatus = services.backendStatus
        statusObserver = services.session.observeStatus { [weak self] _, current in
            self?.backendStatus = current
        }
        installShortcuts()
    }

    isolated deinit {
        if let statusObserver { services.session.removeStatusObserver(statusObserver) }
    }

    func connectFromHost(reason: TrainerHostConnectReason) {
        guard !connected, hostActionsEnabled else { return }
        send(.connect, operation: "host.connectGame")
    }

    func disconnectFromHost() {
        guard connected, hostActionsEnabled else { return }
        send(.disconnect, operation: "host.disconnectGame")
    }

    func backendDidStart() { refreshFromHost() }

    func refreshFromHost() {
        send(.status, operation: "host.refreshStatus", announceSuccess: false)
    }

    func setEnabled(_ value: Bool) {
        // Queue first: a request refused before it is sent settles here too.
        let entry = TrainerDesiredIntents<Bool>.Entry(id: UUID(), value: value)
        var intents = pendingFeature ?? .init(acknowledged: enabled)
        intents.enqueue(entry)
        pendingFeature = intents
        send(
            .setEnabled(value),
            operation: value ? "host.feature.enable" : "host.feature.disable",
            completion: { [weak self] _ in
                // The reply has been applied; only this request's entry retires.
                guard let self, var intents = self.pendingFeature, intents.settle(entry.id) else { return }
                self.pendingFeature = intents.pending.isEmpty ? nil : intents
            }
        )
    }

    /// The fixture applies an acknowledged intent immediately while connected.
    func featurePresentation(_ cheat: TrainerCheatDefinition) -> TrainerFeaturePresentation {
        let supported = cheat.id == ReferenceFixtureCheats.sampleFeature.id
        let observedEnabled = supported && enabled
        let unavailableReason = featureUnavailableReason
        return TrainerFeaturePresentation(
            enabled: supported && featureEnabled,
            supported: supported,
            connected: connected,
            active: connected && observedEnabled,
            dormant: false,
            activationPending: supported && pendingFeature != nil,
            canActivate: connected,
            canEditDesired: unavailableReason == nil,
            unavailableReason: unavailableReason
        )
    }

    func toggle(_ cheat: TrainerCheatDefinition) {
        guard cheat.id == ReferenceFixtureCheats.sampleFeature.id else { return }
        setEnabled(!featureEnabled)
    }

    func disableAll() {
        guard unavailableReason(.disableAll) == nil else { return }
        send(.disableAll, operation: "host.disableAll")
    }

    func listProfiles() {
        send(.listProfiles, operation: "referenceFixture.manage.profiles", announceSuccess: false)
    }

    func saveProfile(_ name: String, completion: ((Bool) -> Void)? = nil) {
        send(
            .saveProfile(name: name, shortcuts: shortcuts.payload()),
            operation: "referenceFixture.profile.save",
            completion: completion
        )
    }

    func loadProfile(_ name: String) {
        guard unavailableReason(.loadProfile) == nil else { return }
        profileShortcutWarning = nil
        send(.loadProfile(name: name), operation: "referenceFixture.profile.load")
    }

    func deleteProfile(_ name: String) {
        send(.deleteProfile(name: name), operation: "host.delete")
    }

    func clearProfileShortcutWarning() {
        profileShortcutWarning = nil
    }

    func runDiagnostics() {
        send(.diagnostics, operation: "referenceFixture.manage.diagnostics", announceSuccess: false)
    }

    func openDiagnostics() {
        guard hostActionsEnabled else { return }
        diagnosticsPresented = true
        runDiagnostics()
    }

    func exportDiagnostics(saveHandler: TrainerDiagnosticsService.ExportSaveHandler? = nil) {
        send(
            .diagnostics,
            operation: "referenceFixture.diagnostics.export",
            announceSuccess: false,
            reply: { [weak self] reply in
                self?.services.exportDiagnosticReply(reply, report: { $0["diagnostics"] as? [String: Any] },
                                                     saveHandler: saveHandler)
            }
        )
    }

    func reportSampleFeedback(argument: String, tone: TrainerFeedbackTone = .warning) {
        sampleIssueArgument = argument
        services.feedback.syncCurrentIssues()
        services.feedback.present("referenceFixture.issue.sample", arguments: [argument], tone: tone)
    }

    func clearSampleFeedback() {
        sampleIssueArgument = nil
        services.feedback.syncCurrentIssues()
        services.feedback.clearNotice()
    }

    func shortcutText(_ action: ReferenceFixtureShortcutAction) -> String {
        shortcuts.chord(action).displayText
    }

    @discardableResult
    func setShortcut(_ action: ReferenceFixtureShortcutAction, chord: HotkeyChord) -> TrainerShortcutAssignmentResult {
        switch shortcuts.set(action, chord: chord) {
        case .applied:
            installShortcuts()
            return .applied
        case .conflict(let conflict):
            return .conflict(actionID: conflict.rawValue)
        case .storageUnavailable:
            return .rejected(messageKey: "host.hotkeys.layoutUnavailable")
        }
    }

    func resetShortcuts() {
        guard shortcuts.reset() else { return }
        installShortcuts()
    }

    var shortcutEditingUnavailableKey: String? {
        shortcuts.canEdit ? nil : "host.hotkeys.layoutUnavailable"
    }

    private func installShortcuts() {
        hotkeys.register(
            ReferenceFixtureShortcutStore.orderedActions.map {
                HotkeyBinding(actionID: $0.rawValue, chord: shortcuts.chord($0))
            }
        )
    }

    private func performShortcut(_ rawValue: String) {
        guard !shortcutSettingsPresented, let action = ReferenceFixtureShortcutAction(rawValue: rawValue) else {
            return
        }
        switch action {
        case .toggleFeature:
            guard featureUnavailableReason == nil else { return }
            setEnabled(!featureEnabled)
        case .disableAll:
            disableAll()
        }
    }

    func send(
        _ request: ReferenceFixtureRequest,
        operation: String,
        announceSuccess: Bool = true,
        started: (() -> Void)? = nil,
        reply: ((BackendReply) -> Void)? = nil,
        completion: ((Bool) -> Void)? = nil
    ) {
        backendSession.send(
            request.command,
            connected: connected,
            params: request.params,
            operation: operation,
            announceSuccess: announceSuccess,
            started: started,
            reply: reply,
            completion: completion
        )
    }

    /// The rejected reply described an earlier target. Read the state again
    /// under the current one rather than keep showing what it replaced.
    func applyStaleBackendPayload(_ payload: [String: Any]) {
        applyProfileMetadata(payload)
        refreshFromHost()
    }

    private func applyProfileMetadata(_ payload: [String: Any]) {
        if let rows = payload["profiles"],
           let data = try? JSONSerialization.data(withJSONObject: rows),
           let decoded = try? JSONDecoder().decode([TrainerProfileEntry].self, from: data)
        {
            profiles = decoded
        }
        if let profileShortcuts = payload["shortcuts"] as? [String: Any] {
            switch shortcuts.applyProfile(profileShortcuts) {
            case .applied:
                profileShortcutWarning = nil
                installShortcuts()
            case .unsupportedLayoutVersion(let version):
                profileShortcutWarning = TrainerTextToken(
                    key: "referenceFixture.error.profileShortcutLayoutUnsupported",
                    arguments: [String(version)]
                )
            case .invalidLayoutVersion:
                profileShortcutWarning = TrainerTextToken(key: "host.hotkeys.profileLayoutInvalid")
            case .storageUnavailable:
                profileShortcutWarning = TrainerTextToken(key: "host.hotkeys.layoutUnavailable")
            }
        }
    }

    func applyBackendPayload(_ payload: [String: Any]) {
        applyProfileMetadata(payload)
        if let report = payload["diagnostics"] as? [String: Any],
           let checks = report["checks"] as? [[String: Any]]
        {
            diagnostics = checks.compactMap(TrainerDiagnosticCheck.decode)
        }
        if let connected = payload["connected"] as? Bool {
            self.connected = connected
        }
        if let enabled = payload["enabled"] as? Bool {
            self.enabled = enabled
        }
    }

    func hostTargetLifetimeChanged(observation: TrainerTargetObservation) { diagnostics = [] }

    func backendDidStop() {
        diagnostics = []
        connected = false
        enabled = false
        // The requests the stopped backend held are gone.
        pendingFeature = nil
    }
}

@MainActor
enum ReferenceFixtureLocalizationProbe {
    static func hostGameLibrary(using localization: TrainerLocalizationStore) -> String {
        localization.localized("host.gameLibrary")
    }

    static func hostConnectionStatus(
        connected: Bool,
        using localization: TrainerLocalizationStore
    ) -> String {
        localization.presentation(connected ? "host.connected" : "host.disconnected")
    }
}

/// The page is one view per workbench section. Each section reads only the
/// model state it shows, so a change redraws that section, not the page. The
/// page itself reads only the sheet flags from the model.
struct ReferenceFixtureContent: View {
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @Bindable var model: ReferenceFixtureModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(ReferenceFixtureLocalizationProbe.hostGameLibrary(using: localization))
                .font(.caption)
                .foregroundStyle(.secondary)
            ReferenceFixtureValuesSection(model: model)
            ReferenceFixtureCommonControlsSection(model: model)
            ReferenceFixtureManagementSection()
        }
        .sheet(isPresented: $model.shortcutSettingsPresented) {
            ReferenceFixtureShortcutSettingsView(model: model)
        }
        .sheet(isPresented: $model.profilesPresented) {
            ReferenceFixtureProfileManagerView(model: model)
        }
        .sheet(isPresented: $model.diagnosticsPresented) {
            ReferenceFixtureDiagnosticsView(model: model)
        }
        .background {
            TrainerGamePageVisibilityObserver { visible in
                if !visible {
                    model.shortcutSettingsPresented = false
                    model.profilesPresented = false
                    model.diagnosticsPresented = false
                }
            }
        }
    }
}

private struct ReferenceFixtureValuesSection: View {
    private enum MetricField: Hashable {
        case profileCount
    }

    @EnvironmentObject private var localization: TrainerLocalizationStore
    @Environment(\.trainerTheme) private var theme
    let model: ReferenceFixtureModel
    @State private var focusedMetric: MetricField?
    @State private var metricDrafts = TrainerObservedDrafts<MetricField>([.profileCount: "0"])

    var body: some View {
        TrainerMetricGrid {
            TrainerCounterMetricCard(
                title: localization.string("referenceFixture.metric.profiles"),
                icon: TrainerSemanticIcon.Tool.profiles,
                tint: theme.accent,
                text: $metricDrafts.binding(.profileCount),
                focus: $focusedMetric,
                focusValue: .profileCount,
                detail: localization.string("referenceFixture.metric.profilesDetail"),
                editable: false
            )
        }
        .trainerSectionTarget(ReferenceFixtureWorkbenchSection.values.id)
        .trainerObservedDrafts(
            $metricDrafts,
            observed: [.profileCount: String(model.profiles.count)],
            focused: focusedMetric
        )
    }
}

/// Common Controls: the catalog's toggles in visible order, which is also the
/// order of their default hotkeys.
private struct ReferenceFixtureCommonControlsSection: View {
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @Environment(\.trainerTheme) private var theme
    let model: ReferenceFixtureModel

    var body: some View {
        VStack(spacing: 1) {
            ForEach(ReferenceFixtureCheats.catalog.definitions(ofKind: .toggle)) { cheat in
                TrainerCheatToggleRow(
                    definition: cheat,
                    state: model.featurePresentation(cheat)
                        .trainerControlState(using: theme, localization: localization),
                    shortcutText: cheat.shortcutID
                        .flatMap(ReferenceFixtureShortcutAction.init(rawValue:))
                        .map(model.shortcutText)
                ) {
                    model.toggle(cheat)
                }
            }
        }
        .trainerGroupedRows()
        .trainerSectionTarget(ReferenceFixtureWorkbenchSection.common.id)
    }
}

/// The Host builds these groups and redraws them when its own state changes.
private struct ReferenceFixtureManagementSection: View {
    @Environment(\.trainerManagementGroups) private var managementGroups

    var body: some View {
        TrainerManagementGroups(groups: managementGroups)
            .trainerPanel()
            .trainerSectionTarget(ReferenceFixtureWorkbenchSection.management.id)
    }
}

private struct ReferenceFixtureShortcutSettingsView: View {
    @Bindable var model: ReferenceFixtureModel
    @EnvironmentObject private var localization: TrainerLocalizationStore

    var body: some View {
        TrainerShortcutSettingsView(
            isPresented: $model.shortcutSettingsPresented,
            entries: ReferenceFixtureShortcutStore.orderedActions.map { action in
                TrainerShortcutSettingsEntry(
                    id: action.rawValue,
                    title: localization.string(action.labelKey),
                    icon: action.icon,
                    chordText: model.shortcutText(action),
                    isEditable: action.isEditable
                )
            },
            registrationFailure: model.shortcutRegistrationFailure,
            editingUnavailableReason: model.shortcutEditingUnavailableKey.map { localization.localized($0) },
            resetTitle: localization.localized("host.hotkeys.resetDefaults"),
            onReset: model.resetShortcuts,
            onAssign: { actionID, chord in
                guard let action = ReferenceFixtureShortcutAction(rawValue: actionID) else {
                    return .rejected(messageKey: "host.hotkeys.unrecognized")
                }
                return model.setShortcut(action, chord: chord)
            }
        )
    }
}

private struct ReferenceFixtureProfileManagerView: View {
    let model: ReferenceFixtureModel
    @EnvironmentObject private var localization: TrainerLocalizationStore

    private func text(_ key: String) -> String { localization.string(key) }

    private var errorText: String {
        let key = model.backendStatus.error
        return key.isEmpty ? "" : localization.string(key, arguments: model.backendStatus.errorArguments)
    }

    var body: some View {
        TrainerProfileManagerView(
            labels: .init(
                title: text("referenceFixture.manage.profiles"),
                explanation: text("referenceFixture.profile.explanation"),
                name: text("referenceFixture.profile.name"),
                picker: text("referenceFixture.manage.profiles"),
                save: text("referenceFixture.profile.save"),
                load: text("referenceFixture.profile.load"),
                empty: text("referenceFixture.profile.empty")
            ),
            entries: model.profiles,
            busy: model.busy,
            enabled: model.canUseBackend && model.canAcceptRuntimeAction,
            loadEnabled: model.unavailableReason(.loadProfile) == nil,
            warning: model.profileShortcutWarning.map { localization.string($0) } ?? "",
            error: errorText,
            actions: .init(
                refresh: model.listProfiles,
                save: { name, completion in model.saveProfile(name, completion: completion) },
                load: model.loadProfile,
                delete: model.deleteProfile,
                dismiss: { model.profilesPresented = false }
            )
        )
        .onDisappear { model.clearProfileShortcutWarning() }
    }
}

private struct ReferenceFixtureDiagnosticsView: View {
    let model: ReferenceFixtureModel
    @EnvironmentObject private var localization: TrainerLocalizationStore

    private func text(_ key: String) -> String { localization.string(key) }

    private var errorText: String {
        let key = model.backendStatus.error
        return key.isEmpty ? "" : localization.string(key, arguments: model.backendStatus.errorArguments)
    }

    var body: some View {
        TrainerDiagnosticsView(
            labels: .init(
                title: text("referenceFixture.manage.diagnostics"),
                explanation: text("referenceFixture.diagnostics.explanation"),
                refresh: text("referenceFixture.diagnostics.rerun"),
                export: text("referenceFixture.diagnostics.export")
            ),
            checks: model.diagnostics.map { TrainerDiagnosticEntry(check: $0, localization: localization) },
            busy: model.busy,
            canRefresh: model.hostActionsEnabled,
            canExport: model.hostActionsEnabled,
            error: errorText,
            actions: .init(
                refresh: model.runDiagnostics,
                export: { model.exportDiagnostics() },
                dismiss: { model.diagnosticsPresented = false }
            )
        )
    }
}

struct ReferenceFixtureGameModule: TrainerGameModule {
    static let presentation = TrainerGamePresentation()

    static func makeModel(services: TrainerModuleServices) -> ReferenceFixtureModel {
        ReferenceFixtureModel(services: services)
    }

    static func makeContent(model: ReferenceFixtureModel) -> ReferenceFixtureContent {
        ReferenceFixtureContent(model: model)
    }

    static func workbenchSections(model: ReferenceFixtureModel) -> [TrainerWorkbenchSectionItem] {
        ReferenceFixtureWorkbenchSection.allCases.map(\.item)
    }

    static func workbenchSearch(model: ReferenceFixtureModel) -> TrainerWorkbenchSearchCatalog? {
        let queryBinding = Binding(
            get: { model.searchQuery },
            set: { model.searchQuery = $0 }
        )
        return TrainerWorkbenchSearchCatalog(
            query: queryBinding,
            placeholderKey: "referenceFixture.search.placeholder",
            emptyLabelKey: "referenceFixture.search.empty"
        ) { query, localization in
            let normalized = query.trimmingCharacters(in: .whitespacesAndNewlines)
            let featureUnavailableReason = model.featureUnavailableReason
            let diagnosticsUnavailableKey = model.backendActionUnavailableKey
            let values = ReferenceFixtureWorkbenchSection.values
            let common = ReferenceFixtureWorkbenchSection.common
            let management = ReferenceFixtureWorkbenchSection.management
            // Search destinations share availability with their controls.
            let valueResults = [
                TrainerWorkbenchSearchCatalog.Result(
                    id: "referenceFixture.search.profiles",
                    title: localization.string("referenceFixture.metric.profiles"),
                    detail: localization.string(values.titleKey),
                    icon: TrainerSemanticIcon.Tool.profiles,
                    sectionID: values.id,
                    onNavigate: {}
                ),
            ]
            let cheatResults = ReferenceFixtureCheats.catalog.definitions(ofKind: .toggle).map { cheat in
                TrainerWorkbenchSearchCatalog.Result(
                    id: "referenceFixture.search.\(cheat.id)",
                    title: cheat.label.resolve(using: localization),
                    detail: localization.string(common.titleKey),
                    icon: cheat.icon,
                    sectionID: common.id,
                    isAvailable: featureUnavailableReason == nil,
                    unavailableReason: featureUnavailableReason.map { localization.string($0) },
                    onNavigate: {}
                )
            }
            let saveEditorUnavailableKey = model.saveEditorUnavailableKey
            let managementResults = [
                TrainerWorkbenchSearchCatalog.Result(
                    id: "referenceFixture.search.saveEditor",
                    title: localization.string("referenceFixture.saveEditor.title"),
                    detail: localization.string(management.titleKey),
                    icon: TrainerSemanticIcon.Tool.saveEditor,
                    sectionID: management.id,
                    isAvailable: saveEditorUnavailableKey == nil,
                    unavailableReason: saveEditorUnavailableKey.map { localization.string($0) },
                    onNavigate: {}
                ),
                TrainerWorkbenchSearchCatalog.Result(
                    id: "referenceFixture.search.diagnostics",
                    title: localization.string("referenceFixture.manage.diagnostics"),
                    detail: localization.string(management.titleKey),
                    icon: TrainerSemanticIcon.Tool.diagnostics,
                    sectionID: management.id,
                    isAvailable: diagnosticsUnavailableKey == nil,
                    unavailableReason: diagnosticsUnavailableKey.map { localization.string($0) },
                    // Search reveals the Management entry; the player opens the sheet.
                    onNavigate: {}
                ),
            ]
            let results = valueResults + cheatResults + managementResults
            guard !normalized.isEmpty else { return results }
            return TrainerWorkbenchSearch.matches(normalized, entries: results) {
                [$0.title, $0.detail]
            }
        }
    }

    static func makeManagementCatalog(
        model: ReferenceFixtureModel,
        localization: TrainerLocalizationStore,
        toolWindows: TrainerToolWindowActions
    ) -> TrainerManagementCatalog? {
        let canUseBackend = { model.canUseBackend }
        let canStartBackendAction = { canUseBackend() && !model.busy }
        return TrainerManagementCatalog(
            refresh: .init(
                .refreshStatus,
                localization: localization,
                enabled: canStartBackendAction,
                action: model.refreshFromHost
            ),
            disableAll: .init(
                .disableAll,
                localization: localization,
                enabled: { model.unavailableReason(.disableAll) == nil },
                action: model.disableAll
            ),
            profiles: .init(
                id: "profiles",
                title: localization.string("referenceFixture.manage.profiles"),
                icon: TrainerSemanticIcon.Tool.profiles,
                enabled: canStartBackendAction
            ) {
                model.profilesPresented = true
                model.listProfiles()
            },
            shortcuts: .init(.shortcuts, localization: localization) {
                model.shortcutSettingsPresented = true
            },
            diagnostics: .init(
                id: "diagnostics",
                title: localization.string("referenceFixture.manage.diagnostics"),
                icon: TrainerSemanticIcon.Tool.diagnostics,
                enabled: { model.hostActionsEnabled },
                action: model.openDiagnostics
            ),
            saveEditor: .init(
                id: "saveEditor",
                title: localization.string("referenceFixture.saveEditor.title"),
                icon: TrainerSemanticIcon.Tool.saveEditor,
                enabled: canUseBackend
            ) {
                toolWindows.open("\(descriptor.id)-save-editor", localization.string("referenceFixture.saveEditor.title")) {
                    model.makeSaveEditorWindow()
                }
            }
        )
    }

    static var managedBackupEditor: (@MainActor (ReferenceFixtureModel, TrainerSaveSnapshot) -> TrainerToolWindowContent)? {
        { model, snapshot in model.makeSaveEditorWindow(snapshotID: snapshot.id) }
    }

    // A module owns its own key namespace and resolves its packaged string
    // table through Core's TrainerModuleStringTable without touching Core.
    static let presentationKeyPrefix = "referenceFixture."

    static func presentationText(
        key: String,
        arguments: [String],
        language: TrainerPresentationLanguage
    ) -> String {
        ReferenceFixturePresentation.text(key, arguments: arguments, language: language)
    }
}
