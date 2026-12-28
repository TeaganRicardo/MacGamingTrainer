import AppKit
import Combine
import Foundation
import SwiftUI

package struct TrainerGamePresentation: Hashable {
    static let sidebarIconSize: CGFloat = 24
    private let sidebarIcon: NSImage?
    private let retinaPixelArtIcon: NSImage?

    package init() {
        sidebarIcon = nil
        retinaPixelArtIcon = nil
    }

    package init(moduleID: String, sidebarIconResource: String, sidebarIconIsPixelArt: Bool = false) {
        let original = TrainerModuleResources.url(moduleID: moduleID, relativePath: sidebarIconResource)
            .flatMap { NSImage(contentsOf: $0) }
        self.init(originalIcon: original, sidebarIconIsPixelArt: sidebarIconIsPixelArt)
    }

    package init(
        packLocation: GamePackLocation,
        sidebarIconResource: String? = nil,
        sidebarIconIsPixelArt: Bool = false
    ) {
        let iconPath = sidebarIconResource ?? packLocation.manifest?.capabilities.sidebarIconResource
        let original = iconPath
            .flatMap { packLocation.resourceURL(relativePath: $0) }
            .flatMap { NSImage(contentsOf: $0) }
        self.init(originalIcon: original, sidebarIconIsPixelArt: sidebarIconIsPixelArt)
    }

    private init(originalIcon original: NSImage?, sidebarIconIsPixelArt: Bool) {
        // Image.interpolation(.none) still lets SwiftUI downsample the ICNS
        // representation. Draw pixel art at the sidebar's two native sizes once.
        if sidebarIconIsPixelArt,
           let source = original?.representations.compactMap({ $0 as? NSBitmapImageRep })
            .min(by: { $0.pixelsWide < $1.pixelsWide })?.cgImage {
            sidebarIcon = Self.pixelArtIcon(source, scale: 1) ?? original
            retinaPixelArtIcon = Self.pixelArtIcon(source, scale: 2)
        } else {
            sidebarIcon = original
            retinaPixelArtIcon = nil
        }
    }

    func sidebarIcon(displayScale: CGFloat) -> NSImage? {
        displayScale >= 2 ? retinaPixelArtIcon ?? sidebarIcon : sidebarIcon
    }

    private static func pixelArtIcon(_ source: CGImage, scale: Int) -> NSImage? {
        let pixels = Int(sidebarIconSize) * scale
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let drawing = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: colorSpace,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        drawing.interpolationQuality = .none
        drawing.draw(source, in: CGRect(x: 0, y: 0, width: pixels, height: pixels))
        let size = NSSize(width: sidebarIconSize, height: sidebarIconSize)
        return drawing.makeImage().map { NSImage(cgImage: $0, size: size) }
    }
}

