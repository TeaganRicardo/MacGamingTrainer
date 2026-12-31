import SwiftUI

/// The same live connection reading and help belong to each game entry.
struct TrainerGameStatusIndicator: View {
    @ObservedObject var context: TrainerGameContext
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @Environment(\.trainerTheme) private var theme

    enum State {
        case busy, connected, running, inactive
    }

    var state: State {
        if context.backendStatus.busy,
           !context.isInitialStatusCheck,
           context.hostModel.hostActionPause?.preservesStatusColor != true { return .busy }
        if context.hostModel.connected { return .connected }
        if context.services.targetObservation.isRunning { return .running }
        return .inactive
    }

    private func color(for state: State) -> Color {
        switch state {
        case .busy: theme.info
        case .connected: theme.success
        case .running: theme.warning
        case .inactive: theme.inactive
        }
    }

    // Short setting writes and startup checks still reserve input. Include
    // their operation in help even when the dot keeps its connection color.
    private var statusHelp: String {
        let status = context.backendStatus, model = context.hostModel
        let lines = [model.connectionStatus.title, model.connectionDetailText]
        let tokens = status.busy ? [status.operation] + lines : lines
        return tokens.map { localization.string($0) }.joined(separator: "\n")
    }

    var body: some View {
        let state = state
        Circle()
            .fill(color(for: state))
            .frame(width: 8, height: 8)
            .frame(width: theme.sidebarTrailingColumnWidth, height: 12)
            .animation(TrainerMotion.animation(.transientFeedback), value: state)
            .help(statusHelp)
    }
}
