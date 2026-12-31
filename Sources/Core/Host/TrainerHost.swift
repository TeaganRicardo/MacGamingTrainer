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
                if let search = context.resolvedWorkbenchSearch(management: management) {
                    TrainerHostWorkbenchSearch(catalog: search)
                }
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
                    let button = TrainerSectionButton(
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
                    if let shortcut = section.keyboardShortcut {
                        button.keyboardShortcut(shortcut)
                    } else {
                        button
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
            var reserved = Set(management.existingResultIDs.values)
            var seen: Set<String> = []
            let actions = source.groups.flatMap(\.actions).compactMap { action -> (result: Result, keys: [String])? in
                let id = management.resultID(for: action.id)
                guard seen.insert(id).inserted else { return nil }
                reserved.insert(id)
                let isAvailable = action.isEnabled
                let result = Result(id: id, title: action.title, detail: detail, icon: action.icon,
                    sectionID: management.sectionID, isAvailable: isAvailable, canNavigate: true,
                    unavailableReason: isAvailable ? nil : action.searchUnavailableReason.map { localization.string($0) },
                    onNavigate: {})
                return (result, [management.titleKey] + (action.searchTitleKey.map { [$0] } ?? []) + action.searchAliasKeys
                                + (management.aliasKeysByActionID[action.id] ?? []))
            }
            let moduleResults = search(query, localization).filter { !reserved.contains($0.id) }
            let matching = query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? actions
                : TrainerWorkbenchSearch.matches(query, entries: actions) { entry in
                    [entry.result.title, entry.result.detail] + entry.keys.flatMap { key in
                        TrainerPresentationLanguage.allCases.map { localization.string(key, language: $0) }
                    }
                }
            return moduleResults + matching.map(\.result)
        }
    }

    /// Search and explicit sidebar selection use the same section reveal callback.
    /// The section owns its disclosure state; Core decides when to reveal it.
    @MainActor func revealingSections(_ sections: [TrainerWorkbenchSectionItem]) -> Self {
        Self(query: query, placeholderKey: placeholderKey, emptyLabelKey: emptyLabelKey) { query, localization in
            search(query, localization).map { result in
                guard let select = sections.first(where: { $0.id == result.sectionID })?.onSelect else { return result }
                return Result(id: result.id, title: result.title, detail: result.detail, icon: result.icon,
                    sectionID: result.sectionID, isAvailable: result.isAvailable, canNavigate: result.canNavigate,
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
    @MainActor func reveal(_ result: Result, navigate: (String) -> Void) {
        result.onNavigate()
        clearQuery()
        navigate(result.sectionID)
    }
}

package struct TrainerHostWorkbenchSearch: View {
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @Environment(\.trainerNavigateToSection) private var navigate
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

struct TrainerHostSidebarCard: View {
    @Environment(\.trainerTheme) private var theme
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @ObservedObject private var context: TrainerGameContext
    private var model: any TrainerHostModel { context.hostModel }
    private var targetMonitor: TrainerTargetProcessMonitor { context.targetMonitor }
    let selected: Bool
    let onSelect: () -> Void

    init(context: TrainerGameContext, selected: Bool, onSelect: @escaping () -> Void) {
        _context = ObservedObject(wrappedValue: context)
        self.selected = selected
        self.onSelect = onSelect
    }

    private var launchAction: (@MainActor () -> Void)? {
        guard let launch = model.launchActionFromHost else { return nil }
        return {
            // Retain the existing owner and refresh before choosing launch or
            // connection; sidebar animation does not choose either action.
            targetMonitor.refresh()
            if targetMonitor.isRunning { context.performConnectionAction() }
            else { launch() }
        }
    }

    var body: some View {
        let pause = model.hostActionPause
        TrainerSidebarCard(
            descriptor: context.identity.descriptor, presentation: context.identity.presentation(),
            connected: model.connected, busy: context.backendStatus.busy, preserveStatusColor: pause?.preservesStatusColor == true,
            targetRunning: context.services.targetObservation.isRunning,
            operationToken: context.backendStatus.operation, statusToken: model.connectionStatus.title,
            detailToken: model.connectionDetailText, selected: selected, onSelect: onSelect
        ) {
            context.connectionStatusCard(onLaunch: launchAction)
                .environment(\.trainerActionPause, pause)
            TrainerHostSidebarSections(context: context, navigation: context.navigation)
        }
        .environment(\.trainerToolWindows, context.toolWindows.actions(localization: localization, theme: theme))
        .environment(\.trainerGamePageVisibility, context.pageVisibility)
    }
}
