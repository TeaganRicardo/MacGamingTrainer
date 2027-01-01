import Combine
import SwiftUI

/// A live permission check belongs to the action itself, so a menu/button
/// captured before a busy or shutdown transition cannot rely on stale state.
package struct TrainerManagementAction: Identifiable {
    package enum Common: String {
        case refreshStatus, disableAll, profiles, shortcuts, log, diagnostics, logHistory, clearLogs, saveEditor, saveManagement

        var titleKey: String {
            switch self {
            case .refreshStatus: "host.refreshStatus"
            case .disableAll: "host.disableAll"
            case .profiles: "host.profile.title"
            case .diagnostics: "host.diagnostics.title"
            case .saveEditor: "host.saveEditor.title"
            case .shortcuts: "host.shortcutSettings"
            case .log: "host.viewLog"
            case .logHistory: "host.viewLogHistory"
            case .clearLogs: "host.clearCompletedLogs"
            case .saveManagement: "host.saveManagement"
            }
        }

        var icon: TrainerSemanticIcon {
            switch self {
            case .refreshStatus: TrainerSemanticIcon.Tool.refreshStatus
            case .disableAll: TrainerSemanticIcon.Tool.disableAll
            case .profiles: TrainerSemanticIcon.Tool.profiles
            case .diagnostics: TrainerSemanticIcon.Tool.diagnostics
            case .saveEditor: TrainerSemanticIcon.Tool.saveEditor
            case .shortcuts: TrainerSemanticIcon.Tool.shortcuts
            case .log: TrainerSemanticIcon.Tool.log
            case .logHistory: TrainerSemanticIcon.Tool.logHistory
            case .clearLogs: TrainerSemanticIcon.Tool.clearLogs
            case .saveManagement: TrainerSemanticIcon.Tool.saveManagement
            }
        }
    }

    package let id: String
    let title: String
    let icon: TrainerSemanticIcon
    /// Source keys are optional for old catalogs. Opted-in management search
    /// can resolve them in every language without deriving identity from copy.
    let searchTitleKey: String?
    let searchAliasKeys: [String]
    /// For an action that refuses a press from before its owner changed. Another
    /// generation is another action to draw.
    let generation: UInt64
    private let searchReason: () -> TrainerTextToken?
    private let availability: () -> Bool
    private let handler: () -> Void

    package init(id: String, title: String, icon: TrainerSemanticIcon,
         searchTitleKey: String? = nil, searchAliasKeys: [String] = [], generation: UInt64 = 0,
         searchUnavailableReason: @escaping () -> TrainerTextToken? = { nil },
         enabled: @escaping () -> Bool = { true }, action: @escaping () -> Void) {
        self.id = id
        self.title = title
        self.icon = icon
        self.searchTitleKey = searchTitleKey
        self.searchAliasKeys = searchAliasKeys
        self.generation = generation
        searchReason = searchUnavailableReason
        availability = enabled
        handler = action
    }

    @MainActor
    package init(_ common: Common, localization: TrainerLocalizationStore,
         searchAliasKeys: [String] = [], searchUnavailableReason: @escaping () -> TrainerTextToken? = { nil },
         enabled: @escaping () -> Bool = { true }, action: @escaping () -> Void) {
        self.init(id: common.rawValue, title: localization.localized(common.titleKey),
                  icon: common.icon, searchTitleKey: common.titleKey, searchAliasKeys: searchAliasKeys,
                  searchUnavailableReason: searchUnavailableReason, enabled: enabled, action: action)
    }

    var isEnabled: Bool { availability() }
    var searchUnavailableReason: TrainerTextToken? { searchReason() }

    func perform() {
        guard isEnabled else { return }
        handler()
    }
}

package struct TrainerManagementGroup: Identifiable {
    package let id: String
    let title: String
    let actions: [TrainerManagementAction]

    /// The commands and search keep their identities; their low-frequency
    /// log actions share one visible menu in the workbench.
    var groupedLogs: [TrainerManagementAction] {
        guard id == "maintenance" else { return [] }
        return actions.filter {
            ["log", "logHistory", "clearLogs"].contains($0.id)
        }
    }

    var pageActions: [TrainerManagementAction] {
        guard id == "daily" else { return actions }
        let frequent = ["refreshStatus", "disableAll"]
        return actions.filter { frequent.contains($0.id) } + actions.filter { !frequent.contains($0.id) }
    }

    func pageTargetID(for actionID: String) -> String {
        let logs = groupedLogs
        if logs.count > 1, logs.contains(where: { $0.id == actionID }) {
            return "management." + logs[0].id
        }
        return "management." + actionID
    }
}

