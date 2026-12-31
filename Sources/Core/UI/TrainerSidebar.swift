import SwiftUI

// A measured numeric target lets SwiftUI interpolate the actual accordion
// geometry. Switching Frame(height:) between nil and zero snaps immediately
// even when .animation is present (confirmed in a native AppKit harness).
private struct TrainerSidebarActionHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

// A selection alone is too early: the preceding card may still be closing.
// Track the selected card in the stack so disclosure and library changes
// reveal it, while scrolling the stack by hand leaves its frame unchanged.
private struct TrainerSidebarSelection: PreferenceKey, Equatable {
    static let stack = "trainer.sidebar.stack"
    let id: String
    let top: CGFloat
    let overflow: CGFloat

    static let defaultValue: Self? = nil
    static func reduce(value: inout Self?, nextValue: () -> Self?) {
        value = value ?? nextValue()
    }
}

private struct TrainerSidebarDisclosureClip: AnimatableModifier {
    var visibleHeight: CGFloat

    var animatableData: CGFloat {
        get { visibleHeight }
        set { visibleHeight = newValue }
    }

    func body(content: Content) -> some View {
        content
            .frame(height: max(0, visibleHeight), alignment: .top)
            .clipped()
    }
}

struct TrainerSidebarCard<Actions: View>: View {
    @State private var measuredActionHeight: CGFloat = 0
    @Environment(\.trainerTheme) private var theme

    @Environment(\.displayScale) private var displayScale
    @EnvironmentObject private var localization: TrainerLocalizationStore
    let descriptor: GameModuleDescriptor
    let presentation: TrainerGamePresentation
    let connected: Bool
    let busy: Bool
    let preserveStatusColor: Bool
    let targetRunning: Bool
    let operationToken: TrainerTextToken
    let statusToken: TrainerTextToken
    let detailToken: TrainerTextToken
    let selected: Bool
    let onSelect: () -> Void
    let actions: Actions

    init(
        descriptor: GameModuleDescriptor,
        presentation: TrainerGamePresentation,
        connected: Bool,
        busy: Bool,
        preserveStatusColor: Bool = false,
        targetRunning: Bool,
        operationToken: TrainerTextToken,
        statusToken: TrainerTextToken,
        detailToken: TrainerTextToken,
        selected: Bool = true,
        onSelect: @escaping () -> Void = {},
        @ViewBuilder actions: () -> Actions
    ) {
        self.descriptor = descriptor
        self.presentation = presentation
        self.connected = connected
        self.busy = busy
        self.preserveStatusColor = preserveStatusColor
        self.targetRunning = targetRunning
        self.operationToken = operationToken
        self.statusToken = statusToken
        self.detailToken = detailToken
        self.selected = selected
        self.onSelect = onSelect
        self.actions = actions()
    }

    private var statusHelp: String {
        let lines = busy
            ? [localization.string(operationToken), localization.string(statusToken), localization.string(detailToken)]
            : [localization.string(statusToken), localization.string(detailToken)]
        return lines.joined(separator: "\n")
    }

    // A short setting write reserves input, not the connection. The
    // operation still belongs in the help.
    private var showsBusyColor: Bool { busy && !preserveStatusColor }

    private var statusColor: Color {
        if showsBusyColor { return theme.info }
        if connected { return theme.success }
        if targetRunning { return theme.warning }
        return theme.inactive
    }

