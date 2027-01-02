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

    package init(
        packLocation: GamePackLocation,
        sidebarIconResource: String? = nil,
        sidebarIconIsPixelArt: Bool = false
    ) {
        let iconPath = sidebarIconResource ?? packLocation.manifest.capabilities.sidebarIconResource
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
        didSet {
            saveManager.observeTarget(running: targetObservation.isRunning)
            if targetObservation.isRunning {
                launch.gameAppeared()
                feedback.setLaunchUnconfirmed(false)
            }
        }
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
         launch: TrainerGameLaunch? = nil,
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
        saveManager = TrainerSaveManagerModel(session: session, backupNeedsClosedGame: descriptor.backupNeedsClosedGame)
        saveManager.observeTarget(running: targetObservation.isRunning)
        self.refreshTargetPresence = refreshTargetPresence
        self.launch = launch ?? TrainerGameLaunch()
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
    package func launchGame(afterExpiry: @escaping @MainActor () -> Void = {},
                            _ send: (_ completion: @escaping (Bool) -> Void) -> Void) {
        refreshTargetPresence()
        guard !targetObservation.isRunning, launch.begin() else { return }
        feedback.setLaunchUnconfirmed(false)
        send { [launch, refreshTargetPresence] success in
            launch.finish(success: success) {
                refreshTargetPresence()
                afterExpiry()
            }
        }
    }

    package func exportDiagnosticReply(
        _ reply: BackendReply,
        saveHandler: TrainerDiagnosticsService.ExportSaveHandler? = nil
    ) {
        guard reply.success else { return }
        guard session.acceptsCurrentReply(reply) else {
            feedback.present(TrainerTextToken(key: "host.diagnostics.targetChanged"), tone: .warning)
            return
        }
        guard let payload = reply.result, let report = TrainerDiagnosticReport.extract(from: payload) else {
            feedback.present(TrainerTextToken(key: "host.diagnostics.unreadable"), tone: .warning)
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
    package var onSelect: (@MainActor () -> Void)?

    package init(
        id: String,
        titleKey: String,
        icon: TrainerSemanticIcon,
        separatedFromPrevious: Bool = false,
        onSelect: (@MainActor () -> Void)? = nil
    ) {
        self.id = id
        self.titleKey = titleKey
        self.icon = icon
        self.separatedFromPrevious = separatedFromPrevious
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
        package let targetID: String?
        package let fallbackID: String?
        let relevance: Int
        // A destination is fixed for its query. Whether its control can be used
        // now is read by the row that shows it, and again on each use, so a
        // changed permission does not rebuild the results.
        private let availability: @MainActor () -> Bool
        private let navigable: Bool?
        private let reason: @MainActor () -> String?
        package private(set) var onNavigate: @MainActor () -> Void
        @MainActor package var isAvailable: Bool { availability() }
        /// A disabled action can still have a section the user can reveal.
        @MainActor package var canNavigate: Bool { navigable ?? isAvailable }
        @MainActor package var unavailableReason: String? { reason() }

        package init(
            id: String,
            title: String,
            detail: String,
            icon: TrainerSemanticIcon,
            sectionID: String,
            targetID: String? = nil,
            fallbackID: String? = nil,
            relevance: Int = 2,
            isAvailable: @autoclosure @escaping @MainActor () -> Bool = true,
            canNavigate: Bool? = nil,
            unavailableReason: @autoclosure @escaping @MainActor () -> String? = nil,
            onNavigate: @escaping @MainActor () -> Void
        ) {
            self.id = id
            self.title = title
            self.detail = detail
            self.icon = icon
            self.sectionID = sectionID
            self.targetID = targetID
            self.fallbackID = fallbackID
            self.relevance = relevance
            availability = isAvailable
            navigable = canNavigate
            reason = unavailableReason
            self.onNavigate = onNavigate
        }

        func then(_ reveal: @escaping @MainActor () -> Void) -> Self {
            var result = self
            result.onNavigate = { [onNavigate] in
                onNavigate()
                reveal()
            }
            return result
        }
    }

    /// Opt in to Host management results using explicit stable identities.
    /// Modules still own their section destination.
    package struct ManagementDestination {
        let sectionID: String
        let titleKey: String
        let resultIDPrefix: String
        let aliasKeysByActionID: [String: [String]]

        package init(sectionID: String, titleKey: String, resultIDPrefix: String,
                     aliasKeysByActionID: [String: [String]] = [:]) {
            self.sectionID = sectionID
            self.titleKey = titleKey
            self.resultIDPrefix = resultIDPrefix
            self.aliasKeysByActionID = aliasKeysByActionID
        }

        func resultID(for actionID: String) -> String {
            resultIDPrefix + actionID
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
    /// Whether the connection can be acted on. Ordinary work in the queue does
    /// not change that: the request waits behind it.
    var hostActionsEnabled: Bool { get }
    var canRefreshFromHost: Bool { get }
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
    /// A question or sheet may already belong to the page before AppKit attaches it.
    var hasPendingPagePresentation: Bool { get }
    /// Optional module-owned launch operation; the Host owns its card placement.
    var launchActionFromHost: (@MainActor () -> Void)? { get }

    func connectFromHost(reason: TrainerHostConnectReason)
    func disconnectFromHost()
    /// A connection operation the player asked for that has to wait before it can
    /// be sent. Once sent, the session reports it.
    var waitingConnectionActivity: TrainerTextToken? { get }
    /// The player asked for this read, so it is shown as connection activity.
    func refreshFromHost()
    /// The Host needs a new reading. Nobody asked for one, so nothing shows it.
    func refreshAutomaticallyFromHost()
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
    package var hasPendingPagePresentation: Bool { false }
    package var canAcceptManagementActionsFromHost: Bool { true }
    package var canRefreshFromHost: Bool { hostActionsEnabled }
    package var connectionMode: TrainerHostConnectionMode { .attachable }
    package var primaryConnectionAction: TrainerHostPrimaryActionState? { nil }
    package var localDisconnectAvailable: Bool { false }
    package var launchActionFromHost: (@MainActor () -> Void)? { nil }
    package func backendDidStart() {}
    package var waitingConnectionActivity: TrainerTextToken? { nil }
    package func refreshAutomaticallyFromHost() { refreshFromHost() }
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

/// Host identity and presentation resolved from an installed Pack.
package struct TrainerGameIdentity {
    typealias Text = (_ key: String, _ arguments: [String], _ language: TrainerPresentationLanguage) -> String

    package let descriptor: GameModuleDescriptor
    let presentation: () -> TrainerGamePresentation
    let quitResetSettingsPaths: [String]
    let recoversLostOutcomes: Bool
    let presentationKeyPrefix: String
    let presentationText: Text
}

extension TrainerGameIdentity {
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