/// One common grouping for the page and app menu. Optional document actions
/// are supplied only where the owning Host/tool-window capability is available.
package struct TrainerManagementCatalog {
    package struct Titles {
        package let daily: String?
        package let settings: String?
        package let maintenance: String?

        package init(daily: String? = nil, settings: String? = nil, maintenance: String? = nil) {
            self.daily = daily
            self.settings = settings
            self.maintenance = maintenance
        }

        @MainActor
        package init(localization: TrainerLocalizationStore) {
            self.init(
                daily: localization.localized("host.manage.daily"),
                settings: localization.localized("host.manage.settings"),
                maintenance: localization.localized("host.manage.maintenance")
            )
        }

        @MainActor
        func resolvingDefaults(localization: TrainerLocalizationStore) -> Titles {
            Titles(
                daily: daily ?? localization.localized("host.manage.daily"),
                settings: settings ?? localization.localized("host.manage.settings"),
                maintenance: maintenance ?? localization.localized("host.manage.maintenance")
            )
        }
    }

    package var titles: Titles
    package var refresh: TrainerManagementAction?
    package var disableAll: TrainerManagementAction?
    package var profiles: TrainerManagementAction?
    package var shortcuts: TrainerManagementAction?
    package var log: TrainerManagementAction?
    package var diagnostics: TrainerManagementAction?
    package var logHistory: TrainerManagementAction?
    package var clearLogs: TrainerManagementAction?
    package var saveEditor: TrainerManagementAction?
    package var saveManagement: TrainerManagementAction?
    package var additionalMaintenance: [TrainerManagementAction]

    package init(
        titles: TrainerManagementCatalog.Titles = .init(),
        refresh: TrainerManagementAction? = nil,
        disableAll: TrainerManagementAction? = nil,
        profiles: TrainerManagementAction? = nil,
        shortcuts: TrainerManagementAction? = nil,
        log: TrainerManagementAction? = nil,
        diagnostics: TrainerManagementAction? = nil,
        logHistory: TrainerManagementAction? = nil,
        clearLogs: TrainerManagementAction? = nil,
        saveEditor: TrainerManagementAction? = nil,
        saveManagement: TrainerManagementAction? = nil,
        additionalMaintenance: [TrainerManagementAction] = []
    ) {
        self.titles = titles
        self.refresh = refresh
        self.disableAll = disableAll
        self.profiles = profiles
        self.shortcuts = shortcuts
        self.log = log
        self.diagnostics = diagnostics
        self.logHistory = logHistory
        self.clearLogs = clearLogs
        self.saveEditor = saveEditor
        self.saveManagement = saveManagement
        self.additionalMaintenance = additionalMaintenance
    }

    @MainActor
    package func resolvingHostDefaults(
        localization: TrainerLocalizationStore,
        diagnostics diagnosticsService: TrainerDiagnosticsService,
        saveManagement hostSaveManagement: TrainerManagementAction? = nil
    ) -> TrainerManagementCatalog {
        var resolved = self
        resolved.titles = titles.resolvingDefaults(localization: localization)
        if resolved.log == nil {
            resolved.log = TrainerManagementAction(.log, localization: localization, action: diagnosticsService.openLog)
        }
        if resolved.logHistory == nil {
            resolved.logHistory = TrainerManagementAction(.logHistory, localization: localization,
                                                        action: diagnosticsService.openLogHistory)
        }
        if resolved.clearLogs == nil {
            resolved.clearLogs = TrainerManagementAction(.clearLogs, localization: localization,
                                                       action: diagnosticsService.clearCompletedLogs)
        }
        resolved.saveManagement = hostSaveManagement
        return resolved
    }

    package var groups: [TrainerManagementGroup] {
        var result: [TrainerManagementGroup] = []
        let dailyActions = [refresh, saveEditor, saveManagement, disableAll].compactMap { $0 }
        if !dailyActions.isEmpty {
            result.append(.init(id: "daily", title: titles.daily ?? "", actions: dailyActions))
        }
        let settingsActions = [profiles, shortcuts].compactMap { $0 }
        if !settingsActions.isEmpty {
            result.append(.init(id: "settings", title: titles.settings ?? "", actions: settingsActions))
        }
        let maintenance = [log, diagnostics, logHistory, clearLogs].compactMap { $0 } + additionalMaintenance
        if !maintenance.isEmpty {
            result.append(.init(id: "maintenance", title: titles.maintenance ?? "", actions: maintenance))
        }
        return result
    }
}

