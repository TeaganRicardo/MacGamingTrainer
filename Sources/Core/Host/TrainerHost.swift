import AppKit
import Combine
import SwiftUI

/// The page frame does not observe the Host context, which publishes several
/// times per setting edit: each redraw would update every control on the page.
/// A view that shows Host state observes it itself.
struct TrainerHostView<Module: TrainerGameModule>: View {
    @Environment(\.trainerTheme) private var theme
    @EnvironmentObject private var localization: TrainerLocalizationStore
    private let context: TrainerGameContext<Module>
    // Only a legacy `ObservableObject` model publishes here.
    @ObservedObject private var model: Module.Model

    init(context: TrainerGameContext<Module>) {
        self.context = context
        _model = ObservedObject(wrappedValue: context.model)
    }

    var body: some View {
        TrainerWorkbenchViewport(navigation: context.navigation) {
            VStack(alignment: .leading, spacing: theme.pageSpacing) {
                if let search = Module.workbenchSearch(model: model) {
                    TrainerHostWorkbenchSearch(catalog: search)
                }
                Module.makeContent(model: model)
                    .environment(\.trainerManagementGroups,
                                 TrainerManagementGroupSource(changes: context.objectWillChange) {
                                     context.managementGroups(localization: localization, theme: theme)
                                 })
            }
            .frame(minWidth: theme.contentMinWidth, maxWidth: .infinity, minHeight: theme.contentMinHeight, alignment: .topLeading)
        } feedback: {
            TrainerHostOperationFeedback(feedback: context.feedback)
        }
        .environment(\.trainerToolWindows, context.toolWindows.actions(localization: localization, theme: theme))
        .environment(\.trainerGamePageVisibility, context.pageVisibility)
        .onAppear {
            context.targetMonitor.refresh()
        }
    }
}

/// Observe selection directly. Passing a new navigate closure through the
/// environment invalidates every section button on each status publication.
struct TrainerHostSidebarSections<Module: TrainerGameModule>: View {
    @EnvironmentObject private var localization: TrainerLocalizationStore
    let context: TrainerGameContext<Module>
    @ObservedObject var navigation: TrainerSectionNavigation

    var body: some View {
        let sections = Module.workbenchSections(model: context.model)
        let selectedSection = navigation.selection
        TrainerHostSidebarSectionStack(feedback: context.feedback, diagnostics: context.services.diagnostics) {
            if !sections.isEmpty {
                Divider().padding(.vertical, 2)
                ForEach(sections) { section in
                    if section.separatedFromPrevious { Divider().padding(.vertical, 2) }
                    let button = TrainerSectionButton(
                        title: localization.string(section.titleKey),
                        icon: section.icon,
                        selected: selectedSection == section.id
                            || (selectedSection == nil && section.id == sections.first?.id),
                        compact: true
                    ) {
                        section.onSelect?()
                        Module.workbenchSearch(model: context.model)?.clearQuery()
                        navigation.navigate(to: section.id)
                    }
                    .accessibilityIdentifier("trainer.section.\(section.id)")
                    if let shortcut = section.keyboardShortcut {
                        button.keyboardShortcut(shortcut)
                    } else {
                        button
                    }
                }
            }
        }
    }
}

extension TrainerWorkbenchSearchCatalog {
    @MainActor func clearQuery() {
        if !query.wrappedValue.isEmpty { query.wrappedValue = "" }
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

struct TrainerHostSidebarCard<Module: TrainerGameModule>: View {
    @Environment(\.trainerTheme) private var theme
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @ObservedObject private var context: TrainerGameContext<Module>
    private var model: Module.Model { context.model }
    private var targetMonitor: TrainerTargetProcessMonitor { context.targetMonitor }
    let selected: Bool
    let onSelect: () -> Void

    init(context: TrainerGameContext<Module>, selected: Bool, onSelect: @escaping () -> Void) {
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
            descriptor: Module.descriptor, presentation: Module.presentation,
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
