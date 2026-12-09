import SwiftUI

package enum TrainerMetricTint {
    case vitality, energy, currency, protection
    case impact, precision, tempo, reach, area, duration, mobility
    case economy, recovery, capacity, evasion, resistance, chance, charge, stability
}

package struct TrainerTheme {
    /// Inline label/control and field/unit groups share the same rhythm in every game.
    package static let inlinePairSpacing: CGFloat = 6
    package static let inlineGroupSpacing: CGFloat = 12

    let background: Color
    package let accent: Color
    let panel: Color
    let panelRaised: Color
    let sidebarBackground: Color
    let selectedFill: Color
    let deferred: Color
    package let warning: Color
    package let success: Color
    let mutedFill: Color
    let subtleFill: Color
    let separator: Color
    let info: Color
    package let inactive: Color
    package let panelCornerRadius: CGFloat
    let cardCornerRadius: CGFloat
    let controlCornerRadius: CGFloat
    package let controlPadding: CGFloat
    package let compactControlSpacing: CGFloat
    package let compactCornerRadius: CGFloat
    let contentMinWidth: CGFloat
    let contentMinHeight: CGFloat
    let pagePadding: CGFloat
    package let pageSpacing: CGFloat
    package let sectionSpacing: CGFloat
    let panelPadding: CGFloat
    package let rowHorizontalPadding: CGFloat
    let rowMinimumHeight: CGFloat
    package let inlineRowVerticalPadding: CGFloat
    let shortcutCaptureWidth: CGFloat
    let connectionActionWidth: CGFloat
    package let compactActionWidth: CGFloat
    package let shortcutBadgeMinimumWidth: CGFloat
    package let pickerCompactWidth: CGFloat
    let pickerStandardWidth: CGFloat
    let pickerWideWidth: CGFloat
    package let pickerActionMaxWidth: CGFloat
    let pickerActionLabelWidth: CGFloat
    let sheetPadding: CGFloat
    let sheetSpacing: CGFloat
    let emptyStatePadding: CGFloat
    let sidebarWidth: CGFloat
    let sidebarPadding: CGFloat
    let sidebarCardPadding: CGFloat
    let sidebarTrailingColumnWidth: CGFloat = 24
    let rowContentSpacing: CGFloat
    let rowIconSpacing: CGFloat
    let rowIconSize: CGFloat
    let rowGlyphSize: CGFloat
    let rowGlyphActiveOpacity: Double
    let rowGlyphIdleOpacity: Double
    let listCardPadding: CGFloat
    let noticePadding: CGFloat
    let noticeFillOpacity: Double
    package let compactFieldWidth: CGFloat
    package let inlineFieldWidth: CGFloat
    package let occurrenceFieldWidth: CGFloat
    package let resourceFieldWidth: CGFloat
    package let panelSearchWidth: CGFloat
    let disabledOpacity: Double
    let unavailableOpacity: Double
    let selectionHighlightOpacity: Double
    let popoverDetailsWidth: CGFloat
    let toastMaxWidth: CGFloat

    package static let standard = TrainerTheme(
        // Opaque graphite surfaces keep the accepted dark identity predictable
        // under every window backdrop. Accent is reserved for actions/state.
        background: Color(red: 0.075, green: 0.078, blue: 0.090),
        accent: Color(red: 0.64, green: 0.51, blue: 1.0),
        panel: Color(red: 0.120, green: 0.124, blue: 0.140),
        panelRaised: Color(red: 0.158, green: 0.163, blue: 0.183),
        sidebarBackground: Color(red: 0.092, green: 0.096, blue: 0.110),
        selectedFill: Color(red: 0.190, green: 0.184, blue: 0.238),
        deferred: .orange,
        warning: .orange,
        success: .green,
        mutedFill: Color.white.opacity(0.13),
        subtleFill: Color.white.opacity(0.04),
        separator: Color.white.opacity(0.09),
        info: .cyan,
        inactive: .gray,
        panelCornerRadius: 12,
        cardCornerRadius: 10,
        controlCornerRadius: 8,
        controlPadding: 10,
        compactControlSpacing: 8,
        compactCornerRadius: 6,
        contentMinWidth: 760,
        contentMinHeight: 740,
        pagePadding: 28,
        pageSpacing: 22,
        sectionSpacing: 12,
        panelPadding: 20,
        rowHorizontalPadding: 22,
        rowMinimumHeight: 64,
        inlineRowVerticalPadding: 10,
        shortcutCaptureWidth: 180,
        connectionActionWidth: 160,
        compactActionWidth: 88,
        shortcutBadgeMinimumWidth: 52,
        pickerCompactWidth: 152,
        pickerStandardWidth: 216,
        pickerWideWidth: 288,
        pickerActionMaxWidth: 420,
        pickerActionLabelWidth: 200,
        sheetPadding: 28,
        sheetSpacing: 16,
        emptyStatePadding: 24,
        sidebarWidth: 260,
        sidebarPadding: 18,
        sidebarCardPadding: 14,
        rowContentSpacing: 16,
        rowIconSpacing: 14,
        rowIconSize: 40,
        rowGlyphSize: 20,
        rowGlyphActiveOpacity: 0.12,
        rowGlyphIdleOpacity: 0.045,
        listCardPadding: 12,
        noticePadding: 12,
        noticeFillOpacity: 0.08,
        compactFieldWidth: 58,
        inlineFieldWidth: 64,
        occurrenceFieldWidth: 82,
        resourceFieldWidth: 100,
        panelSearchWidth: 260,
        disabledOpacity: 0.45,
        unavailableOpacity: 0.65,
        selectionHighlightOpacity: 0.14,
        popoverDetailsWidth: 360,
        toastMaxWidth: 560
    )

    /// Metric glyph tints for graphite panels. Labels and values retain their
    /// ordinary foreground colors, and locks keep the shared control colors.
    package func metricTint(_ role: TrainerMetricTint) -> Color {
        switch role {
        case .vitality: .pink
        case .energy: .cyan
        case .currency: .yellow
        case .protection: warning
        case .impact: Color(red: 1.00, green: 0.57, blue: 0.52)
        case .precision: Color(red: 1.00, green: 0.78, blue: 0.42)
        case .tempo: Color(red: 0.56, green: 0.80, blue: 1.00)
        case .reach: Color(red: 0.56, green: 0.67, blue: 1.00)
        case .area: Color(red: 0.47, green: 0.84, blue: 0.85)
        case .duration: Color(red: 1.00, green: 0.69, blue: 0.44)
        case .mobility: Color(red: 0.49, green: 0.85, blue: 0.70)
        case .economy: Color(red: 0.66, green: 0.84, blue: 0.57)
        case .recovery: Color(red: 0.51, green: 0.81, blue: 0.87)
        case .capacity: Color(red: 0.90, green: 0.67, blue: 0.89)
        case .evasion: Color(red: 0.66, green: 0.83, blue: 0.96)
        case .resistance: Color(red: 0.95, green: 0.65, blue: 0.73)
        case .chance: Color(red: 0.73, green: 0.88, blue: 0.52)
        case .charge: Color(red: 0.79, green: 0.68, blue: 1.00)
        case .stability: Color(red: 0.88, green: 0.72, blue: 0.54)
        }
    }

    func boundaryColor(for contrast: ColorSchemeContrast) -> Color {
        contrast == .increased ? Color.primary.opacity(0.42) : separator
    }

    func selectionMarkerWidth(for contrast: ColorSchemeContrast) -> CGFloat {
        contrast == .increased ? 3 : 2
    }
}

