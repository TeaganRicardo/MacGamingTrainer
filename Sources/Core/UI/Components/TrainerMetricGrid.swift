import SwiftUI

/// The bounded dashboard uses eager, stable children so collapsing additional
/// rows cannot recycle native editors or their view-local drafts.
package struct TrainerMetricGrid: Layout {
    private let columns: Int
    private let minimumCardWidth: CGFloat
    static let spacing: CGFloat = 12

    /// Columns follow from the width alone, never from a card's contents.
    package init(columns: Int = 4, minimumCardWidth: CGFloat = 0) {
        self.columns = columns
        self.minimumCardWidth = minimumCardWidth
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

    fileprivate func columns(in width: CGFloat?) -> Int {
        guard let width else { return columns }
        var count = columns
        while count > 1, CGFloat(count) * minimumCardWidth + CGFloat(count - 1) * Self.spacing > width { count -= 1 }
        return count
    }

    private func metrics(width proposedWidth: CGFloat?, subviews: Subviews, cache: inout Cache) -> Metrics {
        let constrainedWidth = proposedWidth.flatMap { $0.isFinite ? max(0, $0) : nil }
        let columns = columns(in: constrainedWidth)
        // Placement can reuse an ideal measurement at its resolved width.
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
        let measured = Metrics(columns: columns, count: subviews.count, columnWidth: columnWidth,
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
            let column = index % columns, rowHeight = measured.rowHeights[index / columns]
            subviews[index].place(at: CGPoint(x: bounds.minX + CGFloat(column) * (measured.columnWidth + Self.spacing), y: y),
                anchor: .topLeading, proposal: ProposedViewSize(width: measured.columnWidth, height: rowHeight))
            if column == columns - 1 { y += rowHeight + Self.spacing }
        }
    }

    package func explicitAlignment(of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize,
                                   subviews: Subviews, cache: inout Cache) -> CGFloat? {
        guard guide == .trainerFirstRowBottom else { return nil }
        return metrics(width: bounds.width, subviews: subviews, cache: &cache).rowHeights.first.map { bounds.minY + $0 }
    }
}

extension VerticalAlignment {
    private enum FirstRowBottom: AlignmentID {
        static func defaultValue(in context: ViewDimensions) -> CGFloat { context.height }
    }
    fileprivate static let trainerFirstRowBottom = VerticalAlignment(FirstRowBottom.self)
}

/// A group of cards. Collapsed, it shows one row, however many cards the width
/// fits there. All cards stay mounted in one grid, so neither collapsing nor
/// resizing replaces an editor or loses its draft.
package struct TrainerMetricCards<Metric: Identifiable, Card: View>: View {
    @Environment(\.trainerWorkbenchCompact) private var compact
    private let metrics: [Metric]
    private let columns: Int
    private let isExpanded: Bool
    private let card: (Metric) -> Card
    @State private var cardsInRow: Int?

    package init(_ metrics: [Metric], columns: Int = 4, isExpanded: Bool, @ViewBuilder card: @escaping (Metric) -> Card) {
        self.metrics = metrics
        self.columns = columns
        self.isExpanded = isExpanded
        self.card = card
    }

    package var body: some View {
        let grid = TrainerMetricGrid(columns: columns, minimumCardWidth: compact ? TrainerMetricCardSize.compactMinimum : 0)
        let visible = cardsInRow ?? columns
        TrainerDisclosure(isExpanded: isExpanded, collapsedEdge: .trainerFirstRowBottom) { disclosed in
            grid {
                ForEach(Array(metrics.enumerated()), id: \.element.id) { index, metric in
                    card(metric).modifier(disclosed.when(index >= visible))
                }
            }
            .onGeometryChange(for: Int.self) { grid.columns(in: $0.size.width) } action: { cardsInRow = $0 }
        }
    }
}