/// Services for one persistent game context, scoped to its module descriptor.
@MainActor
package final class TrainerModuleServices: ObservableObject {
    package let descriptor: GameModuleDescriptor
    package let session: TrainerBackendSession
    package let logSink: TrainerLogSink
    package let feedback: TrainerFeedbackCenter
    package let diagnostics: TrainerDiagnosticsService
    let saveManager: TrainerSaveManagerModel
    /// Take one observation through the Host's process monitor on demand.
    package let refreshTargetPresence: @MainActor () -> Void
    package let launch: TrainerGameLaunch
    @Published package internal(set) var targetObservation: TrainerTargetObservation {
        didSet { if targetObservation.isRunning { launch.gameAppeared() } }
    }
    @Published package private(set) var backendStatus: TrainerBackendStatus
    package let backendStatusTransitions = PassthroughSubject<
        (previous: TrainerBackendStatus, current: TrainerBackendStatus), Never
    >()
    private var statusObserver: UUID?

    init(descriptor: GameModuleDescriptor, session: TrainerBackendSession,
         logSink: TrainerLogSink, targetObservation: TrainerTargetObservation,
         feedback: TrainerFeedbackCenter? = nil,
         diagnostics: TrainerDiagnosticsService? = nil,
         refreshTargetPresence: @escaping @MainActor () -> Void = {}) {
        let resolvedFeedback = feedback ?? TrainerFeedbackCenter(initialStatus: session.currentStatus)
        let resolvedDiagnostics = diagnostics ?? TrainerDiagnosticsService(
            descriptor: descriptor, session: session, logSink: logSink, feedback: resolvedFeedback
        )
        self.descriptor = descriptor
        self.session = session
        self.logSink = logSink
        self.feedback = resolvedFeedback
        self.diagnostics = resolvedDiagnostics
        saveManager = TrainerSaveManagerModel(session: session)
        self.refreshTargetPresence = refreshTargetPresence
        launch = TrainerGameLaunch(expired: refreshTargetPresence)
        self.targetObservation = targetObservation
        self._backendStatus = Published(initialValue: session.currentStatus)
        self.statusObserver = session.observeStatus { [weak self] previous, current in
            guard let self else { return }
            self.backendStatus = current
            self.backendStatusTransitions.send((previous: previous, current: current))
            self.feedback.receiveBackendStatus(previous: previous, current: current)
        }
    }

    isolated deinit {
        if let statusObserver { session.removeStatusObserver(statusObserver) }
    }

    /// Let `send` open the game once. It must report the request's result.
    /// Nothing is sent while the game runs or an earlier launch is pending.
    package func launchGame(_ send: (_ completion: @escaping (Bool) -> Void) -> Void) {
        refreshTargetPresence()
        guard !targetObservation.isRunning, launch.begin() else { return }
        send { [launch] success in launch.finish(success: success) }
    }

    package func exportDiagnosticReply(
        _ reply: BackendReply,
        saveHandler: TrainerDiagnosticsService.ExportSaveHandler? = nil
    ) {
        guard reply.success, let payload = reply.result,
              let report = TrainerDiagnosticReport.extract(from: payload) else { return }
        guard session.acceptsCurrentReply(reply) else {
            feedback.present(TrainerTextToken(key: "host.diagnostics.targetChanged"), tone: .warning)
            return
        }
        let observed = targetObservation
        let reportedPID: Int?
        if case .process(let pid) = reply.targetScope { reportedPID = pid } else { reportedPID = nil }
        diagnostics.exportReport(report, expectedTarget: (
            running: observed.isRunning, pid: reportedPID ?? observed.processIdentifier.map(Int.init)
        ), saveHandler: saveHandler)
    }

    /// A shortcut uses its control's current refusal reason. Deliver the
    /// explanation and sound together before the module can stage an edit.
    package func admitShortcut(
        _ actionID: String, unavailable reason: TrainerTextToken?,
        play: (TrainerHotkeyFeedback) -> Void = TrainerHotkeyFeedbackPlayer.play
    ) -> Bool {
        guard let reason else { return true }
        rejectShortcut(actionID, reason: reason, play: play)
        return false
    }

    package func rejectShortcut(
        _ actionID: String, reason: TrainerTextToken,
        play: (TrainerHotkeyFeedback) -> Void = TrainerHotkeyFeedbackPlayer.play
    ) {
        logSink.append("shortcut.rejected action=\(actionID) reason=\(reason.key)")
        feedback.present(reason, tone: .warning)
        play(.rejected)
    }

    /// A successful command acknowledges the request. Only the game can
    /// confirm that an effect is active. Keep stale receipts silent.
    package func shortcutCompletion(_ accepted: TrainerHotkeyFeedback = .completed) -> (Bool) -> Void {
        let owner = targetObservation
        return { [weak self] success in
            guard let self, owner == targetObservation else { return }
            TrainerHotkeyFeedbackPlayer.play(success ? accepted : .rejected)
        }
    }

    package func makeHotkeys(
        registrationChanged: @escaping @MainActor (TrainerHotkeyRegistrationFailure?) -> Void = { _ in },
        action: @escaping @MainActor (String) -> Void
    ) -> GlobalHotkeys {
        GlobalHotkeys(gameID: descriptor.id, registrationChanged: registrationChanged, action: action)
    }
}

package enum TrainerHostConnectReason: Equatable {
    case manual
    case automatic(targetJustLaunched: Bool)
}

