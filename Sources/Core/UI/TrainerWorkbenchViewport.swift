import SwiftUI

private struct TrainerSectionNavigationKey: EnvironmentKey {
    static let defaultValue: (String, String?, String?) -> Void = { _, _, _ in }
}

extension EnvironmentValues {
    @Entry var trainerWorkbenchConstrained = false

    var trainerNavigateToSearchTarget: (String, String?, String?) -> Void {
        get { self[TrainerSectionNavigationKey.self] }
        set { self[TrainerSectionNavigationKey.self] = newValue }
    }
}

/// Each retained page keeps its own scroll viewport. The shared sidebar sends
/// requests to this owner instead of storing a proxy from a disappearing page.
struct TrainerWorkbenchViewport<Content: View, Feedback: View>: View {
    @Environment(\.trainerTheme) private var theme
    @Environment(\.trainerUnifiedTopBar) private var unifiedTopBar
    @Environment(\.trainerWorkbenchConstrained) private var constrained
    @Environment(\.trainerGamePageVisibility) private var pageVisibility

    @StateObject private var sectionScroll = TrainerSectionScroll()
    let navigation: TrainerSectionNavigation
    let content: Content
    let feedback: Feedback

    init(navigation: TrainerSectionNavigation, @ViewBuilder content: () -> Content,
         @ViewBuilder feedback: () -> Feedback) {
        self.navigation = navigation
        self.content = content()
        self.feedback = feedback()
    }

    var body: some View {
        // Keep the same scroll view and native field editors when the window
        // cannot grow to the combined sidebar and workbench minimum.
        ScrollView(constrained ? [.horizontal, .vertical] : .vertical) {
            content
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(width: constrained ? theme.contentMinWidth : nil)
                .padding(.horizontal, theme.pagePadding)
                .padding(.bottom, theme.pagePadding)
                .padding(.top, unifiedTopBar ? 0 : theme.pagePadding)
                .background(TrainerSectionViewportProbe(navigation: navigation).allowsHitTesting(false))
        }
        .overlay(alignment: .bottom) { feedback.padding(16) }
        .task(id: navigation.request) {
            guard let request = navigation.request else { return }
            // Newly revealed targets register after their native layout exists.
            // Keep only the current request across that presentation update.
            await Task.yield()
            guard !Task.isCancelled, pageVisibility?.isVisible ?? true else { return }
            sectionScroll.scroll(request, navigation: navigation)
        }
        .background {
            TrainerGamePageVisibilityObserver { visible in
                navigation.setVisible(visible)
                sectionScroll.setPageVisible(visible)
            }
        }
        .onDisappear { sectionScroll.cancel() }
        .environment(\.trainerSectionScroll, sectionScroll)
        .environment(\.trainerNavigateToSearchTarget, navigation.navigate(to:control:fallback:))
    }
}
