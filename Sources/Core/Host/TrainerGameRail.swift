import SwiftUI

/// Compact mode shows the same games and connection readings. Only the
/// selected page is started, even when the entire rail is visible.
struct TrainerGameRail: View {
    @Environment(\.trainerTheme) private var theme
    @Environment(\.trainerUnifiedTopBar) private var unifiedTopBar
    @EnvironmentObject private var localization: TrainerLocalizationStore
    let application: TrainerApplicationCoordinator
    let width: CGFloat

    private struct Heights: Equatable {
        let content: CGFloat
        let viewport: CGFloat
    }

    var body: some View {
        let selected = application.selectedGameID
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                VStack(spacing: 10) {
                    ForEach(application.sidebarGames) { game in
                        TrainerRailIcon(application: application, game: game, selected: game.id == selected)
                            .disabled(game.id == application.stoppingGameID)
                            .id(ObjectIdentifier(game))
                    }
                }
                .frame(minWidth: 0, maxWidth: .infinity)
                .padding(.top, unifiedTopBar ? 0 : theme.sidebarPadding)
                .padding(.bottom, theme.sidebarPadding)
            }
            .scrollBounceBehavior(.basedOnSize)
            // During collapse the rail and the window can finish layout in
            // either order. Reveal again when both heights are known. A
            // centered request leaves the last game's bottom inset intact.
            .onScrollGeometryChange(for: Heights.self) { geometry in
                Heights(content: geometry.contentSize.height, viewport: geometry.containerSize.height)
            } action: { _, size in
                if size.viewport > 0, size.content > size.viewport, let game = application.context(id: selected) {
                    proxy.scrollTo(ObjectIdentifier(game), anchor: .center)
                }
            }
            .onChange(of: application.context(id: selected).map(ObjectIdentifier.init), initial: true) { old, id in
                if let id { proxy.scrollTo(id, anchor: old == id ? .center : nil) }
            }
        }
        // The top bar can be hidden, so lasting problems stay in the rail.
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let game = application.context(id: selected) {
                TrainerHostSidebarSectionStack(feedback: game.feedback, diagnostics: game.services.diagnostics) {
                    EmptyView()
                }
                .labelStyle(TrainerRailLabelStyle())
                .buttonStyle(.plain)
                .help(localization.localized("host.feedback.currentIssues"))
                .environment(\.trainerGamePageVisibility, game.pageVisibility)
                .id(ObjectIdentifier(game))
            }
        }
        .frame(width: width)
        .trainerSurface(.sidebar)
    }
}

/// An icon with the same target as the games above it.
private struct TrainerRailLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        Label(configuration)
            .labelStyle(.iconOnly)
            .font(.title3)
            .frame(width: 48, height: 48)
            .contentShape(Rectangle())
    }
}

/// The first click only selects a game. Open its controls on a separate
/// activation, keeping the status dot and the entire icon one drag target.
private struct TrainerRailIcon: View {
    let application: TrainerApplicationCoordinator
    let game: TrainerGameContext
    let selected: Bool
    @Environment(\.trainerTheme) private var theme
    @Environment(\.displayScale) private var scale
    @Environment(\.isEnabled) private var enabled
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @State private var showingActions = false

    private func toggleActions() { showingActions.toggle() }

    var body: some View {
        let name = game.descriptor.displayName
        let help = selected ? name + "\n" + localization.localized("host.sidebar.gameActionsHelp") : name
        Button {
            application.selectFromSidebar(game, onReselect: toggleActions)
        } label: {
            ZStack(alignment: .bottomTrailing) {
                Group {
                    if let image = game.identity.presentation().sidebarIcon(displayScale: scale) {
                        Image(nsImage: image)
                            .renderingMode(.original)
                            .resizable()
                            .interpolation(.high)
                    } else {
                        Image(systemName: "gamecontroller").resizable()
                    }
                }
                .scaledToFit()
                .frame(width: 36, height: 36)
                .clipShape(RoundedRectangle(cornerRadius: theme.controlCornerRadius))
                // Keep the row pitch, status dot and drag target independent of the artwork.
                .frame(width: 48, height: 48)
                .help(help)
                TrainerGameStatusIndicator(context: game)
                    .frame(width: 12, height: 12)
                    .background(theme.sidebarBackground, in: Circle())
            }
            .frame(maxWidth: .infinity)
            .overlay(alignment: .leading) {
                Capsule()
                    .fill(theme.accent)
                    .frame(width: 3, height: 28)
                    .opacity(selected ? 1 : 0)
                    .animation(TrainerMotion.animation(.selection), value: selected)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(true, interactions: .activate)
        .focusEffectDisabled()
        .trainerGameOrderActions()
        .accessibilityLabel(name)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("host.game.icon." + game.id)
        .trainerOrderableGame(game, in: application, onReselect: toggleActions)
        .popover(isPresented: $showingActions, arrowEdge: .trailing) {
            VStack(alignment: .leading, spacing: theme.compactControlSpacing) {
                Text(name)
                    .font(.headline)
                    .fixedSize(horizontal: false, vertical: true)
                TrainerSidebarConnectionControls(context: game)
                    .buttonStyle(.plain)
            }
            .padding(theme.sidebarCardPadding)
            .frame(width: theme.sidebarWidth - 2 * theme.sidebarPadding)
            .onExitCommand { showingActions = false }
        }
        .onChange(of: selected && enabled) { _, active in
            if !active { showingActions = false }
        }
    }
}