package enum TrainerPickerWidthRole {
    case compactValue
    case rowValue
    case rowAction
    case layoutAllocated
    case form
    case expanding
}

private struct TrainerNativeFlexiblePickerSizing: ViewModifier {
    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            // macOS 26+ Pickers default to intrinsic button width. This
            // opt-in makes the native bezel fill the measured row column.
            content.buttonSizing(.flexible)
        } else {
            content
        }
    }
}

private struct TrainerPickerWidthModifier: ViewModifier {
    @Environment(\.trainerTheme) private var theme
    let role: TrainerPickerWidthRole

    @ViewBuilder
    func body(content: Content) -> some View {
        let flexible = content.modifier(TrainerNativeFlexiblePickerSizing())
        Group {
            switch role {
            case .compactValue:
                flexible.frame(width: theme.pickerCompactWidth)
            case .rowValue:
                flexible.frame(width: theme.pickerStandardWidth)
            case .rowAction:
                // Our custom row Layout proposes the exact remaining width.
                // macOS 26+ requires flexible native button sizing so the
                // popup bezel also fills that proposed width.
                flexible.frame(minWidth: theme.pickerStandardWidth, maxWidth: .infinity)
            case .layoutAllocated:
                // The parent Layout owns the picker minimum and proposed width.
                flexible
            case .form:
                flexible.frame(
                    minWidth: theme.pickerStandardWidth,
                    idealWidth: theme.pickerWideWidth,
                    maxWidth: theme.pickerWideWidth
                )
            case .expanding:
                flexible.frame(minWidth: theme.pickerStandardWidth, maxWidth: .infinity)
            }
        }
        .transaction { transaction in
            // The selected value is direct input. An ancestor's disclosure or
            // navigation animation must not interpolate the native popup.
            transaction.animation = nil
            transaction.disablesAnimations = true
        }
    }
}

