import SwiftUI

/// The bounded dashboard uses eager, stable children so collapsing additional
/// rows cannot recycle native editors or their view-local drafts.
package struct TrainerMetricGrid: Layout {
    private let columns: Int
    private let spacing: CGFloat = 12

    package init(columns: Int = 4) {
        self.columns = columns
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
        let columnWidth: CGFloat
        let rowHeights: [CGFloat]
        let size: CGSize
    }

    private func metrics(width proposedWidth: CGFloat?, subviews: Subviews, cache: inout Cache) -> Metrics {
        let constrainedWidth = proposedWidth.flatMap { $0.isFinite ? max(0, $0) : nil }
        // Height proposals never affect row heights. Placement can also
        // reuse an ideal measurement when given exactly its resolved width.
        if let measured = cache.measured, measured.columns == columns, measured.count == subviews.count,
           constrainedWidth == cache.proposedWidth || constrainedWidth == measured.size.width {
            return measured
        }
        let width = constrainedWidth ?? subviews.reduce(CGFloat.zero) { max($0, $1.sizeThatFits(.unspecified).width) }
            * CGFloat(columns) + CGFloat(columns - 1) * spacing
        let columnWidth = max(0, (width - CGFloat(columns - 1) * spacing) / CGFloat(columns))
        var rowHeights = Array(repeating: CGFloat.zero, count: (subviews.count + columns - 1) / columns)
        for index in subviews.indices {
            rowHeights[index / columns] = max(rowHeights[index / columns],
                subviews[index].sizeThatFits(ProposedViewSize(width: columnWidth, height: nil)).height)
        }
        let height = rowHeights.reduce(0, +) + CGFloat(max(0, rowHeights.count - 1)) * spacing
        let measured = Metrics(columns: columns, count: subviews.count, columnWidth: columnWidth, rowHeights: rowHeights,
                               size: CGSize(width: width, height: height))
        cache = Cache(proposedWidth: constrainedWidth, measured: measured)
        return measured
    }

    package func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        metrics(width: proposal.width, subviews: subviews, cache: &cache).size
    }

    package func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        let measured = metrics(width: bounds.width, subviews: subviews, cache: &cache)
        var y = bounds.minY
        for index in subviews.indices {
            let row = index / columns
            subviews[index].place(at: CGPoint(x: bounds.minX + CGFloat(index % columns) * (measured.columnWidth + spacing), y: y),
                anchor: .topLeading, proposal: ProposedViewSize(width: measured.columnWidth, height: measured.rowHeights[row]))
            if index % columns == columns - 1 { y += measured.rowHeights[row] + spacing }
        }
    }
}
