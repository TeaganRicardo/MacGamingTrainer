import AppKit
import SwiftUI

/// Every card of a page has the same columns and height, whatever its name.
enum TrainerMetricCardSize {
    static let font = Font.caption.weight(.medium)
    static let padding: CGFloat = 12
    static let compactPadding: CGFloat = 8
    private static let top: CGFloat = 6
    private static let bottom: CGFloat = 8
    static let insets = EdgeInsets(top: top, leading: 0, bottom: bottom, trailing: 0)
    static let spacing: CGFloat = 5
    static let valuePointSize: CGFloat = 20
    /// A compact page drops a column instead of giving a reading less room
    /// than one of four cards has at the regular width.
    static let compactMinimum = (TrainerTheme.standard.contentRegularWidth - 3 * TrainerMetricGrid.spacing) / 4
        - 2 * (padding - compactPadding)
    /// A card with one value. A current and maximum pair is slightly shorter.
    @MainActor static let height: CGFloat = {
        let value = NSTextFieldCell(textCell: "0")
        value.font = TrainerTextField.metricFont(size: valuePointSize)
        return top + TrainerLockSlot.height + spacing + ceil(value.cellSize.height) + bottom
    }()
}

struct TrainerMetricCard<Content: View, Accessory: View>: View {
    @Environment(\.trainerTheme) private var theme
    @Environment(\.trainerWorkbenchCompact) private var compact
    private typealias Size = TrainerMetricCardSize

    let title: String
    let icon: TrainerSemanticIcon
    let tint: Color
    let content: Content
    let accessory: Accessory

    init(
        title: String,
        icon: TrainerSemanticIcon,
        tint: Color,
        @ViewBuilder accessory: () -> Accessory,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.icon = icon
        self.tint = tint
        self.accessory = accessory()
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Size.spacing) {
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
        .padding(Size.insets)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .trainerSurface(.panel, cornerRadius: theme.cardCornerRadius)
    }
}

extension TrainerMetricCard where Accessory == EmptyView {
    init(title: String, icon: TrainerSemanticIcon, tint: Color, @ViewBuilder content: () -> Content) {
        self.init(title: title, icon: icon, tint: tint, accessory: { EmptyView() }, content: content)
    }
}