package struct TrainerWorkbenchSectionItem: Identifiable {
    package let id: String
    package let titleKey: String
    package let icon: TrainerSemanticIcon
    package var separatedFromPrevious: Bool
    package var keyboardShortcut: KeyboardShortcut?
    package var onSelect: (@MainActor () -> Void)?

    package init(
        id: String,
        titleKey: String,
        icon: TrainerSemanticIcon,
        separatedFromPrevious: Bool = false,
        keyboardShortcut: KeyboardShortcut? = nil,
        onSelect: (@MainActor () -> Void)? = nil
    ) {
        self.id = id
        self.titleKey = titleKey
        self.icon = icon
        self.separatedFromPrevious = separatedFromPrevious
        self.keyboardShortcut = keyboardShortcut
        self.onSelect = onSelect
    }
}

package struct TrainerWorkbenchSearchCatalog {
    package struct Result: Identifiable {
        package let id: String
        package let title: String
        package let detail: String
        package let icon: TrainerSemanticIcon
        package let sectionID: String
        package let isAvailable: Bool
        /// A disabled action can still have a section the user can reveal.
        package let canNavigate: Bool
        package let unavailableReason: String?
        package let onNavigate: @MainActor () -> Void

        package init(
            id: String,
            title: String,
            detail: String,
            icon: TrainerSemanticIcon,
            sectionID: String,
            isAvailable: Bool = true,
            canNavigate: Bool? = nil,
            unavailableReason: String? = nil,
            onNavigate: @escaping @MainActor () -> Void
        ) {
            self.id = id
            self.title = title
            self.detail = detail
            self.icon = icon
            self.sectionID = sectionID
            self.isAvailable = isAvailable
            self.canNavigate = canNavigate ?? isAvailable
            self.unavailableReason = unavailableReason
            self.onNavigate = onNavigate
        }
    }

    /// Opt in to Host management results using explicit stable identities.
    /// Modules still own their section destination and can retain old result IDs.
    package struct ManagementDestination {
        let sectionID: String
        let titleKey: String
        let resultIDPrefix: String
        let existingResultIDs: [String: String]
        let aliasKeysByActionID: [String: [String]]

        package init(sectionID: String, titleKey: String, resultIDPrefix: String,
                     existingResultIDs: [String: String] = [:],
                     aliasKeysByActionID: [String: [String]] = [:]) {
            self.sectionID = sectionID
            self.titleKey = titleKey
            self.resultIDPrefix = resultIDPrefix
            self.existingResultIDs = existingResultIDs
            self.aliasKeysByActionID = aliasKeysByActionID
        }

        func resultID(for actionID: String) -> String {
            existingResultIDs[actionID] ?? resultIDPrefix + actionID
        }
    }

    package let query: Binding<String>
    package let placeholderKey: String
    package let emptyLabelKey: String
    let management: ManagementDestination?
    package let search: @MainActor (String, TrainerLocalizationStore) -> [Result]

    package init(
        query: Binding<String>,
        placeholderKey: String = "host.workbench.search",
        emptyLabelKey: String = "host.workbench.searchEmpty",
        management: ManagementDestination? = nil,
        search: @escaping @MainActor (String, TrainerLocalizationStore) -> [Result]
    ) {
        self.query = query
        self.placeholderKey = placeholderKey
        self.emptyLabelKey = emptyLabelKey
        self.management = management
        self.search = search
    }
}

package enum TrainerHostPrimaryActionState {
    /// When the module supplies no operation, the Host handles manual connect and disconnect.
    case action(
        title: TrainerTextToken, enabled: Bool, help: TrainerTextToken? = nil,
        perform: (@MainActor () -> Void)? = nil
    )
    case unavailable(title: TrainerTextToken, reason: TrainerTextToken)
}

