import SwiftUI

/// Single shared switch implementation used by every trainer game surface.
/// It uses the native macOS switch: regular control size, purple accent and
/// system thumb animation. Feature rows may supply
/// their neutral presentation tint so the switch and its corresponding
/// indicator communicate the same phase.
package struct TrainerToggleControl: View {
    @Environment(\.trainerTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let title: String
    let isOn: Bool
    let enabled: Bool
    let helpText: String
    let tint: Color?
    private let onChange: (Bool) -> Void

    package init(
        title: String,
        isOn: Bool,
        enabled: Bool = true,
        helpText: String = "",
        tint: Color? = nil,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.isOn = isOn
        self.enabled = enabled
        self.helpText = helpText
        self.tint = tint
        self.onChange = { _ in action() }
    }

    package init(
        title: String,
        isOn: Bool,
        enabled: Bool = true,
        helpText: String = "",
        tint: Color? = nil,
        onChange: @escaping (Bool) -> Void
    ) {
        self.title = title
        self.isOn = isOn
        self.enabled = enabled
        self.helpText = helpText
        self.tint = tint
        self.onChange = onChange
    }

    package var body: some View {
        Toggle(title, isOn: Binding(get: { isOn }, set: onChange))
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.regular)
            .tint(tint ?? theme.accent)
            .disabled(!enabled)
            .help(helpText)
            .fixedSize()
            .transaction { transaction in
                TrainerMotion.nativeControlTransaction(&transaction, reduceMotion: reduceMotion)
            }
    }
}

/// Shared checkbox implementation for game-specific option panels. Keeping the
/// checkbox here prevents game modules from owning another Toggle rendering
/// path while preserving the native checkbox appearance.
package struct TrainerCheckboxControl: View {
    @Environment(\.trainerTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let title: String
    let isOn: Bool
    let enabled: Bool
    let tint: Color?
    private let onChange: (Bool) -> Void

    package init(title: String, isOn: Bool, enabled: Bool = true, tint: Color? = nil, onChange: @escaping (Bool) -> Void) {
        self.title = title
        self.isOn = isOn
        self.tint = tint
        self.enabled = enabled
        self.onChange = onChange
    }

    package var body: some View {
        Toggle(title, isOn: Binding(get: { isOn }, set: onChange))
            .toggleStyle(.checkbox)
            .tint(tint ?? theme.accent)
            .disabled(!enabled)
            .transaction { transaction in
                TrainerMotion.nativeControlTransaction(&transaction, reduceMotion: reduceMotion)
            }
    }
}

private enum TrainerLockAwaitingEffectKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// A requested Values lock has not been confirmed by a matching observation.
    /// Changes only the glyph tint, never its action, selection or availability.
    package var trainerLockAwaitingEffect: Bool {
        get { self[TrainerLockAwaitingEffectKey.self] }
        set { self[TrainerLockAwaitingEffectKey.self] = newValue }
    }
}

struct TrainerLockButton: View {
    @Environment(\.trainerLockAwaitingEffect) private var awaitingEffect
    @Environment(\.trainerTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @EnvironmentObject private var localization: TrainerLocalizationStore
    let title: String
    let locked: Bool
    let enabled: Bool
    let action: () -> Void

    var body: some View {
        let label = localization.localized(locked ? "host.unlockValue" : "host.lockValue", arguments: [title])
        TrainerActionButton(title: label, enabled: enabled, action: action) {
            Image(systemName: locked ? "lock.fill" : "lock.open")
                .font(.caption.weight(.semibold))
                .foregroundStyle(awaitingEffect ? theme.warning : (locked ? theme.accent : Color.secondary))
                .frame(width: 26, height: 24)
                .contentShape(Rectangle())
                .contentTransition(.opacity)
                .animation(TrainerMotion.animation(.selection, reduceMotion: reduceMotion), value: locked)
        }
        .buttonStyle(.plain)
        .controlSize(.mini)
        .frame(width: 26, height: 24)
        .transaction { transaction in
            TrainerMotion.nativeControlTransaction(&transaction, reduceMotion: reduceMotion)
        }
        .accessibilityLabel(label)
        .help(label)
    }
}

/// Reserves `TrainerLockButton`'s footprint so unlocked sibling controls match height and alignment.
package struct TrainerLockSlot: View {
    package init() {}

    package var body: some View {
        Color.clear
            .frame(width: 26, height: 24)
            .accessibilityHidden(true)
    }
}
