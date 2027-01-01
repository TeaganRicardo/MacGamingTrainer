import SwiftUI

/// The bounded dashboard uses eager, stable children so collapsing additional
/// rows cannot recycle native editors or their view-local drafts.
package struct TrainerMetricGrid: Layout {
    private let columns: Int
    private let fittingHeaders: Bool
    static let spacing: CGFloat = 12

    package init(columns: Int = 4, fittingHeaders: Bool = false) {
        self.columns = columns
        self.fittingHeaders = fittingHeaders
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
        let columnWidth: CGFloat
        let rowHeights: [CGFloat]
        let size: CGSize
    }

    private func columnCount(width: CGFloat?, subviews: Subviews, cache: inout Cache) -> Int {
        guard fittingHeaders, columns > 1, let width else { return columns }
        // Header requirements change with the subviews, not the grid width.
        let minimum = cache.minimumHeaderWidth ?? subviews.reduce(CGFloat.zero) { max($0, $1[TrainerMetricHeaderWidth.self]) }
        cache.minimumHeaderWidth = minimum
        var count = columns
        while count > 1, CGFloat(count) * minimum + CGFloat(count - 1) * Self.spacing > width { count -= 1 }
        // Four cards sit two by two instead of leaving one alone on a row.
        func rows(_ columns: Int) -> Int { (subviews.count + columns - 1) / columns }
        while count < columns, count > 2, rows(count - 1) == rows(count) { count -= 1 }
        return count
    }

    private func metrics(width proposedWidth: CGFloat?, subviews: Subviews, cache: inout Cache) -> Metrics {
        let constrainedWidth = proposedWidth.flatMap { $0.isFinite ? max(0, $0) : nil }
        let columns = columnCount(width: constrainedWidth, subviews: subviews, cache: &cache)
        // Height proposals never affect row heights. Placement can also
        // reuse an ideal measurement when given exactly its resolved width.
        if let measured = cache.measured, measured.columns == columns, measured.count == subviews.count,
           constrainedWidth == cache.proposedWidth || constrainedWidth == measured.size.width {
            return measured
        }
        let width = constrainedWidth ?? subviews.reduce(CGFloat.zero) { max($0, $1.sizeThatFits(.unspecified).width) }
            * CGFloat(columns) + CGFloat(columns - 1) * Self.spacing
        let columnWidth = max(0, (width - CGFloat(columns - 1) * Self.spacing) / CGFloat(columns))
        var rowHeights = Array(repeating: CGFloat.zero, count: (subviews.count + columns - 1) / columns)
        for index in subviews.indices {
            rowHeights[index / columns] = max(rowHeights[index / columns],
                subviews[index].sizeThatFits(ProposedViewSize(width: columnWidth, height: nil)).height)
        }
        let height = rowHeights.reduce(0, +) + CGFloat(max(0, rowHeights.count - 1)) * Self.spacing
        let measured = Metrics(columns: columns, count: subviews.count, columnWidth: columnWidth, rowHeights: rowHeights,
                               size: CGSize(width: width, height: height))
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
            let row = index / columns
            subviews[index].place(at: CGPoint(x: bounds.minX + CGFloat(index % columns) * (measured.columnWidth + Self.spacing), y: y),
                anchor: .topLeading, proposal: ProposedViewSize(width: measured.columnWidth, height: measured.rowHeights[row]))
            if index % columns == columns - 1 { y += measured.rowHeights[row] + Self.spacing }
        }
    }
}