/// The App owns application lifecycle. A game model only prepares its own
/// runtime for committed termination after the Host has drained all contexts.
///
/// Declare a new model `@Observable` and read it from one view per workbench
/// section: a change then redraws only the views that read it, and the Host
/// tracks only these requirements. A model that publishes through
/// `ObservableObject` redraws its whole page on every change.
@MainActor
package protocol TrainerHostModel: ObservableObject {
    var connected: Bool { get }
    /// Standard states carry no module copy; game-specific states contribute a
    /// language-neutral token. The Host owns the live presentation of both.
    var connectionStatus: TrainerConnectionStatus { get }
    var connectionDetailText: TrainerTextToken { get }
    var hostActionsEnabled: Bool { get }
    var canRefreshFromHost: Bool { get }
    /// A module may temporarily reserve the worker without losing eligibility.
    var hostActionPause: TrainerActionPause? { get }
    var canAcceptManagementActionsFromHost: Bool { get }
    /// Connection / auto-attach policy declared for the Host sidebar card and
    /// lifecycle coordinator.
    var connectionMode: TrainerHostConnectionMode { get }
    /// Optional module-supplied override for the sidebar primary button when the
    /// backend is available. Its `enabled` state narrows the Host request gate;
    /// the Host also rechecks `hostActionsEnabled` when the action is invoked.
    var primaryConnectionAction: TrainerHostPrimaryActionState? { get }
    /// Local detachment remains a valid action even without trustworthy
    /// native readings or permission to mutate the live target.
    var localDisconnectAvailable: Bool { get }
    /// Module-owned unresolved current issues projected into the Host's
    /// persistent feedback center; Core appends active backend failures.
    var hostCurrentIssues: [TrainerCurrentIssue] { get }
    /// Optional module-owned launch operation; the Host owns its card placement.
    var launchActionFromHost: (@MainActor () -> Void)? { get }

    func connectFromHost(reason: TrainerHostConnectReason)
    func disconnectFromHost()
    func refreshFromHost()
    func targetOwnershipAcquiredFromHost()
    func hostDidBecomeActive()
    func hostTargetLifetimeChanged(observation: TrainerTargetObservation)
    /// Initial module reads follow the Context's worker startup.
    func backendDidStart()
    func backendWillRestart()
    func backendDidStop()
    func applyBackendPayload(_ payload: [String: Any])
    func applyDecodedBackendReply(_ reply: BackendReply) -> Bool
    func applyStaleBackendPayload(_ payload: [String: Any])
    func beginTerminationFromHost()
    func prepareForTermination(completion: @escaping () -> Void)
}

extension TrainerHostModel {
    package var statusTitle: TrainerTextToken { connectionStatus.title }
    package func beginTerminationFromHost() {}
    package func prepareForTermination(completion: @escaping () -> Void) { completion() }
    package var hostCurrentIssues: [TrainerCurrentIssue] { [] }
    package var canAcceptManagementActionsFromHost: Bool { true }
    package var canRefreshFromHost: Bool { hostActionsEnabled }
    package var hostActionPause: TrainerActionPause? { nil }
    package var connectionMode: TrainerHostConnectionMode { .attachable }
    package var primaryConnectionAction: TrainerHostPrimaryActionState? { nil }
    package var localDisconnectAvailable: Bool { false }
    package var launchActionFromHost: (@MainActor () -> Void)? { nil }
    package func backendDidStart() {}
    package func targetOwnershipAcquiredFromHost() { refreshFromHost() }
    package func backendWillRestart() {}
    package func backendDidStop() {}
    package func applyBackendPayload(_ payload: [String: Any]) {}
    /// Returns true only when the module consumed the complete success payload.
    package func applyDecodedBackendReply(_ reply: BackendReply) -> Bool { false }
    /// A late reply may still carry an action receipt or durable metadata.
    package func applyStaleBackendPayload(_ payload: [String: Any]) {}

    /// App activation is a safe point for game modules to perform an optional
    /// foreground-only refresh. The default is deliberately a no-op because
    /// not every integration needs or can afford a live target boundary.
    package func hostDidBecomeActive() {}

    /// Definitive target launch/exit invalidates game-owned observations from
    /// the prior OS process lifetime. Modules without such state may ignore it.
    package func hostTargetLifetimeChanged(observation: TrainerTargetObservation) {}
}

