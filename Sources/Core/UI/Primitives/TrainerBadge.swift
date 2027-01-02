import AppKit
import SwiftUI

package struct TrainerShortcutBadge: View {
    @Environment(\.trainerTheme) private var theme
    fileprivate static let labelFont = Font.system(.caption, design: .monospaced)
    let text: String
    private let recording: Bool

    package init(text: String) {
        self.init(text: text, recording: false)
    }

    fileprivate init(text: String, recording: Bool) {
        self.text = text
        self.recording = recording
    }

    package var body: some View {
        Text(text)
            .opacity(recording ? 0 : 1)
            .overlay { if recording { Text("…").fixedSize() } }
            .font(Self.labelFont)
            .foregroundStyle(recording ? theme.accent : .secondary)
            .fixedSize()
            .padding(.horizontal, 7)
            .padding(.vertical, 6)
            .frame(minWidth: theme.shortcutBadgeMinimumWidth, alignment: .center)
            .background(recording ? theme.selectedFill : theme.subtleFill, in: RoundedRectangle(cornerRadius: theme.compactCornerRadius))
            // The whole badge, not merely its fixed-size Text, owns its
            // intrinsic width when a parent probes with a zero-width proposal.
            .fixedSize(horizontal: true, vertical: false)
    }
}

private struct TrainerShortcutBadgeLaneKey: EnvironmentKey {
    static let defaultValue: String? = nil
}

private extension EnvironmentValues {
    var trainerWidestShortcut: String? {
        get { self[TrainerShortcutBadgeLaneKey.self] }
        set { self[TrainerShortcutBadgeLaneKey.self] = newValue }
    }
}

private struct TrainerShortcutBadgeLane: ViewModifier {
    @Environment(\.fontResolutionContext) private var fontContext
    let shortcuts: [String?]

    // Pick the widest label once per group, including fallback glyphs. Let
    // SwiftUI size the badge itself so padding and wrapping match every row.
    private var widest: String? {
        let font = TrainerShortcutBadge.labelFont.resolve(in: fontContext).ctFont as NSFont
        var sample: String?, width: CGFloat = 0
        for case let text? in shortcuts where !text.isEmpty {
            let measured = (text as NSString).size(withAttributes: [.font: font]).width
            if sample == nil || measured > width {
                sample = text
                width = measured
            }
        }
        return sample
    }

    func body(content: Content) -> some View {
        content.environment(\.trainerWidestShortcut, widest)
    }
}

extension View {
    /// Size the badge columns of sibling rows from their current shortcut labels.
    package func trainerShortcutBadgeLane(_ shortcuts: [String?]) -> some View {
        modifier(TrainerShortcutBadgeLane(shortcuts: shortcuts))
    }
}

/// Core supplies one recorder per page. The badge knows only its shortcut ID.
@MainActor
struct TrainerShortcutBadgeEditing {
    let capture: TrainerShortcutCaptureController
    let canEdit: (String) -> Bool
    let begin: (String) -> Void
}

private struct TrainerShortcutBadgeEditingKey: EnvironmentKey {
    static let defaultValue: TrainerShortcutBadgeEditing? = nil
}

extension EnvironmentValues {
    var trainerShortcutBadgeEditing: TrainerShortcutBadgeEditing? {
        get { self[TrainerShortcutBadgeEditingKey.self] }
        set { self[TrainerShortcutBadgeEditingKey.self] = newValue }
    }
}

/// The settings sheet and Workbench use one capture interaction, with their
/// own native button style and label layout.
struct TrainerShortcutCaptureButton<Label: View>: View {
    let capture: TrainerShortcutCaptureController
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @State private var recording = false
    let id: String
    let chord: String
    let identifier: String
    let begin: () -> Void
    let label: (Bool) -> Label

    init(capture: TrainerShortcutCaptureController, id: String, chord: String, identifier: String,
         begin: @escaping () -> Void, @ViewBuilder label: @escaping (Bool) -> Label) {
        self.capture = capture
        self.id = id
        self.chord = chord
        self.identifier = identifier
        self.begin = begin
        self.label = label
    }

    var body: some View {
        Button(action: begin) { label(recording) }
            .help(localization.localized(recording ? "host.hotkeys.pressNew" : "host.hotkeys.help"))
            .accessibilityLabel(recording ? localization.localized("host.hotkeys.pressNew") : chord)
            .accessibilityIdentifier(identifier)
            // Only the previous and current target react. A capture or its
            // feedback must not invalidate every badge in the workbench.
            .onReceive(capture.recording(for: id)) { active in
                if recording != active { recording = active }
            }
            .onDisappear { if capture.capturingActionID == id { capture.cancel() } }
    }
}

/// Shared shortcut badge slot. Rows with a shortcut keep a stable minimum
/// badge width. An unbound shortcut only reserves space when its panel has
/// another visible badge to align with.
package struct TrainerShortcutBadgeSlot: View {
    @Environment(\.trainerWidestShortcut) private var widest
    @Environment(\.trainerShortcutBadgeEditing) private var editing
    let text: String?
    let actionID: String?

    package init(text: String?, actionID: String? = nil) {
        self.text = text
        self.actionID = actionID
    }

    package var body: some View {
        Group {
            if let widest, widest != text {
                ZStack(alignment: .leading) {
                    TrainerShortcutBadge(text: widest).hidden()
                    badge
                }
            } else {
                badge
            }
        }
        .layoutValue(key: TrainerShortcutLane.self, value: true)
    }

    @ViewBuilder
    private var badge: some View {
        if let text, !text.isEmpty {
            if let actionID, let editing, editing.canEdit(actionID) {
                TrainerShortcutCaptureButton(capture: editing.capture, id: actionID, chord: text,
                                             identifier: "trainer.shortcut.badge." + actionID,
                                             begin: { editing.begin(actionID) }) { recording in
                    // The existing chord measures the badge in either state.
                    TrainerShortcutBadge(text: text, recording: recording).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .fixedSize(horizontal: true, vertical: false)
            } else {
                TrainerShortcutBadge(text: text)
            }
        }
    }
}
