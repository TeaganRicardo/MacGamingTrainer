import SwiftUI

package enum TrainerDiagnosticStatus: String {
    case passed, warning, failed, unknown

    var icon: TrainerSemanticIcon {
        switch self {
        case .passed: .success
        case .warning: .alert
        case .failed: .failure
        case .unknown: .question
        }
    }
}

package struct TrainerDiagnosticEntry: Identifiable {
    package let id: String
    let name: String
    let detail: String
    let status: TrainerDiagnosticStatus
    let replacesNativeDetailOnChange: Bool

    package init(id: String, name: String, detail: String, status: TrainerDiagnosticStatus,
                 replacesNativeDetailOnChange: Bool = false) {
        self.id = id
        self.name = name
        self.detail = detail
        self.status = status
        self.replacesNativeDetailOnChange = replacesNativeDetailOnChange
    }

    @MainActor
    package init(check: TrainerDiagnosticCheck, localization: TrainerLocalizationStore,
                 replacesNativeDetailOnChange: Bool = false) {
        self.init(
            id: check.id,
            name: localization.string(check.name),
            detail: localization.string(check.detail),
            status: check.status,
            replacesNativeDetailOnChange: replacesNativeDetailOnChange
        )
    }
}

package struct TrainerDiagnosticsLabels {
    let title: String
    let explanation: String
    let refresh: String
    let export: String

    @MainActor
    package init(localization: TrainerLocalizationStore, explanation: String,
                 title: String? = nil, refresh: String? = nil, export: String? = nil) {
        self.init(title: title ?? localization.localized("host.diagnostics.title"),
                  explanation: explanation,
                  refresh: refresh ?? localization.localized("host.diagnostics.rerun"),
                  export: export ?? localization.localized("host.diagnostics.export"))
    }

    package init(title: String, explanation: String, refresh: String, export: String) {
        self.title = title
        self.explanation = explanation
        self.refresh = refresh
        self.export = export
    }
}

package struct TrainerDiagnosticsActions {
    let refresh: () -> Void
    let export: () -> Void
    let dismiss: () -> Void

    package init(refresh: @escaping () -> Void, export: @escaping () -> Void, dismiss: @escaping () -> Void) {
        self.refresh = refresh
        self.export = export
        self.dismiss = dismiss
    }
}

/// Generic diagnostic presentation. Check collection, safety, names and export
/// contents belong to the caller; the summary counts the results actually shown.
package struct TrainerDiagnosticsView: View {
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @Environment(\.trainerTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var lifetime = TrainerSheetLifetime()

    let labels: TrainerDiagnosticsLabels
    let checks: [TrainerDiagnosticEntry]
    let busy: Bool
    let canRefresh: Bool
    let canExport: Bool
    var error = ""
    let actions: TrainerDiagnosticsActions

    package init(labels: TrainerDiagnosticsLabels, checks: [TrainerDiagnosticEntry], busy: Bool, canRefresh: Bool, canExport: Bool, error: String = "", actions: TrainerDiagnosticsActions) {
        self.labels = labels
        self.checks = checks
        self.busy = busy
        self.canRefresh = canRefresh
        self.canExport = canExport
        self.error = error
        self.actions = actions
    }

    private var passed: Int { checks.filter { $0.status == .passed }.count }

    private func detailText(_ check: TrainerDiagnosticEntry) -> some View {
        let detail = Text(check.detail).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
        return Group {
            if check.replacesNativeDetailOnChange {
                // The selectable AppKit backing node can keep its prior AX
                // value when only the report text changes in a stable row.
                detail.id(check.detail)
            } else {
                detail
            }
        }
        .contentTransition(.opacity)
        .animation(TrainerMotion.animation(.transientFeedback, reduceMotion: reduceMotion), value: check.detail)
    }

    package var body: some View {
        let presentationID = lifetime.id
        TrainerSheetScaffold(title: labels.title, icon: TrainerSemanticIcon.Tool.diagnostics, width: 700, minimumWidth: 360) {
            Text("\(passed)/\(checks.count)").font(.headline).monospacedDigit()
                .accessibilityLabel(localization.localized("host.diagnostics.summary",
                    arguments: [String(passed), String(checks.count)]))
                .contentTransition(.opacity)
                .animation(TrainerMotion.animation(.transientFeedback, reduceMotion: reduceMotion), value: "\(passed)/\(checks.count)")
            TrainerLoadingIndicator()
                .opacity(busy ? 1 : 0).accessibilityHidden(!busy)
                .animation(TrainerMotion.animation(.transientFeedback, reduceMotion: reduceMotion), value: busy)
            Button {
                guard lifetime.accepts(presentationID), !busy, canExport else { return }
                actions.export()
            } label: {
                Label(labels.export, trainerIcon: TrainerSemanticIcon.Tool.exportDiagnostics)
            }
            .disabled(!lifetime.isActive || busy || !canExport)
            .help(labels.explanation)
            Button {
                guard lifetime.accepts(presentationID), !busy, canRefresh else { return }
                actions.refresh()
            } label: {
                Label(labels.refresh, trainerIcon: .refresh)
            }
            .disabled(!lifetime.isActive || busy || !canRefresh)
            .help(labels.explanation)
        } content: {
            ScrollView {
                LazyVStack(spacing: 8) {
                    if checks.isEmpty && !busy {
                        TrainerEmptyState(text: localization.localized("host.diagnostics.empty"))
                            .transition(.opacity)
                    }
                    ForEach(checks) { check in
                        TrainerListCard {
                            HStack(alignment: .top, spacing: 12) {
                                TrainerGlyph(check.status.icon)
                                    .foregroundStyle(check.status == .passed ? theme.success : theme.warning)
                                    .accessibilityLabel(localization.localized("host.diagnostics." + check.status.rawValue))
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(check.name).font(.subheadline.weight(.semibold))
                                        .contentTransition(.opacity)
                                        .animation(TrainerMotion.animation(.transientFeedback, reduceMotion: reduceMotion), value: check.name)
                                    if !check.detail.isEmpty {
                                        detailText(check)
                                    }
                                }
                                Spacer()
                            }
                        }
                    }
                }
                .animation(TrainerMotion.animation(.transientFeedback, reduceMotion: reduceMotion), value: checks.isEmpty && !busy)
            }.frame(minHeight: 260, maxHeight: 430)
            Text(error).foregroundStyle(theme.warning).fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .frame(minHeight: 18, alignment: .leading)
                .accessibilityHidden(error.isEmpty)
                .contentTransition(.opacity)
                .animation(TrainerMotion.animation(.transientFeedback, reduceMotion: reduceMotion), value: error)
        } footer: {
            HStack {
                Spacer()
                Button(localization.localized("host.done")) {
                    guard lifetime.accepts(presentationID) else { return }
                    lifetime.invalidate()
                    actions.dismiss()
                }
                .disabled(busy)
                .keyboardShortcut(.defaultAction)
            }
        }
        .trainerSheetDoneGestures(enabled: lifetime.accepts(presentationID) && !busy) {
            lifetime.invalidate()
            actions.dismiss()
        }
        .onAppear { lifetime.appear() }
        .onDisappear { lifetime.invalidate() }
    }
}