// Inline feature rows share a compact action column. Standalone/sheet
// actions retain their native content width unless the caller specifies one.
private struct TrainerActionWidthKey: EnvironmentKey {
    static let defaultValue: CGFloat? = nil
}

extension EnvironmentValues {
    var trainerActionWidth: CGFloat? {
        get { self[TrainerActionWidthKey.self] }
        set { self[TrainerActionWidthKey.self] = newValue }
    }
}

private struct TrainerThemeKey: EnvironmentKey {
    static let defaultValue = TrainerTheme.standard
}

private struct TrainerUnifiedTopBarKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    package var trainerTheme: TrainerTheme {
        get { self[TrainerThemeKey.self] }
        set { self[TrainerThemeKey.self] = newValue }
    }

    package var trainerUnifiedTopBar: Bool {
        get { self[TrainerUnifiedTopBarKey.self] }
        set { self[TrainerUnifiedTopBarKey.self] = newValue }
    }
}

extension View {
    package func trainerTheme(_ theme: TrainerTheme) -> some View {
        environment(\.trainerTheme, theme)
    }

    func trainerPickerWidth(_ role: TrainerPickerWidthRole = .rowValue) -> some View {
        modifier(TrainerPickerWidthModifier(role: role))
    }

    package func trainerPanel(padding: CGFloat? = nil, cornerRadius: CGFloat? = nil) -> some View {
        modifier(TrainerPanelModifier(padding: padding, cornerRadius: cornerRadius))
    }

    package func trainerSurface(_ role: TrainerSurfaceRole, cornerRadius: CGFloat? = nil) -> some View {
        modifier(TrainerSurfaceModifier(role: role, cornerRadius: cornerRadius))
    }
}

package enum TrainerSurfaceRole {
    case canvas
    case sidebar
    case panel
    case raised
    case subtle
    case selected
    case clear
}

private struct TrainerSurfaceModifier: ViewModifier {
    @Environment(\.trainerTheme) private var theme
    @Environment(\.colorSchemeContrast) private var contrast
    let role: TrainerSurfaceRole
    let cornerRadius: CGFloat?

    private var fill: Color {
        switch role {
        case .canvas: return theme.background
        case .sidebar: return theme.sidebarBackground
        case .panel: return theme.panel
        case .raised: return theme.panelRaised
        case .subtle: return theme.subtleFill
        case .selected: return theme.selectedFill
        case .clear: return .clear
        }
    }

    private var boundary: Color {
        switch role {
        case .panel, .raised, .selected:
            return theme.boundaryColor(for: contrast)
        default:
            return .clear
        }
    }

    @ViewBuilder
    func body(content: Content) -> some View {
        if let cornerRadius {
            content
                .background(fill, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .strokeBorder(boundary, lineWidth: 1)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
        } else if role == .canvas || role == .sidebar {
            content.background(fill.ignoresSafeArea())
        } else {
            content.background(fill)
        }
    }
}

private struct TrainerPanelModifier: ViewModifier {
    @Environment(\.trainerTheme) private var theme
    let padding: CGFloat?
    let cornerRadius: CGFloat?

    @ViewBuilder
    private func padded(_ content: Content) -> some View {
        if let padding {
            content.padding(padding)
        } else {
            content
                .padding(.horizontal, theme.rowHorizontalPadding)
                .padding(.vertical, theme.panelPadding)
        }
    }

    func body(content: Content) -> some View {
        padded(content)
            .trainerSurface(.panel, cornerRadius: cornerRadius ?? theme.panelCornerRadius)
    }
}
