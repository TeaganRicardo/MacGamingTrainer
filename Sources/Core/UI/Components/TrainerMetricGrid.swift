import SwiftUI

/// The bounded dashboard uses eager, stable children so collapsing additional
/// rows cannot recycle native editors or their view-local drafts.
package struct TrainerMetricGrid: Layout {
    private let columns: Int
    private let fittingHeaders: Bool
    private let minimumHeaderWidth: CGFloat
    private let precedingCards: Int
    static let spacing: CGFloat = 12

    /// `minimumHeaderWidth` covers cards of other grids that share these
    /// columns. The first row leaves the slots of `precedingCards` empty.
    package init(columns: Int = 4, fittingHeaders: Bool = false, minimumHeaderWidth: CGFloat = 0, precedingCards: Int = 0) {
        self.columns = columns
        self.fittingHeaders = fittingHeaders
        self.minimumHeaderWidth = minimumHeaderWidth
        self.precedingCards = precedingCards
    }

    package struct Cache {
        fileprivate var minimumHeaderWidth: CGFloat?
        fileprivate var proposedWidth: CGFloat?
        fileprivate var measured: Metrics?
    }

    package func makeCache(subviews: Subviews) -> Cache { Cache() }

    package func updateCache(_ cache: inout Cache, subviews: Subviews) {
        cache = Cache()
    }

    fileprivate struct Metrics {
        let columns: Int
        let count: Int
        let leading: Int
        let columnWidth: CGFloat
        let rowHeights: [CGFloat]
        let size: CGSize
    }

    private func columnCount(width: CGFloat?, subviews: Subviews, cache: inout Cache) -> Int {
        guard fittingHeaders, columns > 1, let width else { return columns }
        // Header requirements change with the subviews, not the grid width.
        let own = cache.minimumHeaderWidth ?? subviews.reduce(CGFloat.zero) { max($0, $1[TrainerMetricHeaderWidth.self]) }
        cache.minimumHeaderWidth = own
        let minimum = max(own, minimumHeaderWidth)
        var count = columns
        while count > 1, CGFloat(count) * minimum + CGFloat(count - 1) * Self.spacing > width { count -= 1 }
        return count
    }

    private func metrics(width proposedWidth: CGFloat?, subviews: Subviews, cache: inout Cache) -> Metrics {
        let constrainedWidth = proposedWidth.flatMap { $0.isFinite ? max(0, $0) : nil }
        let columns = columnCount(width: constrainedWidth, subviews: subviews, cache: &cache)
        let leading = precedingCards % columns
        // Height proposals never affect row heights. Placement can also
        // reuse an ideal measurement when given exactly its resolved width.
        if let measured = cache.measured, measured.columns == columns, measured.count == subviews.count, measured.leading == leading,
           constrainedWidth == cache.proposedWidth || constrainedWidth == measured.size.width {
            return measured
        }
        let width = constrainedWidth ?? subviews.reduce(CGFloat.zero) { max($0, $1.sizeThatFits(.unspecified).width) }
            * CGFloat(columns) + CGFloat(columns - 1) * Self.spacing
        let columnWidth = max(0, (width - CGFloat(columns - 1) * Self.spacing) / CGFloat(columns))
        var rowHeights = Array(repeating: CGFloat.zero, count: (leading + subviews.count + columns - 1) / columns)
        for index in subviews.indices {
            let row = (leading + index) / columns
            rowHeights[row] = max(rowHeights[row],
                subviews[index].sizeThatFits(ProposedViewSize(width: columnWidth, height: nil)).height)
        }
        let height = rowHeights.reduce(0, +) + CGFloat(max(0, rowHeights.count - 1)) * Self.spacing
        let measured = Metrics(columns: columns, count: subviews.count, leading: leading, columnWidth: columnWidth,
                               rowHeights: rowHeights, size: CGSize(width: width, height: height))
        cache.proposedWidth = constrainedWidth
        cache.measured = measured
        return measured
    }

    package func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        metrics(width: proposal.width, subviews: subviews, cache: &cache).size
    }

    package func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        let measured = metrics(width: bounds.width, subviews: subviews, cache: &cache)
        let columns = measured.columns
        var y = bounds.minY
        for index in subviews.indices {
            let slot = measured.leading + index, row = slot / columns
            subviews[index].place(at: CGPoint(x: bounds.minX + CGFloat(slot % columns) * (measured.columnWidth + Self.spacing), y: y),
                anchor: .topLeading, proposal: ProposedViewSize(width: measured.columnWidth, height: measured.rowHeights[row]))
            if slot % columns == columns - 1 { y += measured.rowHeights[row] + Self.spacing }
        }
    }

    /// Where a following grid can continue a last row that still has room.
    package func explicitAlignment(of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize,
                                   subviews: Subviews, cache: inout Cache) -> CGFloat? {
        guard guide == .trainerOpenRow else { return nil }
        let measured = metrics(width: bounds.width, subviews: subviews, cache: &cache)
        guard (measured.leading + measured.count) % measured.columns != 0, let last = measured.rowHeights.last else { return nil }
        return bounds.minY + measured.size.height - last
    }
}

private extension VerticalAlignment {
    enum OpenRow: AlignmentID {
        static func defaultValue(in context: ViewDimensions) -> CGFloat { context.height }
    }
    static let trainerOpenRow = VerticalAlignment(OpenRow.self)
}

/// Places collapsible cards after the visible ones, whose last row they fill
/// first when `continues`. Both grids keep their own children, editors and drafts.
/// Keep the visible cards in front: the revealed area also covers their last row.
package struct TrainerContinuedMetricLayout: Layout {
    let continues: Bool
    let spacing: CGFloat

    package init(continues: Bool, spacing: CGFloat) {
        self.continues = continues
        self.spacing = spacing
    }

    private func frames(_ proposal: ProposedViewSize, _ subviews: Subviews) -> (top: CGFloat, size: CGSize) {
        let width = ProposedViewSize(width: proposal.width, height: nil)
        let visible = subviews[0].dimensions(in: width), hidden = subviews[1].sizeThatFits(width)
        let below = visible.height + spacing
        let top = continues ? visible[explicit: .trainerOpenRow] ?? below : below
        return (top, CGSize(width: proposal.width ?? max(visible.width, hidden.width), height: max(below, top + hidden.height)))
    }

    package func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        frames(proposal, subviews).size
    }

    package func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let width = ProposedViewSize(width: bounds.width, height: nil)
        subviews[0].place(at: bounds.origin, anchor: .topLeading, proposal: width)
        subviews[1].place(at: CGPoint(x: bounds.minX, y: bounds.minY + frames(width, subviews).top), anchor: .topLeading, proposal: width)
    }
}
