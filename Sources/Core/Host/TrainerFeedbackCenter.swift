import Combine
import Foundation
import Observation

/// Persistent per-context feedback center shared between Host chrome and the
/// active game model.
///
/// The center holds transient page notices, details popover presentation state,
/// backend-status error/notice transitions, and merged current issues from Core
/// and the module. Each view follows only what it shows: a notice comes and goes
/// without the sidebar, which shows `issues`.
@MainActor @Observable
package final class TrainerFeedbackCenter {
    package private(set) var notice: TrainerFeedbackNotice?
    package private(set) var detailsPresented = false
    package private(set) var detailsNoticeID: UUID?
    /// What views show of `currentIssues`, published only when it differs.
    private(set) var issues: [TrainerCurrentIssue] = []

    @ObservationIgnored private var backendStatus: TrainerBackendStatus
    @ObservationIgnored private var issueProvider: @MainActor () -> [TrainerCurrentIssue] = { [] }
    @ObservationIgnored private var issueSubscription: AnyCancellable?
    @ObservationIgnored private var suppressNextStatusNotice = false
    @ObservationIgnored private var suppressNextStatusError = false
    @ObservationIgnored private var suppressStatusErrorPredicate: (@MainActor (TrainerBackendStatus) -> Bool)?
    @ObservationIgnored private var suppressTransientErrorIssue = false
    @ObservationIgnored private var transientBackendError: TrainerTextToken?
    @ObservationIgnored private var unconfirmedLaunch = false
    private static let launchWarning = TrainerTextToken(key: "host.launchUnconfirmed")

    package init(initialStatus: TrainerBackendStatus = TrainerBackendStatus()) {
        self.backendStatus = initialStatus
        syncCurrentIssues()
    }

    package func setIssueProvider(_ provider: @escaping @MainActor () -> [TrainerCurrentIssue]) {
        issueSubscription = nil
        issueProvider = provider
        syncCurrentIssues()
    }

    package func setIssueProvider<Owner: ObservableObject>(
        observing owner: Owner,
        _ provider: @escaping @MainActor () -> [TrainerCurrentIssue]
    ) {
        issueProvider = provider
        issueSubscription = owner.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.syncCurrentIssues()
            }
        syncCurrentIssues()
    }

    package func syncCurrentIssues() {
        issues = currentIssues
        if detailsPresented, issues.isEmpty { closeDetails() }
    }

    /// Core owns the target admission blockers for every module (including
    /// ones without a Current Issues implementation). Keep them independently
    /// of transient errors or a later successful read-only operation. This is
    /// the current answer for a decision. Views read `issues`.
    package var currentIssues: [TrainerCurrentIssue] {
        var issues = issueProvider()
        func appendCore(_ id: String, _ token: TrainerTextToken) {
            // The Core owner takes precedence over an old module projection.
            issues.removeAll { $0.id == id || $0.text == token }
            issues.append(TrainerCurrentIssue(id: id, text: token))
        }
        if let ownership = backendStatus.targetOwnershipIssue { appendCore("target-ownership", ownership) }
        if backendStatus.requiresTargetRestart {
            appendCore("target-restart", .init(key: "host.backend.admission.targetRestartRequired"))
        }
        if let uncertainty = backendStatus.unresolvedOutcome {
            appendCore("unknown-outcome", uncertainty)
        }
        if unconfirmedLaunch { appendCore("launch", Self.launchWarning) }
        let backendToken = backendStatus.errorText
        if !backendToken.key.isEmpty, backendToken != transientBackendError,
           !issues.contains(where: { $0.text == backendToken || $0.replacedKey == backendToken.key }) {
            issues.append(TrainerCurrentIssue(id: "backend", text: backendToken))
        }
        return issues
    }

    package func present(_ text: TrainerTextToken, tone: TrainerFeedbackTone) {
        guard !text.key.isEmpty else { return }
        notice = TrainerFeedbackNotice(text: text, tone: tone)
    }

    package func present(_ key: String, arguments: [String] = [], tone: TrainerFeedbackTone) {
        present(TrainerTextToken(key: key, arguments: arguments), tone: tone)
    }

    package func dismiss(_ id: UUID) {
        guard notice?.id == id else { return }
        notice = nil
    }

    package func clearNotice() {
        notice = nil
    }

    /// A recovered Worker cannot confirm whether the launcher opened the game.
    func setLaunchUnconfirmed(_ active: Bool) {
        guard unconfirmedLaunch != active else { return }
        unconfirmedLaunch = active
        if active {
            if notice?.tone != .warning { present(Self.launchWarning, tone: .warning) }
        } else if notice?.text == Self.launchWarning {
            clearNotice()
        }
        syncCurrentIssues()
    }

    package func showDetails(for noticeID: UUID? = nil) {
        guard !currentIssues.isEmpty else { return }
        if let noticeID, notice?.id != noticeID { return }
        detailsNoticeID = noticeID ?? notice?.id
        detailsPresented = true
    }

    package func closeDetails() {
        detailsPresented = false
        detailsNoticeID = nil
    }

    /// Suppress the trailing status notice/error from the current backend reply
    /// when a module already presented a more specific receipt or warning.
    package func suppressNextStatus(
        error: Bool = false,
        transientError: Bool = false,
        when shouldSuppressError: (@MainActor (TrainerBackendStatus) -> Bool)? = nil
    ) {
        suppressNextStatusNotice = true
        if error {
            suppressNextStatusError = true
            suppressStatusErrorPredicate = shouldSuppressError
            suppressTransientErrorIssue = transientError
        }
    }

    package func clearStatusSuppression() {
        suppressNextStatusNotice = false
        suppressNextStatusError = false
        suppressStatusErrorPredicate = nil
        suppressTransientErrorIssue = false
    }

    func receiveBackendStatus(previous: TrainerBackendStatus, current: TrainerBackendStatus) {
        backendStatus = current
        defer { syncCurrentIssues() }
        if current.busy {
            clearStatusSuppression()
            transientBackendError = nil
        }
        if current.errorText != previous.errorText { transientBackendError = nil }

        if !current.error.isEmpty, current.errorText != previous.errorText {
            let suppressed = suppressNextStatusError && (suppressStatusErrorPredicate?(current) ?? true)
            // A confirmed one-shot refusal was already presented by its receipt.
            // Never hide an uncertain result or a Core admission blocker.
            if suppressed && suppressTransientErrorIssue && !current.requiresTargetRestart
                && current.errorCode != "outcome_unknown" && current.errorCode != "restart_required" {
                transientBackendError = current.errorText
            }
            clearStatusSuppression()
            if !suppressed {
                present(current.errorText, tone: .warning)
            }
            return
        }

        if !current.notice.isEmpty, current.notice != previous.notice {
            let suppressed = suppressNextStatusNotice
            clearStatusSuppression()
            if !suppressed {
                if unconfirmedLaunch, current.notice == "host.backend.notice.recovered" {
                    if notice == nil { present(Self.launchWarning, tone: .warning) }
                    return
                }
                let tone: TrainerFeedbackTone = current.notice == "host.backend.notice.completed"
                    ? .success
                    : .information
                present(TrainerTextToken(key: current.notice), tone: tone)
            }
        }
    }
}
