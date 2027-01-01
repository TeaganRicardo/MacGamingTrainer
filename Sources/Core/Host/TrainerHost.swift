import AppKit
import Combine
import SwiftUI

/// The page frame does not observe the Host context, which publishes several
/// times per setting edit: each redraw would update every control on the page.
/// A view that shows Host state observes it itself.
struct TrainerHostView<Model: TrainerHostModel>: View {
    @Environment(\.trainerTheme) private var theme
    @EnvironmentObject private var localization: TrainerLocalizationStore
    private let context: TrainerGameContext
    // Only a legacy `ObservableObject` model publishes here.
    @ObservedObject private var model: Model

    init(context: TrainerGameContext, model: Model) {
        self.context = context
        _model = ObservedObject(wrappedValue: model)
    }

    var body: some View {
        TrainerWorkbenchViewport(navigation: context.navigation) {
            VStack(alignment: .leading, spacing: theme.pageSpacing) {
                let management = TrainerManagementGroupSource(changes: context.objectWillChange) {
                    context.managementGroups(localization: localization, theme: theme)
                }
                TrainerHostSearchRegion(context: context, management: management)
                context.presentation.content()
                    .environment(\.trainerManagementGroups, management)
            }
            .frame(minWidth: theme.contentMinWidth, maxWidth: .infinity, minHeight: theme.contentMinHeight, alignment: .topLeading)
        } feedback: {
            TrainerHostOperationFeedback(feedback: context.feedback)
        }
        .environment(\.trainerToolWindows, context.toolWindows.actions(localization: localization, theme: theme))
        .environment(\.trainerGamePageVisibility, context.pageVisibility)
        .onAppear {
            context.targetMonitor.refreshForDisplay()
        }
    }
}

/// Constructing the catalog's Binding reads the current query. Keep that
/// observation here so typing doesn't recreate the entire workbench.
private struct TrainerHostSearchRegion: View {
    let context: TrainerGameContext
    let management: TrainerManagementGroupSource

    var body: some View {
        if let search = context.resolvedWorkbenchSearch(management: management) {
            TrainerHostWorkbenchSearch(catalog: search)
        }
    }
}

private struct TrainerSelectedSectionAnchor: PreferenceKey {
    static let defaultValue: Anchor<CGPoint>? = nil
    static func reduce(value: inout Anchor<CGPoint>?, nextValue: () -> Anchor<CGPoint>?) {
        value = value ?? nextValue()
    }
}

/// Observe selection directly. Passing a new navigate closure through the
/// environment invalidates every section button on each status publication.
struct TrainerHostSidebarSections: View {
    @Environment(\.trainerTheme) private var theme
    @EnvironmentObject private var localization: TrainerLocalizationStore
    let context: TrainerGameContext
    let navigation: TrainerSectionNavigation

    var body: some View {
        let sections = context.presentation.sections()
        let selectedSection = navigation.selection ?? sections.first?.id
        TrainerHostSidebarSectionStack(feedback: context.feedback, diagnostics: context.services.diagnostics) {
            if !sections.isEmpty {
                Divider().padding(.vertical, 2)
                ForEach(sections) { section in
                    if section.separatedFromPrevious { Divider().padding(.vertical, 2) }
                    TrainerSectionButton(
                        title: localization.string(section.titleKey),
                        icon: section.icon,
                        compact: true
                    ) {
                        if let catalog = context.presentation.search() {
                            catalog.selectSection(section, navigate: navigation.navigate(to:))
                        } else {
                            section.onSelect?()
                            navigation.navigate(to: section.id)
                        }
                    }
                    .accessibilityIdentifier("trainer.section.\(section.id)")
                    .anchorPreference(key: TrainerSelectedSectionAnchor.self, value: .leading) {
                        selectedSection == section.id ? $0 : nil
                    }
                }
            }
        }
        // Keep one moving marker outside the buttons. Its row can wrap or
        // follow a divider, so resolve its position in the actual stack.
        .overlayPreferenceValue(TrainerSelectedSectionAnchor.self) { anchor in
            if let anchor {
                GeometryReader { geometry in
                    let leading = geometry[anchor]
                    Capsule()
                        .fill(theme.accent)
                        .frame(width: 2, height: 20)
                        .position(x: leading.x - 11, y: leading.y)
                        .animation(TrainerMotion.animation(.selection), value: selectedSection)
                }
                .allowsHitTesting(false)
            }
        }
    }
}