/// The Host's groups behind one stable environment value: a new environment value
/// makes every control on the page update. Resolving them reads much more than they
/// show, so only this source does it, never a view. It looks again when something it
/// read changes or the Host says so, because permissions can also depend on the game
/// process or a save, which no model publishes. A reader follows only the published
/// list or one action's permission. A press checks the live permission again.
@MainActor @Observable
package final class TrainerManagementGroupSource {
    struct Availability: Equatable {
        let enabled: Bool
        /// Why not, where the action can say so.
        let reason: TrainerTextToken?

        static let notOffered = Availability(enabled: false, reason: nil)

        private init(enabled: Bool, reason: TrainerTextToken?) {
            self.enabled = enabled
            self.reason = reason
        }

        @MainActor init(_ action: TrainerManagementAction) {
            let enabled = action.isEnabled
            self.init(enabled: enabled, reason: enabled ? nil : action.searchUnavailableReason)
        }
    }
    private struct Entry: Equatable {
        let group, groupTitle, id, title: String
        let icon: TrainerSemanticIcon
        let generation: UInt64
    }

    /// The actions by group, without what they allow now.
    package private(set) var groups: [TrainerManagementGroup] = []
    private let permissions = TrainerKeyedFields<String, Availability>()
    /// Every look follows this too, so the next one ends what the last one followed.
    private var latestLook = 0
    @ObservationIgnored private var looks = 0
    @ObservationIgnored private let resolve: () -> [TrainerManagementGroup]
    @ObservationIgnored private var hostChanges: AnyCancellable?

    /// A reader follows only this action.
    func availability(of action: TrainerManagementAction) -> Availability { permissions[action.id] ?? .notOffered }
    func allows(_ action: TrainerManagementAction.Common) -> Bool { permissions[action.rawValue]?.enabled == true }

    /// Create it outside a view's `body`, which would otherwise follow all that the first look reads.
    package init(changes: some Publisher<Void, Never>, resolve: @escaping () -> [TrainerManagementGroup]) {
        self.resolve = resolve
        look()
        hostChanges = changes.sink { [weak self] _ in self?.look() }
    }

    private static func entries(_ groups: [TrainerManagementGroup]) -> [Entry] {
        groups.flatMap { group in
            group.actions.map { .init(group: group.id, groupTitle: group.title, id: $0.id, title: $0.title, icon: $0.icon,
                                      generation: $0.generation) }
        }
    }

    private func look() {
        looks += 1
        latestLook = looks
        let number = looks
        let (found, allowed) = withObservationTracking {
            // A page without a coordinator creates its source while it draws. It must not follow each look.
            if number > 1 { _ = latestLook }
            let found = resolve()
            return (found, found.flatMap(\.actions).map { ($0.id, Availability($0)) })
        } onChange: { [weak self] in
            DispatchQueue.main.async { [weak self] in
                guard let self, self.looks == number else { return }
                self.look()
            }
        }
        if Self.entries(found) != Self.entries(groups) { groups = found }
        permissions.replace(with: Dictionary(allowed, uniquingKeysWith: { first, _ in first }))
    }
}

private struct TrainerManagementGroupsKey: EnvironmentKey {
    static let defaultValue: TrainerManagementGroupSource? = nil
}

extension EnvironmentValues {
    package var trainerManagementGroups: TrainerManagementGroupSource? {
        get { self[TrainerManagementGroupsKey.self] }
        set { self[TrainerManagementGroupsKey.self] = newValue }
    }
}

