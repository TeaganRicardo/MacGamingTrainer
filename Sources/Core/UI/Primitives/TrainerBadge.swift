import SwiftUI

package struct TrainerShortcutBadge: View {
    @Environment(\.trainerTheme) private var theme
    let text: String

    package init(text: String) {
        self.text = text
    }

    package var body: some View {
        Text(text)
            .font(.system(.caption, design: .monospaced))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 7)
            .padding(.vertical, 6)
            .frame(minWidth: theme.shortcutBadgeMinimumWidth, alignment: .center)
            .background(theme.subtleFill, in: RoundedRectangle(cornerRadius: theme.compactCornerRadius))
    }
}

private struct TrainerShortcutBadgeLaneKey: EnvironmentKey {
    static let defaultValue: [String?] = []
}

private extension EnvironmentValues {
    var trainerSiblingShortcuts: [String?] {
        get { self[TrainerShortcutBadgeLaneKey.self] }
        set { self[TrainerShortcutBadgeLaneKey.self] = newValue }
    }
}

extension View {
    /// Size the badge columns of sibling rows from their current shortcut labels.
    package func trainerShortcutBadgeLane(_ shortcuts: [String?]) -> some View {
        environment(\.trainerSiblingShortcuts, shortcuts)
    }
}

/// Shared shortcut badge slot. Rows with a shortcut keep a stable minimum
/// badge width. An unbound shortcut only reserves space when its panel has
/// another visible badge to align with.
package struct TrainerShortcutBadgeSlot: View {
    @Environment(\.trainerSiblingShortcuts) private var siblingShortcuts
    let text: String?

    package init(text: String?) {
        self.text = text
    }

    @ViewBuilder
    private func badge(_ text: String?) -> some View {
        if let text, !text.isEmpty {
            TrainerShortcutBadge(text: text)
        }
    }

    package var body: some View {
        if siblingShortcuts.contains(where: { $0?.isEmpty == false }) {
            ZStack(alignment: .leading) {
                ForEach(siblingShortcuts.indices, id: \.self) { index in
                    badge(siblingShortcuts[index])
                        .hidden()
                        .accessibilityHidden(true)
                }
                badge(text)
            }
        } else {
            badge(text)
        }
    }
}
