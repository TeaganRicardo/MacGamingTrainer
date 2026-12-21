import AppKit
import SwiftUI
@testable import TrainerCore

@MainActor
private struct SpeedFeedbackFixtureView: View {
    @ObservedObject var feedback: TrainerFeedbackCenter

    var body: some View {
        TrainerOperationFeedback(notice: feedback.notice, hasCurrentIssues: false, detailsNoticeID: nil,
                                 onDismiss: { feedback.dismiss($0) }, onShowDetails: { _ in })
    }
}

@MainActor
final class SpeedFeedbackFixture {
    let window: NSWindow
    let host: NSView

    init(_ feedback: TrainerFeedbackCenter, localization: TrainerLocalizationStore) {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 110),
                          styleMask: [.titled], backing: .buffered, defer: false)
        host = NSHostingView(rootView: SpeedFeedbackFixtureView(feedback: feedback)
            .environmentObject(localization).trainerTheme(.standard))
        window.isReleasedWhenClosed = false
        window.contentView = host
    }

    func contains(_ text: String) -> Bool {
        host.layoutSubtreeIfNeeded()
        return nativeAccessibilityControls(host).contains { $0.text == text || $0.valueText == text }
    }
}