package struct TrainerManagementGroups: View {
    @Environment(\.trainerTheme) private var theme
    @EnvironmentObject private var localization: TrainerLocalizationStore
    let source: TrainerManagementGroupSource?

    package init(groups source: TrainerManagementGroupSource?) {
        self.source = source
    }

    private func buttons(_ group: TrainerManagementGroup, source: TrainerManagementGroupSource) -> some View {
        let logs = group.groupedLogs
        let groupedIDs = logs.count > 1 ? Set(logs.dropFirst().map(\.id)) : []
        return ForEach(group.pageActions.filter { !groupedIDs.contains($0.id) }) { action in
            if logs.count > 1 && action.id == logs[0].id {
                TrainerManagementLogMenu(title: localization.localized("host.manage.logs"), logs: logs,
                                         targetID: group.pageTargetID(for: action.id), source: source)
            } else {
                TrainerManagementButton(action: action, source: source)
            }
        }
    }

    package var body: some View {
        let groups = source?.groups ?? []
        return VStack(alignment: .leading, spacing: theme.sheetSpacing) {
            ForEach(groups.indices, id: \.self) { index in
                if index > 0 { Divider() }
                let group = groups[index]
                VStack(alignment: .leading, spacing: theme.controlPadding) {
                    if !group.title.isEmpty {
                        Text(group.title).font(.subheadline.weight(.semibold))
                    }
                    TrainerManagementActionLayout(spacing: theme.compactControlSpacing) {
                        if let source { buttons(group, source: source) }
                    }
                }
                .trainerControlTarget("management.group." + group.id)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct TrainerManagementButton: View {
    let action: TrainerManagementAction
    let source: TrainerManagementGroupSource

    var body: some View {
        TrainerSecondaryActionButton(title: action.title,
                                     enabled: source.availability(of: action).enabled,
                                     action: action.perform)
            .accessibilityIdentifier("trainer.management.\(action.id)")
            .trainerControlTarget("management." + action.id)
    }
}

private struct TrainerManagementLogMenu: View {
    let title: String
    let logs: [TrainerManagementAction]
    let targetID: String
    let source: TrainerManagementGroupSource

    var body: some View {
        Menu {
            ForEach(logs) { TrainerManagementMenuItem(action: $0, source: source) }
        } label: {
            Label(title, trainerIcon: logs[0].icon)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .disabled(!logs.contains { source.availability(of: $0).enabled })
        .accessibilityIdentifier("trainer.management.\(logs[0].id)")
        .trainerControlTarget(targetID)
    }
}

private struct TrainerManagementMenuItem: View {
    let action: TrainerManagementAction
    let source: TrainerManagementGroupSource

    var body: some View {
        Button(action: action.perform) { Label(action.title, trainerIcon: action.icon) }
            .disabled(!source.availability(of: action).enabled)
    }
}

/// Keep each button at its intrinsic width and wrap only where the next action will not fit.
private struct TrainerManagementActionLayout: Layout {
    let spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rects = frames(wrappingAt: proposal.width ?? .infinity, subviews: subviews)
        return CGSize(width: rects.map(\.maxX).max() ?? 0, height: rects.map(\.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, frame) in zip(subviews, frames(wrappingAt: bounds.width, subviews: subviews)) {
            view.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                       anchor: .topLeading, proposal: .unspecified)
        }
    }

    private func frames(wrappingAt width: CGFloat, subviews: Subviews) -> [CGRect] {
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        return subviews.map { view in
            let size = view.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > width {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            let frame = CGRect(origin: CGPoint(x: x, y: y), size: size)
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
            return frame
        }
    }
}

/// The App menu of the selected game: the same groups its page shows. It follows
/// the selection, and then that game alone.
package struct TrainerSelectedGameCommands: Commands {
    @ObservedObject private var application: TrainerApplicationCoordinator
    @ObservedObject private var localization: TrainerLocalizationStore

    package init(application: TrainerApplicationCoordinator, localization: TrainerLocalizationStore) {
        _application = ObservedObject(wrappedValue: application)
        _localization = ObservedObject(wrappedValue: localization)
    }

    package var body: some Commands {
        let context = application.terminationRequested ? nil : application.context(id: application.selectedGameID)
        if let context {
            CommandMenu(localization.localized("host.trainerMenu")) {
                TrainerManagementMenuItems(source: context.managementSource(localization: localization))
            }
        }
    }
}

private struct TrainerManagementMenuItems: View {
    let source: TrainerManagementGroupSource

    var body: some View {
        let groups = source.groups
        ForEach(groups.indices, id: \.self) { index in
            if index > 0 { Divider() }
            ForEach(groups[index].actions) { TrainerManagementMenuItem(action: $0, source: source) }
        }
    }
}