/// How one kind of game page presents its model. The host owns the shell,
/// sidebar sections, header search, issues entry, Save Management, and App
/// command menu so global chrome and wiring stay uniform.
package protocol TrainerGameWorkbench {
    associatedtype Model: TrainerHostModel
    associatedtype ContentView: View

    @MainActor static func makeContent(model: Model) -> ContentView
    @MainActor static func workbenchSections(model: Model) -> [TrainerWorkbenchSectionItem]
    @MainActor static func workbenchSearch(model: Model) -> TrainerWorkbenchSearchCatalog?
    @MainActor static func makeManagementCatalog(
        model: Model,
        localization: TrainerLocalizationStore,
        toolWindows: TrainerToolWindowActions
    ) -> TrainerManagementCatalog?

    /// Optional game-owned workbench for a generic verified backup row.
    @MainActor static var managedBackupEditor: (@MainActor (Model, TrainerSaveSnapshot) -> TrainerToolWindowContent)? { get }
}

/// A game whose frontend is built into the App.
package protocol TrainerGameModule: TrainerGameWorkbench {
    static var descriptor: GameModuleDescriptor { get }
    static var presentation: TrainerGamePresentation { get }
    /// Settings paths relative to the Trainer data directory. If any exist,
    /// the Host starts a dormant worker on quit so the module can reset them.
    static var quitResetSettingsPaths: [String] { get }
    /// Whether this module's worker can settle a lost worker's unknown outcome
    /// from the game's own kept receipt (`core.runtime.recover_outcome`). The
    /// Host asks only such modules; for the others an unknown outcome keeps
    /// requiring a target restart, with no extra round trip.
    static var recoversLostOutcomes: Bool { get }
    @MainActor static func makeModel(services: TrainerModuleServices) -> Model

    /// Key namespace this module owns. Registering it lets the Host resolve the
    /// model's tokens without Core learning any module vocabulary.
    static var presentationKeyPrefix: String { get }

    /// Resolve one of this module's own keys. Returning the key itself for an
    /// unknown entry keeps a missing translation visible instead of blank.
    static func presentationText(
        key: String,
        arguments: [String],
        language: TrainerPresentationLanguage
    ) -> String
}

extension TrainerGameWorkbench {
    @MainActor package static func workbenchSections(model: Model) -> [TrainerWorkbenchSectionItem] { [] }
    @MainActor package static func workbenchSearch(model: Model) -> TrainerWorkbenchSearchCatalog? { nil }
    @MainActor package static func makeManagementCatalog(
        model: Model,
        localization: TrainerLocalizationStore,
        toolWindows: TrainerToolWindowActions
    ) -> TrainerManagementCatalog? { nil }
    @MainActor package static var managedBackupEditor: (@MainActor (Model, TrainerSaveSnapshot) -> TrainerToolWindowContent)? { nil }
}

extension TrainerGameModule {
    package static var quitResetSettingsPaths: [String] { [] }
    package static var recoversLostOutcomes: Bool { false }
    /// A module without its own namespace has no module-owned text to resolve.
    package static var presentationKeyPrefix: String { "" }
}

/// Who a game is: what the Host needs besides its model and page. A game built
/// into the App takes it from its module, an installed pack from its manifest.
package struct TrainerGameIdentity {
    typealias Text = (_ key: String, _ arguments: [String], _ language: TrainerPresentationLanguage) -> String

    package let descriptor: GameModuleDescriptor
    let presentation: () -> TrainerGamePresentation
    let quitResetSettingsPaths: [String]
    let recoversLostOutcomes: Bool
    let presentationKeyPrefix: String
    let presentationText: Text

    package init<Module: TrainerGameModule>(_ module: Module.Type) {
        descriptor = Module.descriptor
        presentation = { Module.presentation }
        quitResetSettingsPaths = Module.quitResetSettingsPaths
        recoversLostOutcomes = Module.recoversLostOutcomes
        presentationKeyPrefix = Module.presentationKeyPrefix
        presentationText = { Module.presentationText(key: $0, arguments: $1, language: $2) }
    }

    init(pack: GamePackLocation, manifest: GamePackManifest) throws {
        descriptor = try pack.makeDescriptor()
        let icon = TrainerGamePresentation(packLocation: pack)
        presentation = { icon }
        quitResetSettingsPaths = manifest.capabilities.quitResetSettingsPaths
        recoversLostOutcomes = manifest.capabilities.recoversLostOutcomes
        presentationKeyPrefix = manifest.capabilities.presentationKeyPrefix
        let table = TrainerModuleStringTable(packLocation: pack)
        presentationText = { table.string($0, language: $2, arguments: $1) }
    }
}
