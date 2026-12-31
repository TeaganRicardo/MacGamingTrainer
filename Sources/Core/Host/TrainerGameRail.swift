import SwiftUI

/// Compact mode shows the same games and connection readings. Only the
/// selected page is started, even when the entire rail is visible.
struct TrainerGameRail: View {
    @Environment(\.trainerTheme) private var theme
    @Environment(\.displayScale) private var scale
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
                        icon(game, selected: game.id == selected)
                            .trainerOrderableGame(game, in: application)
                            .disabled(game.id == application.stoppingGameID)
                            .id(ObjectIdentifier(game))
                    }
                }
                .frame(minWidth: 0, maxWidth: .infinity)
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
        .frame(width: width)
        .trainerSurface(.sidebar)
    }

    private func icon(_ game: TrainerGameContext, selected: Bool) -> some View {
        Button { [weak game] in
            if let game { application.selectFromSidebar(game) }
        } label: {
            ZStack(alignment: .bottomTrailing) {
                Group {
                    if let image = game.identity.presentation().sidebarIcon(displayScale: scale) {
                        Image(nsImage: image)
                            .renderingMode(.original)
                            .resizable()
                            .interpolation(.high)
                            .scaledToFit()
                    } else {
                        Image(systemName: "gamecontroller").font(.title2)
                    }
                }
                .frame(width: TrainerGamePresentation.sidebarIconSize, height: TrainerGamePresentation.sidebarIconSize)
                .frame(width: 48, height: 48)
                .background(selected ? theme.selectedFill : Color.clear, in: RoundedRectangle(cornerRadius: 12))
                .help(game.descriptor.displayName)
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
        .accessibilityLabel(game.descriptor.displayName)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("host.game.icon." + game.id)
    }
}
