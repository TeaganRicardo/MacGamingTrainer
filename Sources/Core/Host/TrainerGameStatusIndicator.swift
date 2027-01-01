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
        if context.backendStatus.connectionActivity != nil { return .busy }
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

    private var statusHelp: String {
        let model = context.hostModel
        let tokens = [context.backendStatus.connectionActivity, model.connectionStatus.title, model.connectionDetailText]
        return tokens.compactMap { $0.map { localization.string($0) } }.joined(separator: "\n")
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
