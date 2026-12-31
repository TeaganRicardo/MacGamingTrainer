import SwiftUI

/// Measures two inline label/native-Picker pairs independently, then reserves
/// the optional shortcut and trailing action lanes for dual-selector rows.
/// Below its minimum width the second pair and the actions continue on the next line.
package struct TrainerDualInlinePickerLayout: Layout {
    let minimumPickerWidth: CGFloat
    let maximumPickerWidth: CGFloat
    let minimumShortcutWidth: CGFloat
    let minimumActionWidth: CGFloat
    private let pairSpacing = TrainerTheme.inlinePairSpacing
    private let groupSpacing = TrainerTheme.inlineGroupSpacing
    // Match the badge/action lane of the single-picker rows.
    private let trailingSpacing = TrainerTheme.standard.rowContentSpacing
    private let lineSpacing = TrainerTheme.standard.compactControlSpacing

    private struct Placement {
        let index: Int
        let x: CGFloat
        let width: CGFloat
    }

    package init(minimumPickerWidth: CGFloat, maximumPickerWidth: CGFloat, minimumShortcutWidth: CGFloat, minimumActionWidth: CGFloat) {
        self.minimumPickerWidth = minimumPickerWidth
        self.maximumPickerWidth = maximumPickerWidth
        self.minimumShortcutWidth = minimumShortcutWidth
        self.minimumActionWidth = minimumActionWidth
    }

    /// Only the unconstrained measurements survive width changes. SwiftUI
    /// rebuilds the cache when the subviews change.
    package func makeCache(subviews: Subviews) -> [CGSize] {
        subviews.map { $0.sizeThatFits(.unspecified) }
    }

    private func laneSizes(_ naturalSizes: [CGSize]) -> [CGSize] {
        var sizes = naturalSizes
        sizes[1].width = minimumPickerWidth
        sizes[3].width = minimumPickerWidth
        let visibleTrailing = sizes.indices.filter { $0 >= 4 && sizes[$0].width > 0.5 }
        for index in visibleTrailing.dropLast() {
            sizes[index].width = max(sizes[index].width, minimumShortcutWidth)
        }
        if let actionIndex = visibleTrailing.last {
            sizes[actionIndex].width = max(sizes[actionIndex].width, minimumActionWidth)
        }
        return sizes
    }

    private func trailingIndices(in sizes: [CGSize]) -> [Int] {
        sizes.indices.filter { $0 >= 4 && sizes[$0].width > 0.5 }
    }

    private func allocation(for width: CGFloat, sizes: [CGSize]) -> (picker: CGFloat, occupied: CGFloat) {
        let trailing = trailingIndices(in: sizes)
        let labelsWidth = sizes[0].width + sizes[2].width
        let trailingWidth = trailing.reduce(CGFloat.zero) { $0 + sizes[$1].width }
        let inlineGaps = 2 * pairSpacing + groupSpacing
        let trailingGaps = CGFloat(trailing.count) * trailingSpacing
        let available = width - labelsWidth - trailingWidth - inlineGaps - trailingGaps
        let pickerWidth = max(minimumPickerWidth, min(maximumPickerWidth, available / 2))
        return (pickerWidth, labelsWidth + trailingWidth + inlineGaps + trailingGaps + pickerWidth * 2)
    }

    /// A shared caption column, the smallest pickers, and the actions with a gap before each.
    private func stackedWidths(_ sizes: [CGSize]) -> (column: CGFloat, pair: CGFloat, actions: CGFloat) {
        let column = max(sizes[0].width, sizes[2].width) + pairSpacing
        let actions = trailingIndices(in: sizes).reduce(CGFloat.zero) { $0 + trailingSpacing + sizes[$1].width }
        return (column, column + minimumPickerWidth, actions)
    }

    private func lines(in width: CGFloat, sizes: [CGSize]) -> [[Placement]] {
        func actions(endingAt edge: CGFloat) -> [Placement] {
            var x = edge - stackedWidths(sizes).actions
            var placed: [Placement] = []
            for index in trailingIndices(in: sizes) {
                x += trailingSpacing
                placed.append(Placement(index: index, x: x, width: sizes[index].width))
                x += sizes[index].width
            }
            return placed
        }
        let allocated = allocation(for: width, sizes: sizes)
        if allocated.occupied <= width + 0.5 {
            let first = sizes[0].width + pairSpacing
            let second = first + allocated.picker + groupSpacing
            let pairs = [Placement(index: 0, x: 0, width: sizes[0].width),
                         Placement(index: 1, x: first, width: allocated.picker),
                         Placement(index: 2, x: second, width: sizes[2].width),
                         Placement(index: 3, x: second + sizes[2].width + pairSpacing, width: allocated.picker)]
            return [pairs + actions(endingAt: max(width, allocated.occupied))]
        }
        let stacked = stackedWidths(sizes)
        let shared = stacked.pair + stacked.actions <= width + 0.5
        let available = width - stacked.column - (shared ? stacked.actions : 0)
        let picker = max(minimumPickerWidth, min(maximumPickerWidth, available))
        func pair(_ index: Int) -> [Placement] {
            [Placement(index: index, x: 0, width: sizes[index].width),
             Placement(index: index + 1, x: stacked.column, width: picker)]
        }
        let trailing = actions(endingAt: width)
        return shared ? [pair(0), pair(2) + trailing] : [pair(0), pair(2), trailing]
    }

    private func height(of line: [Placement], sizes: [CGSize], subviews: Subviews) -> CGFloat {
        line.map { placed -> CGFloat in
            guard placed.index == 1 || placed.index == 3 else { return sizes[placed.index].height }
            let picker = subviews[placed.index].sizeThatFits(ProposedViewSize(width: placed.width, height: nil))
            return max(picker.height, sizes[placed.index].height)
        }.max() ?? 0
    }

    package func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout [CGSize]) -> CGSize {
        guard subviews.count >= 4 else { return .zero }
        let sizes = laneSizes(cache)
        let stacked = stackedWidths(sizes)
        let proposed = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? allocation(for: 0, sizes: sizes).occupied
        let width = max(proposed, stacked.pair, stacked.actions - trailingSpacing)
        let heights = lines(in: width, sizes: sizes).map { height(of: $0, sizes: sizes, subviews: subviews) }
        return CGSize(width: width, height: heights.reduce(0, +) + lineSpacing * CGFloat(heights.count - 1))
    }

    package func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize,
                       subviews: Subviews, cache: inout [CGSize]) {
        guard subviews.count >= 4 else { return }
        let sizes = laneSizes(cache)
        let trailing = trailingIndices(in: sizes)
        for index in sizes.indices where index >= 4 && !trailing.contains(index) {
            subviews[index].place(at: bounds.origin, proposal: .zero)
        }
        var y = bounds.minY
        for line in lines(in: bounds.width, sizes: sizes) {
            let height = height(of: line, sizes: sizes, subviews: subviews)
            for placed in line {
                subviews[placed.index].place(at: CGPoint(x: bounds.minX + placed.x, y: y + height / 2), anchor: .leading,
                                             proposal: ProposedViewSize(width: placed.width, height: nil))
            }
            y += height + lineSpacing
        }
    }
}
