import AppKit
import SwiftUI

/// Every card of a page has the same columns and height, whatever its name.
enum TrainerMetricCardSize {
    static let font = Font.caption.weight(.medium)
    static let padding: CGFloat = 12
    static let compactPadding: CGFloat = 8
    /// A narrower page drops a column instead of giving a reading less room
    /// than one has in a full row at the regular width.
    static let minimumWidth = (TrainerTheme.standard.contentRegularWidth + TrainerMetricGrid.spacing) / CGFloat(TrainerMetricGrid.columns)
        - TrainerMetricGrid.spacing - 2 * (padding - compactPadding)
}

struct TrainerMetricCard<Content: View, Accessory: View>: View {
    @Environment(\.trainerTheme) private var theme
    @Environment(\.trainerWorkbenchCompact) private var compact
    private typealias Size = TrainerMetricCardSize

    let title: String
    let icon: TrainerSemanticIcon
    let tint: Color
    let labelHelp: String
    let content: Content
    let accessory: Accessory

    init(
        title: String,
        icon: TrainerSemanticIcon,
        tint: Color,
        labelHelp: String? = nil,
        @ViewBuilder accessory: () -> Accessory,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.icon = icon
        self.tint = tint
        self.labelHelp = labelHelp ?? title
        self.accessory = accessory()
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 0) {
                HStack(spacing: 6) {
                    TrainerGlyph(icon, size: .metric)
                        .foregroundStyle(tint)
                    // A second line borrows the padding around the header. The
                    // card keeps its height, and its help has the full name.
                    Text(title)
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                        .truncationMode(.tail)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(height: TrainerLockSlot.height)
                        .help(labelHelp)
                }
                .font(Size.font)
                Spacer(minLength: 4)
                accessory
            }
            content
                .frame(maxWidth: .infinity, alignment: .center)
        }
        // Let the header/value pair determine the card height.  A previous
        // minHeight centered the padded stack inside extra vertical space,
        // which showed up as a conspicuous empty strip above the title row.
        .padding(.horizontal, compact ? Size.compactPadding : Size.padding)
        .padding(.top, 6)
        .padding(.bottom, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .trainerSurface(.panel, cornerRadius: theme.cardCornerRadius)
    }
}

extension TrainerMetricCard where Accessory == EmptyView {
    init(title: String, icon: TrainerSemanticIcon, tint: Color, @ViewBuilder content: () -> Content) {
        self.init(title: title, icon: icon, tint: tint, accessory: { EmptyView() }, content: content)
    }
}
