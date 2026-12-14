import SwiftUI

struct TrainerConnectionStatusCard: View {
    @Environment(\.trainerTheme) private var theme
    @Environment(\.trainerActionPause) private var pause
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @EnvironmentObject private var localization: TrainerLocalizationStore
    let connected: Bool
    let backendAvailable: Bool
    /// Module request gate for connect/disconnect/launch/refresh.
    let actionsEnabled: Bool
    let refreshEnabled: Bool
    /// Host-owned recovery eligibility used while the backend is unavailable.
    let restartEnabled: Bool
    let onRefresh: () -> Void
    let onPrimary: @MainActor () -> Void
    let onRestart: () -> Void
    let targetRunning: Bool
    let onLaunch: (@MainActor () -> Void)?
    let connectionMode: TrainerHostConnectionMode
    let primaryActionOverride: TrainerHostPrimaryActionState?
    let onPrimaryOverride: (@MainActor () -> Void)?

    init(
        connected: Bool,
        backendAvailable: Bool,
        actionsEnabled: Bool,
        refreshEnabled: Bool? = nil,
        restartEnabled: Bool,
        onRefresh: @escaping () -> Void,
        onPrimary: @escaping @MainActor () -> Void,
        onRestart: @escaping () -> Void,
        targetRunning: Bool = true,
        onLaunch: (@MainActor () -> Void)? = nil,
        connectionMode: TrainerHostConnectionMode = .attachable,
        primaryActionOverride: TrainerHostPrimaryActionState? = nil,
        onPrimaryOverride: (@MainActor () -> Void)? = nil
    ) {
        self.connected = connected
        self.backendAvailable = backendAvailable
        self.actionsEnabled = actionsEnabled
        self.refreshEnabled = refreshEnabled ?? actionsEnabled
        self.restartEnabled = restartEnabled
        self.onRefresh = onRefresh
        self.onPrimary = onPrimary
        self.onRestart = onRestart
        self.targetRunning = targetRunning
        self.onLaunch = onLaunch
        self.connectionMode = connectionMode
        self.primaryActionOverride = primaryActionOverride
        self.onPrimaryOverride = onPrimaryOverride
    }

    var primaryActionTitleKey: String {
        if !backendAvailable { return "host.restartBackend" }
        if connected { return "host.disconnectGame" }
        if !targetRunning && onLaunch != nil { return "host.launchGame" }
        return "host.connectGame"
    }

    var primaryActionEnabled: Bool {
        if !backendAvailable { return restartEnabled }
        switch primaryActionOverride {
        case .action(_, let enabled, _, _):
            return enabled && actionsEnabled && connectionMode != .offlineOnly
        case .unavailable:
            return false
        case nil:
            return actionsEnabled && connectionMode != .offlineOnly
        }
    }

    private var showsPrimaryButton: Bool {
        !backendAvailable || primaryActionOverride != nil || connectionMode != .offlineOnly
    }

    private var primaryButtonTitle: String {
        if !backendAvailable { return localization.localized("host.restartBackend") }
        if let primaryActionOverride {
            switch primaryActionOverride {
            case .action(let title, _, _, _), .unavailable(let title, _):
                return localization.string(title)
            }
        }
        return localization.localized(primaryActionTitleKey)
    }

    private var primaryButtonHelp: String? {
        guard backendAvailable, let primaryActionOverride else { return nil }
        switch primaryActionOverride {
        case .action(_, _, let help, _):
            return help.map { localization.string($0) }
        case .unavailable(_, let reason):
            return localization.string(reason)
        }
    }

    private var unavailableReasonToken: TrainerTextToken? {
        guard backendAvailable, case .unavailable(_, let reason) = primaryActionOverride else { return nil }
        return reason
    }

    func performPrimaryAction() {
        guard primaryActionEnabled else { return }
        if !backendAvailable {
            onRestart()
        } else if primaryActionOverride != nil {
            onPrimaryOverride?()
        } else if !connected && !targetRunning, let onLaunch {
            onLaunch()
        } else {
            onPrimary()
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 0) {
                if showsPrimaryButton {
                    let eligible = backendAvailable && connectionMode != .offlineOnly && primaryActionOverride == nil
                    let button = TrainerPrimaryActionButton(
                        title: primaryButtonTitle,
                        enabled: primaryActionEnabled || (eligible && pause?.active == true),
                        widthRole: .connection,
                        action: performPrimaryAction
                    )
                    .contentTransition(.opacity)
                    .animation(
                        TrainerMotion.animation(.transientFeedback, reduceMotion: reduceMotion),
                        value: primaryButtonTitle
                    )
                    button.help(primaryButtonHelp ?? "")
                }
                Spacer(minLength: 8)
                TrainerActionButton(title: localization.localized("host.refreshStatus"),
                                    enabled: backendAvailable && (refreshEnabled || pause?.active == true),
                                    action: onRefresh) {
                    TrainerGlyph(TrainerSemanticIcon.Tool.refreshStatus)
                        .frame(width: theme.sidebarTrailingColumnWidth)
                        .contentShape(Rectangle())
                }
                .help(localization.localized("host.refreshStatusHelp"))
                .accessibilityLabel(localization.localized("host.refreshStatus"))
            }
            if let unavailableReasonToken {
                Text(localization.string(unavailableReasonToken))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

struct TrainerPillBadge: View {
    let text: String
    let color: Color

    var body: some View {
        Text(text)
            .font(.caption2.weight(.medium))
            .foregroundStyle(color)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.10), in: Capsule())
    }
}

/// Shared small spinner used by host sheets and save-editor toolbars during busy work.
package struct TrainerLoadingIndicator: View {
    @EnvironmentObject private var localization: TrainerLocalizationStore

    package init() {}

    package var body: some View {
        ProgressView()
            .controlSize(.small)
            .frame(width: 16, height: 16)
            .accessibilityLabel(localization.localized("host.operation.inProgress"))
    }
}
