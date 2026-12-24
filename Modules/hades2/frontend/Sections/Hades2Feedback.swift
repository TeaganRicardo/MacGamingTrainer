import Foundation
import Observation
import TrainerCore

@MainActor
@Observable
final class Hades2Feedback {
    // Hades-owned notice/error are language-neutral tokens. Core-owned failures
    // still arrive as backendStatus strings, which the Host resolves; anything
    // Hades produces itself is a token so it can be re-resolved live.
    var noticeToken: TrainerTextToken? {
        didSet { if let noticeToken { center.present(noticeToken, tone: .success) } }
    }
    @ObservationIgnored var transientFailureReceiptID: String?
    var errorToken: TrainerTextToken? {
        didSet {
            if let errorToken {
                center.present(errorToken, tone: .warning)
            } else {
                transientFailureReceiptID = nil
            }
        }
    }
    @ObservationIgnored var receiptPresentedDuringReply = false
    @ObservationIgnored private var presentedDataMigrationWarning = false
    var receivedActionResultText: TrainerTextToken?
    fileprivate var localError: String?
    fileprivate var localNotice: String?
    @ObservationIgnored var presentedActionReceipt: Hades2ActionReceipt?

    private let center: TrainerFeedbackCenter

    init(center: TrainerFeedbackCenter) {
        self.center = center
    }

    var noticeText: TrainerTextToken { noticeToken ?? TrainerTextToken(key: "") }
    var errorText: TrainerTextToken { errorToken ?? TrainerTextToken(key: "") }

    func presentMigrationWarning(_ nextWarning: String) {
        if !presentedDataMigrationWarning,
           nextWarning.split(separator: "\n").contains("hades2.warning.dataMigrationFailed") {
            presentedDataMigrationWarning = true
            center.suppressNextStatus()
            center.present(TrainerTextToken(key: "hades2.warning.dataMigrationFailed"), tone: .warning)
        }
    }

    func observe(_ status: TrainerBackendStatus) {
        localError = nil
        localNotice = nil
        if status.busy { receiptPresentedDuringReply = false }
        let hasReceiptFeedback = receiptPresentedDuringReply
        if !status.busy { receiptPresentedDuringReply = false }
        let resultWithFollowupError = status.error == "hades2.error.commandResultConnectionLost"
            || status.error == "hades2.error.actionObservationFailed"
        if resultWithFollowupError {
            if hasReceiptFeedback {
                // Keep the separately acknowledged action outcome in the details.
                receivedActionResultText = noticeText.key.isEmpty ? errorText : noticeText
            }
        } else {
            receivedActionResultText = nil
        }
    }
}

extension Hades2TrainerModel {
    /// Host-owned feedback and diagnostics state forwarded from `TrainerModuleServices`.
    var feedbackCenter: TrainerFeedbackCenter { services.feedback }
    var diagnosticsService: TrainerDiagnosticsService { services.diagnostics }
    var feedbackNotice: TrainerFeedbackNotice? { services.feedback.notice }
    var feedbackDetailsPresented: Bool { services.feedback.detailsPresented }
    var feedbackDetailsNoticeID: UUID? { services.feedback.detailsNoticeID }
    var currentIssues: [TrainerCurrentIssue] { services.feedback.currentIssues }

    var localErrorToken: TrainerTextToken? {
        guard let localError = notices.localError, !localError.isEmpty else { return nil }
        return TrainerTextToken(key: localError)
    }

    /// Host-keyed messages from local actions share the existing banner.
    var error: String {
        get { notices.localError ?? backendStatus.error }
        set {
            // A Core-owned error is newer than anything the model has presented,
            // so a stale Hades-owned token must not keep winning the banner.
            if !newValue.isEmpty {
                notices.errorToken = nil
                if newValue != error {
                    presentFeedback(TrainerTextToken(key: newValue), tone: .warning)
                }
            }
            notices.localError = newValue
        }
    }

    var notice: String {
        get { notices.localNotice ?? backendStatus.notice }
        set {
            if !newValue.isEmpty {
                notices.noticeToken = nil
                if newValue != notice {
                    presentFeedback(TrainerTextToken(key: newValue), tone: .success)
                }
            }
            notices.localNotice = newValue
        }
    }

