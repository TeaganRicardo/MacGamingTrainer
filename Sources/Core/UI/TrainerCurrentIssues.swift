import SwiftUI

/// A bounded projection of a module's current owner state, never a
/// notification history. The module decides what is current; Core presents it.
package struct TrainerCurrentIssue: Identifiable, Equatable {
    package let id: String
    package let text: TrainerTextToken
    let title: TrainerTextToken?
    /// A newer game module may solve it.
    let offersModules: Bool
    /// The module's own words for it, which `text` says better.
    let replacedKey: String?

    package init(id: String, text: TrainerTextToken, title: TrainerTextToken? = nil, offersModules: Bool = false,
                 replacedKey: String? = nil) {
        self.id = id
        self.text = text
        self.title = title
        self.offersModules = offersModules
        self.replacedKey = replacedKey
    }
}

/// Where the player gets the App and the game modules.
struct TrainerDownloadsLink: View {
    @EnvironmentObject private var localization: TrainerLocalizationStore
    private static let page = URL(string: "https://github.com/TeaganRicardo/MacGamingTrainer#download")!

    var body: some View {
        Link(localization.localized("host.modules.get"), destination: Self.page)
            .help(Self.page.absoluteString)
    }
}

/// The operation toast of a module page. A warning offers its details while
/// the module still reports current issues; a routine notice only dismisses.
package struct TrainerOperationFeedback: View {
    let notice: TrainerFeedbackNotice?
    let hasCurrentIssues: Bool
    let detailsNoticeID: UUID?
    let onDismiss: (UUID) -> Void
    let onShowDetails: (UUID) -> Void

    package init(notice: TrainerFeedbackNotice?, hasCurrentIssues: Bool, detailsNoticeID: UUID?, onDismiss: @escaping (UUID) -> Void, onShowDetails: @escaping (UUID) -> Void) {
        self.notice = notice
        self.hasCurrentIssues = hasCurrentIssues
        self.detailsNoticeID = detailsNoticeID
        self.onDismiss = onDismiss
        self.onShowDetails = onShowDetails
    }

    package var body: some View {
        TrainerFeedbackOverlay(
            notice: notice,
            onDismiss: onDismiss,
            onDetails: notice?.tone == .warning && hasCurrentIssues ? onShowDetails : nil,
            detailsNoticeID: detailsNoticeID
        )
    }
}

/// The sidebar entry for a module's current issues. It exists only while the
/// module reports an issue; the module owns whether its details are presented,
/// and resolution or a hidden page retires that presentation.
package struct TrainerCurrentIssuesEntry: View {
    @EnvironmentObject private var localization: TrainerLocalizationStore
    let issues: [TrainerCurrentIssue]
    let detailsPresented: Bool
    let onShowDetails: () -> Void
    let onCloseDetails: () -> Void
    let onOpenLog: () -> Void

    package init(issues: [TrainerCurrentIssue], detailsPresented: Bool, onShowDetails: @escaping () -> Void, onCloseDetails: @escaping () -> Void, onOpenLog: @escaping () -> Void) {
        self.issues = issues
        self.detailsPresented = detailsPresented
        self.onShowDetails = onShowDetails
        self.onCloseDetails = onCloseDetails
        self.onOpenLog = onOpenLog
    }

    package var body: some View {
        Button(action: onShowDetails) {
            Label(localization.localized("host.feedback.currentIssues"), trainerIcon: TrainerSemanticIcon.Tool.currentIssues)
                .font(.callout)
        }
        .popover(isPresented: Binding(
            get: { detailsPresented },
            set: { if !$0 { onCloseDetails() } }
        )) {
            TrainerFeedbackDetails(issues: issues, onOpenLog: onOpenLog, onClose: onCloseDetails)
        }
        .background {
            TrainerGamePageVisibilityObserver { visible in
                if !visible { onCloseDetails() }
            }
        }
    }
}

struct TrainerFeedbackDetails: View {
    @Environment(\.trainerTheme) private var theme
    @EnvironmentObject private var localization: TrainerLocalizationStore
    let issues: [TrainerCurrentIssue]
    let onOpenLog: () -> Void
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: theme.sheetSpacing) {
            Text(localization.localized("host.feedback.currentIssues")).font(.headline)
            ScrollView {
                VStack(alignment: .leading, spacing: theme.sheetSpacing) {
                    ForEach(issues) { issue in
                        VStack(alignment: .leading, spacing: 4) {
                            if let title = issue.title { Text(localization.string(title)).font(.subheadline.weight(.medium)) }
                            Text(localization.string(issue.text))
                                .fixedSize(horizontal: false, vertical: true)
                                .textSelection(.enabled)
                            if issue.offersModules { TrainerDownloadsLink() }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .frame(maxHeight: 320)
            HStack {
                TrainerSecondaryActionButton(title: localization.localized("host.viewLog"), widthRole: .sheet,
                                             action: onOpenLog)
                Spacer()
                TrainerPrimaryActionButton(title: localization.localized("host.feedback.closeDetails"), widthRole: .sheet,
                                           action: onClose)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(theme.panelPadding)
        .frame(width: theme.popoverDetailsWidth)
        .trainerSurface(.canvas)
        .onExitCommand(perform: onClose)
    }
}

package struct TrainerHostOperationFeedback: View {
    let feedback: TrainerFeedbackCenter

    package init(feedback: TrainerFeedbackCenter) {
        self.feedback = feedback
    }

    package var body: some View {
        TrainerOperationFeedback(
            notice: feedback.notice,
            hasCurrentIssues: !feedback.issues.isEmpty,
            detailsNoticeID: feedback.detailsNoticeID,
            onDismiss: feedback.dismiss,
            onShowDetails: { feedback.showDetails(for: $0) }
        )
    }
}

/// The sections and, below them, the entry of the current issues. A toast or an
/// opened popover does not reach the sections.
struct TrainerHostSidebarSectionStack<Sections: View>: View {
    let feedback: TrainerFeedbackCenter
    let diagnostics: TrainerDiagnosticsService
    let sections: Sections

    init(feedback: TrainerFeedbackCenter, diagnostics: TrainerDiagnosticsService, @ViewBuilder sections: () -> Sections) {
        self.feedback = feedback
        self.diagnostics = diagnostics
        self.sections = sections()
    }

    var body: some View {
        let issues = feedback.issues
        VStack(alignment: .leading, spacing: 4) {
            sections
            if !issues.isEmpty { TrainerSidebarIssues(feedback: feedback, diagnostics: diagnostics, issues: issues) }
        }
    }
}

private struct TrainerSidebarIssues: View {
    let feedback: TrainerFeedbackCenter
    let diagnostics: TrainerDiagnosticsService
    /// Handed over, so that closing details keep their text once the issues are gone.
    let issues: [TrainerCurrentIssue]

    var body: some View {
        TrainerCurrentIssuesEntry(
            issues: issues,
            detailsPresented: feedback.detailsPresented,
            onShowDetails: { feedback.showDetails() },
            onCloseDetails: feedback.closeDetails,
            onOpenLog: diagnostics.openLog
        )
    }
}