    private var statusIndicator: some View {
        Circle()
            .fill(statusColor)
            .frame(width: 8, height: 8)
            .frame(width: theme.sidebarTrailingColumnWidth, height: 12)
            .animation(TrainerMotion.animation(.transientFeedback), value: showsBusyColor)
            .animation(TrainerMotion.animation(.transientFeedback), value: connected)
            .animation(TrainerMotion.animation(.transientFeedback), value: targetRunning)
            .help(statusHelp)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(action: onSelect) {
                HStack(spacing: 12) {
                    if let sidebarIcon = presentation.sidebarIcon(displayScale: displayScale) {
                        Image(nsImage: sidebarIcon)
                            .renderingMode(.original)
                            .resizable()
                            .interpolation(.high)
                            .scaledToFit()
                            .frame(width: TrainerGamePresentation.sidebarIconSize,
                                   height: TrainerGamePresentation.sidebarIconSize)
                    }
                    Text(descriptor.displayName)
                        .font(.headline.weight(.semibold))
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    statusIndicator
                }
                .frame(minHeight: 30)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focusable(true, interactions: .activate)
            .focusEffectDisabled()
            .accessibilityIdentifier("host.game.\(descriptor.id)")
            .padding(.horizontal, theme.sidebarCardPadding)
            // Keep the action tree alive. Measure its intrinsic size outside
            // the clipping modifier so closed cards still know their target
            // height. Only the numeric reveal and opacity animate; the header
            // icon and the workbench retain independent presentation owners.
            VStack(alignment: .leading, spacing: 14) { actions }
                .buttonStyle(.plain)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 14)
                // Include the section marker in the disclosure clip. It
                // sits in the inset, outside the button's leading edge.
                .padding(.horizontal, theme.sidebarCardPadding)
                .fixedSize(horizontal: false, vertical: true)
                .background {
                    GeometryReader { geometry in
                        Color.clear.preference(key: TrainerSidebarActionHeightKey.self,
                                               value: geometry.size.height)
                    }
                }
                .modifier(TrainerSidebarDisclosureClip(
                    visibleHeight: selected ? measuredActionHeight : 0
                ))
                .opacity(selected ? 1 : 0)
                .animation(TrainerMotion.animation(.disclosure), value: selected)
                .onPreferenceChange(TrainerSidebarActionHeightKey.self) { height in
                    guard height.isFinite, height > 0,
                          abs(height - measuredActionHeight) > 0.5 else { return }
                    // Initial mount and content measurement are data changes,
                    // not a second animation competing with user selection.
                    var transaction = Transaction(animation: nil)
                    transaction.disablesAnimations = true
                    withTransaction(transaction) { measuredActionHeight = height }
                }
                .allowsHitTesting(selected)
                .disabled(!selected)
        }
        .padding(.vertical, theme.sidebarCardPadding)
        .trainerSurface(selected ? .raised : .panel, cornerRadius: theme.cardCornerRadius)
        .id(descriptor.id)
        .background {
            if selected {
                GeometryReader { geometry in
                    // Revealing the last card can require more scrolling as it
                    // opens or the window shrinks. Ignore subpoint motion.
                    let frame = geometry.frame(in: .named(TrainerSidebarSelection.stack))
                    let height = geometry.bounds(of: .scrollView)?.height ?? theme.contentMinHeight
                    let overflow = max(0, frame.maxY - height)
                    Color.clear.preference(key: TrainerSidebarSelection.self,
                        value: .init(id: descriptor.id, top: frame.minY.rounded(), overflow: overflow.rounded()))
                }
            }
        }
        // A collapsed module has one card-sized mouse target, including its
        // insets. The real header Button retains keyboard activation. Only
        // inactive cards receive this overlay: expanded cards keep their
        // interior action controls independently clickable.
        .overlay {
            if !selected {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture(perform: onSelect)
            }
        }
    }
}

// A bare ScrollView reports zero minimum height to the window. Keep the
// natural sidebar minimum until the cards exceed the workbench height.
private struct TrainerSidebarViewport: Layout {
    let heightLimit: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let scroll = subviews.first else { return .zero }
        var size = scroll.sizeThatFits(proposal)
        if size.height < heightLimit {
            let natural = scroll.sizeThatFits(.init(width: proposal.width, height: nil))
            size.height = max(size.height, min(natural.height, heightLimit))
        }
        return size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, anchor: .topLeading, proposal: .init(bounds.size))
    }
}

struct TrainerSidebar<Card: View>: View {
    @Environment(\.trainerTheme) private var theme
    @Environment(\.trainerUnifiedTopBar) private var unifiedTopBar
    let card: Card

    init(@ViewBuilder card: () -> Card) { self.card = card() }

    var body: some View {
        TrainerSidebarViewport(heightLimit: theme.contentMinHeight) {
            ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    VStack(alignment: .leading, spacing: theme.sectionSpacing) {
                        card
                        Spacer()
                    }
                    // A permanent scrollbar takes space inside the sidebar.
                    // Let the cards yield that width instead of displacing it.
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, theme.sidebarPadding)
                    .padding(.bottom, theme.sidebarPadding)
                    .padding(.top, unifiedTopBar ? 0 : theme.sidebarPadding)
                    .coordinateSpace(name: TrainerSidebarSelection.stack)
                }
                .scrollBounceBehavior(.basedOnSize)
                .onPreferenceChange(TrainerSidebarSelection.self) { selection in
                    if let selection { proxy.scrollTo(selection.id, anchor: .top) }
                }
            }
        }
        .frame(width: theme.sidebarWidth)
        .trainerSurface(.sidebar)
    }
}