    var backendErrorText: TrainerTextToken {
        notices.localError.map { TrainerTextToken(key: $0) } ?? backendStatus.errorText
    }
    /// Latest user-facing notice, resolved by the module's presentation layer.
    var noticeText: TrainerTextToken { notices.noticeText }
    /// Latest user-facing error, resolved by the module's presentation layer.
    var errorText: TrainerTextToken { notices.errorText }
    func presentActionReceipt(_ receipt: Hades2ActionReceipt) {
        guard receipt != notices.presentedActionReceipt else { return }
        notices.presentedActionReceipt = receipt

        guard let command = Hades2Command(rawValue: receipt.command) else { return }
        // The receipt title stays a token so the notice/error text below is
        // resolved once, by the Host, against the live language.
        let title: TrainerTextToken
        switch command {
        case .openSellTraits: title = presentation("hades2.spawn.purgingPool")
        case .openSpecialChoice: title = presentation("hades2.spawn.rewardChoice")
        case .generateGathering: title = presentation("hades2.receipt.gatheringAction")
        case .generateChaosGate: title = presentation("hades2.shortcut.generateChaosGate")
        case .generateChamberFacility: title = presentation("hades2.facility.title")
        case .matureGarden: title = presentation("hades2.garden.title")
        case .setTraitLevel: title = presentation("hades2.receipt.traitLevelAction")
        case .setTraitRarity: title = presentation("hades2.receipt.traitRarityAction")
        case .setTraitRemainingUses: title = presentation("hades2.receipt.traitDurationAction")
        case .expireTrait: title = presentation("hades2.receipt.traitExpiryAction")
        case .removeTrait: title = presentation("hades2.receipt.traitRemoveAction")
        case .advanceTraitLifecycle: title = presentation("hades2.receipt.traitLifecycleAction")
        default: return
        }

        // The session may next publish a generic success/error envelope for the
        // same reply. This specific receipt owns the feedback meaning once.
        notices.receiptPresentedDuringReply = true
        services.feedback.suppressNextStatus(error: true, transientError: receipt.outcome == .failed) { status in
            status.error != "hades2.error.commandResultConnectionLost"
                && status.error != "hades2.error.actionObservationFailed"
        }

        switch receipt.outcome {
        case .accepted:
            notices.noticeToken = presentation("hades2.receipt.accepted", arguments: [title.key])
        case .opened:
            notices.noticeToken = presentation("hades2.receipt.opened", arguments: [title.key])
        case .failed:
            notices.transientFailureReceiptID = receipt.requestID
            notices.noticeToken = nil
            if command == .generateGathering, let error = receipt.error, error.hasPrefix("hades2.gathering.unavailable.") {
                notices.errorToken = presentation(error)
            } else { notices.errorToken = presentation("hades2.receipt.failed", arguments: [title.key]) }
            if command == .generateChaosGate, let error = receipt.error, error.hasPrefix("hades2.chaosGate.unavailable.") {
                notices.errorToken = presentation(error)
            }
            if command == .generateChamberFacility, let error = receipt.error, error.hasPrefix("hades2.facility.unavailable.") {
                notices.errorToken = presentation(error)
            }
        case .outcomeUnknown:
            notices.transientFailureReceiptID = nil
            notices.noticeToken = nil
            notices.errorToken = presentation("hades2.receipt.outcomeUnknown", arguments: [title.key])
        case .completed:
            notices.noticeToken = presentation("hades2.receipt.completed", arguments: [title.key])
        }
    }

    func presentFeedback(_ text: TrainerTextToken, tone: TrainerFeedbackTone) {
        services.feedback.present(text, tone: tone)
    }

    /// Consume only the transient presentation event. Errors, receipts and
    /// recovery instructions retain their existing model/session ownership.
    func dismissFeedback(_ id: UUID) {
        services.feedback.dismiss(id)
    }

    func showFeedbackDetails(for noticeID: UUID? = nil) {
        services.feedback.showDetails(for: noticeID)
    }

    func closeFeedbackDetails() {
        services.feedback.closeDetails()
    }
}
