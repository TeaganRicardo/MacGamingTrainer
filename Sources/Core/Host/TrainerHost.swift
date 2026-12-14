import AppKit
import Combine
import SwiftUI

struct TrainerHostView<Module: TrainerGameModule>: View {
    @Environment(\.trainerTheme) private var theme
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @ObservedObject private var context: TrainerGameContext<Module>
    @ObservedObject private var model: Module.Model
    @ObservedObject private var targetMonitor: TrainerTargetProcessMonitor
    @ObservedObject private var saveManager: TrainerSaveManagerModel
    private var toolWindows: TrainerToolWindowStore { context.toolWindows }

    init(context: TrainerGameContext<Module>) {
        _context = ObservedObject(wrappedValue: context)
        _model = ObservedObject(wrappedValue: context.model)
        _targetMonitor = ObservedObject(wrappedValue: context.targetMonitor)
        _saveManager = ObservedObject(wrappedValue: context.saveManager)
    }

    var body: some View {
        TrainerWorkbenchViewport(navigation: context.navigation) {
            VStack(alignment: .leading, spacing: theme.pageSpacing) {
                if let search = Module.workbenchSearch(model: model) {
                    TrainerHostWorkbenchSearch(catalog: search)
                }
                Module.makeContent(model: model)
                    .environment(\.trainerManagementGroups,
                                 context.managementGroups(localization: localization, theme: theme))
            }
            .frame(minWidth: theme.contentMinWidth, maxWidth: .infinity, minHeight: theme.contentMinHeight, alignment: .topLeading)
        } feedback: {
            TrainerHostOperationFeedback(feedback: context.feedback)
        }
        .environment(\.trainerToolWindows, toolWindows.actions(localization: localization, theme: theme))
        .environment(\.trainerGamePageVisibility, context.pageVisibility)
        .onAppear {
            targetMonitor.refresh()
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
        if !sections.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Divider().padding(.vertical, 2)
                ForEach(sections) { section in
                    if section.separatedFromPrevious { Divider().padding(.vertical, 2) }
                    let button = TrainerSectionButton(
                        title: localization.string(section.titleKey),
                        icon: section.icon,
                        selected: selectedSection == section.id
                            || (selectedSection == nil && section.id == sections.first?.id)
                    ) {
                        section.onSelect?()
                        navigation.navigate(to: section.id)
                    }
                    .accessibilityIdentifier("trainer.section.\(section.id)")
                    if let shortcut = section.keyboardShortcut {
                        button.keyboardShortcut(shortcut)
                    } else {
                        button
                    }
                }
                TrainerHostSidebarIssuesEntry(feedback: context.feedback, diagnostics: context.services.diagnostics)
            }
        } else {
            TrainerHostSidebarIssuesEntry(feedback: context.feedback, diagnostics: context.services.diagnostics)
        }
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
                result.onNavigate()
                navigate(result.sectionID)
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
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
        let busyAnimation = model.defersActionDimming
            ? TrainerMotion.animation(.transientFeedback, reduceMotion: reduceMotion)?.delay(0.12) : nil
        TrainerSidebarCard(
            descriptor: Module.descriptor, presentation: Module.presentation,
            connected: model.connected, busy: context.backendStatus.busy, targetRunning: context.services.targetObservation.isRunning,
            operationToken: context.backendStatus.operation, statusToken: model.statusTitle,
            detailToken: model.connectionDetailText, selected: selected, onSelect: onSelect,
            busyAnimation: busyAnimation
        ) {
            context.connectionStatusCard(onLaunch: launchAction)
                .environment(\.trainerKeepsActionAppearance, model.defersActionDimming
                    && context.session.targetOwnershipIssue == nil && model.primaryConnectionAction == nil)
            TrainerHostSidebarSections(context: context, navigation: context.navigation)
        }
        .environment(\.trainerToolWindows, context.toolWindows.actions(localization: localization, theme: theme))
        .environment(\.trainerGamePageVisibility, context.pageVisibility)
    }
}
