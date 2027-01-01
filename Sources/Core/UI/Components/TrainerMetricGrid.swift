import SwiftUI

/// The bounded dashboard uses eager, stable children so collapsing additional
/// rows cannot recycle native editors or their view-local drafts.
package struct TrainerMetricGrid: Layout {
    private let columns: Int
    private let fittingHeaders: Bool
    private let minimumHeaderWidth: CGFloat
    private let precedingCards: Int
    private let adjoiningRow: AdjoiningRow?

    package enum AdjoiningRow { case first, last }
    static let spacing: CGFloat = 12

    /// `minimumHeaderWidth` covers cards of other grids that share these
    /// columns. The first row leaves the slots of `precedingCards` empty.
    package init(columns: Int = 4, fittingHeaders: Bool = false, minimumHeaderWidth: CGFloat = 0, precedingCards: Int = 0,
                 adjoiningRow: AdjoiningRow? = nil) {
        self.columns = columns
        self.fittingHeaders = fittingHeaders
        self.minimumHeaderWidth = minimumHeaderWidth
        self.precedingCards = precedingCards
        self.adjoiningRow = adjoiningRow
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

    private func naturalMetrics(width proposedWidth: CGFloat?, subviews: Subviews, cache: inout Cache) -> Metrics {
        let constrainedWidth = proposedWidth.flatMap { $0.isFinite ? max(0, $0) : nil }
        let columns = columnCount(width: constrainedWidth, subviews: subviews, cache: &cache)
        let leading = precedingCards % columns
        // Placement can reuse an ideal measurement at its resolved width.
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

    private func metrics(_ proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> Metrics {
        let natural = naturalMetrics(width: proposal.width, subviews: subviews, cache: &cache)
        // Only a continued grid interprets the height as its adjoining row's
        // minimum. Keep the natural measurement cached across both proposals.
        guard let adjoiningRow, let minimum = proposal.height, minimum.isFinite, !natural.rowHeights.isEmpty else {
            return natural
        }
        let row = adjoiningRow == .first ? 0 : natural.rowHeights.count - 1
        guard natural.rowHeights[row] < minimum else { return natural }
        var heights = natural.rowHeights
        heights[row] = minimum
        return Metrics(columns: natural.columns, count: natural.count, leading: natural.leading, columnWidth: natural.columnWidth,
                       rowHeights: heights, size: CGSize(width: natural.size.width,
                       height: natural.size.height + minimum - natural.rowHeights[row]))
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

    /// Where a following grid can continue a last row that still has room.
    package func explicitAlignment(of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize,
                                   subviews: Subviews, cache: inout Cache) -> CGFloat? {
        guard guide == .trainerOpenRow || guide == .trainerContinuationHeight else { return nil }
        let measured = naturalMetrics(width: bounds.width, subviews: subviews, cache: &cache)
        if guide == .trainerOpenRow {
            guard (measured.leading + measured.count) % measured.columns != 0, let last = measured.rowHeights.last else { return nil }
            return bounds.minY + measured.size.height - last
        }
        if guide == .trainerContinuationHeight {
            return adjoiningRow == .first ? measured.rowHeights.first : measured.rowHeights.last
        }
        return nil
    }
}

extension VerticalAlignment {
    private enum OpenRow: AlignmentID {
        static func defaultValue(in context: ViewDimensions) -> CGFloat { context.height }
    }
    private enum ContinuationHeight: AlignmentID {
        static func defaultValue(in context: ViewDimensions) -> CGFloat { 0 }
    }
    static let trainerOpenRow = VerticalAlignment(OpenRow.self)
    static let trainerContinuationHeight = VerticalAlignment(ContinuationHeight.self)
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

    private func frames(_ proposal: ProposedViewSize, _ subviews: Subviews)
        -> (top: CGFloat, size: CGSize, childProposal: ProposedViewSize) {
        let width = ProposedViewSize(width: proposal.width, height: nil)
        let visible = subviews[0].dimensions(in: width), hidden = subviews[1].dimensions(in: width)
        let below = visible.height + spacing
        let resolvedWidth = proposal.width ?? max(visible.width, hidden.width)
        guard continues, let top = visible[explicit: .trainerOpenRow] else {
            return (below, CGSize(width: resolvedWidth, height: below + hidden.height), width)
        }

        // The last visible and first hidden cards are one visual row, despite
        // the separate disclosure subtree. Negotiate its height before placing
        // either child; a shorter grid must not pull the next row upwards.
        guard hidden.height > 0,
              let last = visible[explicit: .trainerContinuationHeight],
              let first = hidden[explicit: .trainerContinuationHeight] else {
            return (top, CGSize(width: resolvedWidth, height: max(below, top + hidden.height)), width)
        }
        let shared = ProposedViewSize(width: proposal.width, height: max(last, first))
        let visibleHeight = subviews[0].sizeThatFits(shared).height
        let hiddenHeight = subviews[1].sizeThatFits(shared).height
        return (top, CGSize(width: resolvedWidth, height: max(below, visibleHeight, top + hiddenHeight)), shared)
    }

    package func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        frames(proposal, subviews).size
    }

    package func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let measured = frames(.init(width: bounds.width, height: nil), subviews)
        subviews[0].place(at: bounds.origin, anchor: .topLeading, proposal: measured.childProposal)
        subviews[1].place(at: CGPoint(x: bounds.minX, y: bounds.minY + measured.top), anchor: .topLeading, proposal: measured.childProposal)
    }
}
