import SwiftUI

/// The bounded dashboard uses eager, stable children so collapsing additional
/// rows cannot recycle native editors or their view-local drafts.
package struct TrainerMetricGrid: Layout {
    private let columns: Int
    private let minimumCardWidth: CGFloat
    private let neighbor: Neighbor?
    static let spacing: CGFloat = 12

    /// Columns follow from the width alone, never from a card's contents.
    package init(columns: Int = 4, minimumCardWidth: CGFloat = 0, neighbor: Neighbor? = nil) {
        self.columns = columns
        self.minimumCardWidth = minimumCardWidth
        self.neighbor = neighbor
    }

    /// The grid whose cards come right before or after these. While both use
    /// the same columns, the second continues the row the first leaves open.
    package enum Neighbor {
        case before(columns: Int, cards: Int)
        case after(columns: Int)
    }

    package struct Cache {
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
        let joins: Bool
        let columnWidth: CGFloat
        let rowHeights: [CGFloat]
        let size: CGSize
    }

    private func columnCount(_ columns: Int, width: CGFloat?) -> Int {
        guard let width else { return columns }
        var count = columns
        while count > 1, CGFloat(count) * minimumCardWidth + CGFloat(count - 1) * Self.spacing > width { count -= 1 }
        return count
    }

    private func naturalMetrics(width proposedWidth: CGFloat?, subviews: Subviews, cache: inout Cache) -> Metrics {
        let constrainedWidth = proposedWidth.flatMap { $0.isFinite ? max(0, $0) : nil }
        let columns = columnCount(columns, width: constrainedWidth)
        let (joins, leading) = switch neighbor {
        case .before(let other, let cards) where columnCount(other, width: constrainedWidth) == columns: (true, cards % columns)
        case .after(let other) where columnCount(other, width: constrainedWidth) == columns: (true, 0)
        default: (false, 0)
        }
        // Placement can reuse an ideal measurement at its resolved width.
        if let measured = cache.measured, measured.columns == columns, measured.count == subviews.count, measured.leading == leading,
           measured.joins == joins,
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
        let measured = Metrics(columns: columns, count: subviews.count, leading: leading, joins: joins, columnWidth: columnWidth,
                               rowHeights: rowHeights, size: CGSize(width: width, height: height))
        cache.proposedWidth = constrainedWidth
        cache.measured = measured
        return measured
    }

    private func metrics(_ proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> Metrics {
        let natural = naturalMetrics(width: proposal.width, subviews: subviews, cache: &cache)
        // Only joined grids are proposed a height: the least their shared row
        // needs. Keep the natural measurement cached across both proposals.
        guard natural.joins, let minimum = proposal.height, minimum.isFinite, !natural.rowHeights.isEmpty else { return natural }
        let row = if case .before = neighbor { 0 } else { natural.rowHeights.count - 1 }
        let added = minimum - natural.rowHeights[row]
        guard added > 0 else { return natural }
        var heights = natural.rowHeights
        heights[row] = minimum
        return Metrics(columns: natural.columns, count: natural.count, leading: natural.leading, joins: true,
                       columnWidth: natural.columnWidth, rowHeights: heights,
                       size: CGSize(width: natural.size.width, height: natural.size.height + added))
    }

    package func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        metrics(proposal, subviews: subviews, cache: &cache).size
    }

    package func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        let measured = metrics(.init(width: bounds.width, height: proposal.height), subviews: subviews, cache: &cache)
        let columns = measured.columns
        var y = bounds.minY
        for index in subviews.indices {
            let slot = measured.leading + index, row = slot / columns
            subviews[index].place(at: CGPoint(x: bounds.minX + CGFloat(slot % columns) * (measured.columnWidth + Self.spacing), y: y),
                anchor: .topLeading, proposal: ProposedViewSize(width: measured.columnWidth, height: measured.rowHeights[row]))
            if slot % columns == columns - 1 { y += measured.rowHeights[row] + Self.spacing }
        }
    }

    /// Where the next grid can continue a last row that still has room, and the
    /// height this grid's own cards need in the row that two grids share.
    package func explicitAlignment(of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize,
                                   subviews: Subviews, cache: inout Cache) -> CGFloat? {
        guard guide == .trainerOpenRow || guide == .trainerSharedRowHeight else { return nil }
        let measured = naturalMetrics(width: bounds.width, subviews: subviews, cache: &cache)
        guard measured.joins, let first = measured.rowHeights.first, let last = measured.rowHeights.last else { return nil }
        if guide == .trainerSharedRowHeight {
            return if case .before = neighbor { first } else { last }
        }
        guard (measured.leading + measured.count) % measured.columns != 0 else { return nil }
        return bounds.minY + measured.size.height - last
    }
}

extension VerticalAlignment {
    private enum OpenRow: AlignmentID {
        static func defaultValue(in context: ViewDimensions) -> CGFloat { context.height }
    }
    private enum SharedRowHeight: AlignmentID {
        static func defaultValue(in context: ViewDimensions) -> CGFloat { 0 }
    }
    fileprivate static let trainerOpenRow = VerticalAlignment(OpenRow.self)
    static let trainerSharedRowHeight = VerticalAlignment(SharedRowHeight.self)
}

/// Places collapsible cards after the visible ones, whose last row they fill
/// first. Both grids keep their own children, editors and drafts.
/// Keep the visible cards in front: the revealed area also covers their last row.
package struct TrainerContinuedMetricLayout: Layout {
    let spacing: CGFloat

    package init(spacing: CGFloat) {
        self.spacing = spacing
    }

    private func frames(_ proposal: ProposedViewSize, _ subviews: Subviews) -> (top: CGFloat, size: CGSize, child: ProposedViewSize) {
        var child = ProposedViewSize(width: proposal.width, height: nil)
        let visible = subviews[0].dimensions(in: child), hidden = subviews[1].dimensions(in: child)
        let width = proposal.width ?? max(visible.width, hidden.width)
        guard let top = visible[explicit: .trainerOpenRow], let last = visible[explicit: .trainerSharedRowHeight],
              let first = hidden[explicit: .trainerSharedRowHeight] else {
            let below = visible.height + spacing
            return (below, CGSize(width: width, height: below + hidden.height), child)
        }
        // The last visible and the first hidden cards are one row. Settle its
        // height before placing either grid, also while collapsed, so that
        // expanding never resizes a visible card.
        child.height = max(last, first)
        let below = subviews[0].sizeThatFits(child).height + spacing
        return (top, CGSize(width: width, height: max(below, top + subviews[1].sizeThatFits(child).height)), child)
    }

    package func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        frames(proposal, subviews).size
    }

    package func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let (top, _, child) = frames(.init(width: bounds.width, height: nil), subviews)
        subviews[0].place(at: bounds.origin, anchor: .topLeading, proposal: child)
        subviews[1].place(at: CGPoint(x: bounds.minX, y: bounds.minY + top), anchor: .topLeading, proposal: child)
    }
}
