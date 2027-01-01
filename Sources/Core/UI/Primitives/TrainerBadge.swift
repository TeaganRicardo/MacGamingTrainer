import AppKit
import SwiftUI

package struct TrainerShortcutBadge: View {
    @Environment(\.trainerTheme) private var theme
    fileprivate static let labelFont = Font.system(.caption, design: .monospaced)
    let text: String

    package init(text: String) {
        self.text = text
    }

    package var body: some View {
        Text(text)
            .font(Self.labelFont)
            .foregroundStyle(.secondary)
            .fixedSize()
            .padding(.horizontal, 7)
            .padding(.vertical, 6)
            .frame(minWidth: theme.shortcutBadgeMinimumWidth, alignment: .center)
            .background(theme.subtleFill, in: RoundedRectangle(cornerRadius: theme.compactCornerRadius))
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

/// Shared shortcut badge slot. Rows with a shortcut keep a stable minimum
/// badge width. An unbound shortcut only reserves space when its panel has
/// another visible badge to align with.
package struct TrainerShortcutBadgeSlot: View {
    @Environment(\.trainerWidestShortcut) private var widest
    let text: String?

    package init(text: String?) {
        self.text = text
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
        if let text, !text.isEmpty { TrainerShortcutBadge(text: text) }
    }
}
