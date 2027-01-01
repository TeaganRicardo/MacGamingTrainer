import AppKit
import SwiftUI

/// Header width is independent of the current number, draft and lock state.
/// The metric grid can therefore reflow at a narrower width without moving
/// the rows on every Worker observation.
struct TrainerMetricHeaderWidth: LayoutValueKey {
    static let defaultValue: CGFloat = 0
    static let font = Font.caption.weight(.medium)
    static let minimumScale: CGFloat = 0.82
    static let padding: CGFloat = 12
    static let compactPadding: CGFloat = 8
    /// What one of four cards holds at the regular width. A compact page
    /// drops a column instead of giving a reading less room.
    static let compactContent = (TrainerTheme.standard.contentRegularWidth - 3 * TrainerMetricGrid.spacing) / 4 - 2 * padding
    static let iconSpacing: CGFloat = 6
    // A flexible spacer has a gap on both sides. Keep the combined
    // minimum at 12 points so ordinary long captions still fit four cards.
    static let accessorySpacing: CGFloat = 4
    static let spacer: CGFloat = 4

    @MainActor final class Measurement {
        private var last: (titles: [String], context: Font.Context, compact: Bool, width: CGFloat)?

        /// A compact page never reduces a caption. Its grid drops a column.
        func minimum(_ titles: [String], in context: Font.Context, compact: Bool) -> CGFloat {
            if let last, last.titles == titles, last.context == context, last.compact == compact { return last.width }
            let resolved = font.resolve(in: context).ctFont as NSFont
            func width(_ font: NSFont) -> CGFloat {
                titles.reduce(0) { max($0, ($1 as NSString).size(withAttributes: [.font: font]).width) }
            }
            // A smaller optical size can have slightly wider glyphs than a
            // proportional reduction of the full caption.
            let proportional = width(resolved) * minimumScale
            let reduced = NSFont(descriptor: resolved.fontDescriptor, size: resolved.pointSize * minimumScale)
            let text = compact ? width(resolved) : max(proportional, reduced.map(width) ?? proportional)
            let fixed = CGFloat(TrainerGlyph.Size.metric.rawValue) + iconSpacing
                + spacer + 2 * accessorySpacing + TrainerLockSlot.width
            let minimum = compact ? ceil(max(fixed + text, compactContent)) + 2 * compactPadding
                : ceil(2 * padding + fixed + text)
            last = (titles, context, compact, minimum)
            return minimum
        }
    }
}

struct TrainerMetricCard<Content: View, Accessory: View>: View {
    @Environment(\.trainerTheme) private var theme
    @Environment(\.fontResolutionContext) private var fontContext
    @Environment(\.trainerWorkbenchCompact) private var compact
    private typealias Header = TrainerMetricHeaderWidth
    @State private var measurement = Header.Measurement()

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
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: Header.accessorySpacing) {
                HStack(spacing: Header.iconSpacing) {
                    TrainerGlyph(icon, size: .metric)
                        .foregroundStyle(tint)
                    Text(title)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .allowsTightening(true)
                        .minimumScaleFactor(compact ? 1 : Header.minimumScale)
                        .truncationMode(.tail)
                }
                .font(Header.font)
                .help(title)
                Spacer(minLength: Header.spacer)
                accessory
            }
            content
                .frame(maxWidth: .infinity, alignment: .center)
        }
        // Let the header/value pair determine the card height.  A previous
        // minHeight centered the padded stack inside extra vertical space,
        // which showed up as a conspicuous empty strip above the title row.
        .padding(.horizontal, compact ? Header.compactPadding : Header.padding)
        .padding(.top, 6)
        .padding(.bottom, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .trainerSurface(.panel, cornerRadius: theme.cardCornerRadius)
        .layoutValue(key: Header.self, value: measurement.minimum([title], in: fontContext, compact: compact))
    }
}

extension TrainerMetricCard where Accessory == EmptyView {
    init(title: String, icon: TrainerSemanticIcon, tint: Color, @ViewBuilder content: () -> Content) {
        self.init(title: title, icon: icon, tint: tint, accessory: { EmptyView() }, content: content)
    }
}