extension TrainerWorkbenchSearchCatalog {
    /// The Host uses the same live resolved groups that supply the rendered
    /// management controls. Search only reveals their section, never performs
    /// an action (even if a returned management control is enabled).
    @MainActor package func includingManagement(from source: TrainerManagementGroupSource) -> Self {
        guard let management else { return self }
        return Self(query: query, placeholderKey: placeholderKey, emptyLabelKey: emptyLabelKey) { query, localization in
            let detail = localization.string(management.titleKey)
            var seen: Set<String> = []
            let actions = source.groups.flatMap { group in group.actions.map { (group, $0) } }
                .compactMap { group, action -> (result: Result, keys: [String])? in
                let id = management.resultID(for: action.id)
                guard seen.insert(id).inserted else { return nil }
                let isAvailable = action.isEnabled
                let result = Result(id: id, title: action.title, detail: detail, icon: action.icon,
                    sectionID: management.sectionID, targetID: group.pageTargetID(for: action.id), fallbackID: "management.group." + group.id,
                    relevance: TrainerWorkbenchSearch.relevance(query, titles: [action.title] +
                        (action.searchTitleKey.map { key in TrainerPresentationLanguage.allCases.map { localization.string(key, language: $0) } } ?? [])),
                    isAvailable: isAvailable, canNavigate: true,
                    unavailableReason: isAvailable ? nil : action.searchUnavailableReason.map { localization.string($0) },
                    onNavigate: {})
                return (result, [management.titleKey] + (action.searchTitleKey.map { [$0] } ?? []) + action.searchAliasKeys
                                + (management.aliasKeysByActionID[action.id] ?? []))
            }
            let moduleResults = search(query, localization).filter { !seen.contains($0.id) }
            let matching = query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? actions
                : TrainerWorkbenchSearch.matches(query, entries: actions) { entry in
                    [entry.result.title, entry.result.detail] + entry.keys.flatMap { key in
                        TrainerPresentationLanguage.allCases.map { localization.string(key, language: $0) }
                    }
                }
            return (moduleResults + matching.map(\.result)).sorted { $0.relevance < $1.relevance }
        }
    }

    /// Search and explicit sidebar selection use the same section reveal callback.
    /// The section owns its disclosure state; Core decides when to reveal it.
    @MainActor func revealingSections(_ sections: [TrainerWorkbenchSectionItem]) -> Self {
        Self(query: query, placeholderKey: placeholderKey, emptyLabelKey: emptyLabelKey) { query, localization in
            search(query, localization).map { result in
                guard let select = sections.first(where: { $0.id == result.sectionID })?.onSelect else { return result }
                return Result(id: result.id, title: result.title, detail: result.detail, icon: result.icon,
                    sectionID: result.sectionID, targetID: result.targetID, fallbackID: result.fallbackID,
                    relevance: result.relevance, isAvailable: result.isAvailable, canNavigate: result.canNavigate,
                    unavailableReason: result.unavailableReason, onNavigate: {
                        result.onNavigate()
                        select()
                    })
            }
        }
    }

    @MainActor func clearQuery() {
        if !query.wrappedValue.isEmpty { query.wrappedValue = "" }
    }

    @MainActor func selectSection(_ section: TrainerWorkbenchSectionItem, navigate: (String) -> Void) {
        section.onSelect?()
        clearQuery()
        navigate(section.id)
    }

    /// The search presentation has already resolved the current navigable result.
    /// Keep module-specific reveal work, then clear the shared search before navigation.
    @MainActor func reveal(_ result: Result, navigate: (String, String?, String?) -> Void) {
        result.onNavigate()
        clearQuery()
        navigate(result.sectionID, result.targetID, result.fallbackID)
    }
}

package struct TrainerHostWorkbenchSearch: View {
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @Environment(\.trainerNavigateToSearchTarget) private var navigate
    let catalog: TrainerWorkbenchSearchCatalog

    package init(catalog: TrainerWorkbenchSearchCatalog) {
        self.catalog = catalog
    }

    package var body: some View {
        TrainerWorkbenchSearchField(
            text: catalog.query,
            placeholder: localization.string(catalog.placeholderKey),
            clearLabel: localization.localized("host.search.clear"),
            emptyLabel: localization.string(catalog.emptyLabelKey),
            search: { query in catalog.search(query, localization) },
            title: { $0.title },
            detail: { $0.detail },
            icon: { $0.icon },
            isAvailable: { $0.isAvailable },
            canNavigate: { $0.canNavigate },
            unavailableReason: { $0.unavailableReason },
            onNavigate: { result in
                catalog.reveal(result, navigate: navigate)
            }
        )
    }
}

/// The expanded card and the selected icon's popover use the same live
/// actions, including module overrides, pause and recovery eligibility.
struct TrainerSidebarConnectionControls: View {
    @ObservedObject var context: TrainerGameContext

    private var launchAction: (@MainActor () -> Void)? {
        guard let launch = context.hostModel.launchActionFromHost else { return nil }
        return {
            // The game may have appeared while the controls were visible.
            context.targetMonitor.refresh()
            if context.targetMonitor.isRunning { context.performConnectionAction() }
            else { launch() }
        }
    }

    var body: some View {
        context.connectionStatusCard(onLaunch: launchAction)
            .environment(\.trainerActionPause, context.hostModel.hostActionPause)
    }
}

struct TrainerHostSidebarCard: View {
    @Environment(\.trainerTheme) private var theme
    @EnvironmentObject private var localization: TrainerLocalizationStore
    let context: TrainerGameContext
    let selected: Bool
    let onSelect: () -> Void

    var body: some View {
        TrainerSidebarCard(
            descriptor: context.identity.descriptor, presentation: context.identity.presentation(),
            statusIndicator: TrainerGameStatusIndicator(context: context), selected: selected, onSelect: onSelect
        ) {
            TrainerSidebarConnectionControls(context: context)
            TrainerHostSidebarSections(context: context, navigation: context.navigation)
        }
        .environment(\.trainerToolWindows, context.toolWindows.actions(localization: localization, theme: theme))
        .environment(\.trainerGamePageVisibility, context.pageVisibility)
    }
}
