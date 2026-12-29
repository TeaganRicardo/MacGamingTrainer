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
    static let iconSpacing: CGFloat = 6
    // A flexible spacer has a gap on both sides. Keep the combined
    // minimum at 12 points so ordinary long captions still fit four cards.
    static let accessorySpacing: CGFloat = 4
    static let spacer: CGFloat = 4

    @MainActor final class Measurement {
        private var last: (title: String, context: Font.Context, width: CGFloat)?

        func minimum(_ title: String, in context: Font.Context) -> CGFloat {
            if let last, last.title == title, last.context == context { return last.width }
            let resolved = font.resolve(in: context).ctFont as NSFont
            func width(_ font: NSFont) -> CGFloat {
                (title as NSString).size(withAttributes: [.font: font]).width
            }
            // A smaller optical size can have slightly wider glyphs than a
            // proportional reduction of the full caption.
            let proportional = width(resolved) * minimumScale
            let reduced = NSFont(descriptor: resolved.fontDescriptor, size: resolved.pointSize * minimumScale)
            let text = max(proportional, reduced.map(width) ?? proportional)
            let fixed = 2 * padding + CGFloat(TrainerGlyph.Size.metric.rawValue) + iconSpacing
                + spacer + 2 * accessorySpacing + TrainerLockSlot.width
            let minimum = ceil(fixed + text)
            last = (title, context, minimum)
            return minimum
        }
    }
}

struct TrainerMetricCard<Content: View, Accessory: View>: View {
    @Environment(\.trainerTheme) private var theme
    @Environment(\.fontResolutionContext) private var fontContext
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
                        .minimumScaleFactor(Header.minimumScale)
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
        .padding(.horizontal, Header.padding)
        .padding(.top, 6)
        .padding(.bottom, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .trainerSurface(.panel, cornerRadius: theme.cardCornerRadius)
        .layoutValue(key: Header.self, value: measurement.minimum(title, in: fontContext))
    }
}

extension TrainerMetricCard where Accessory == EmptyView {
    init(title: String, icon: TrainerSemanticIcon, tint: Color, @ViewBuilder content: () -> Content) {
        self.init(title: title, icon: icon, tint: tint, accessory: { EmptyView() }, content: content)
    }
}
