import SwiftUI

/// Marks a shortcut, which stays beside its action when a row wraps.
struct TrainerShortcutLane: LayoutValueKey {
    static let defaultValue = false
}

/// Shared layout for a label, one or two native Pickers in a common lane, and
/// zero or more trailing controls. Each trailing control contributes its own
/// measured width. A nested HStack's aggregate size is not a reliable source
/// for the native popup allocation.
///
/// When the row is too narrow for its smallest lane, the Pickers and any value
/// beside them continue below the label. The action and its shortcut stay on
/// the first line.
struct TrainerPickerActionLayout: Layout {
    let labelWidth: CGFloat
    let minimumPickerWidth: CGFloat
    let maximumPickerWidth: CGFloat
    let minimumIntermediateWidth: CGFloat
    let minimumActionWidth: CGFloat
    var pickers = 1
    private let spacing: CGFloat = 16
    private let pickerSpacing: CGFloat = 8
    private let minimumLabelGap: CGFloat = 8
    private let lineSpacing = TrainerTheme.standard.compactControlSpacing
    private let verticalPadding = TrainerTheme.standard.inlineRowVerticalPadding
    /// The second line starts no further left than the label's text.
    private let indent = TrainerTheme.standard.rowIconSize + TrainerTheme.standard.rowIconSpacing

    private struct Placement {
        let index: Int
        let x: CGFloat
        let width: CGFloat
    }

    /// Only the unconstrained measurements survive width changes. SwiftUI
    /// rebuilds the cache when the subviews change.
    func makeCache(subviews: Subviews) -> [CGSize] {
        subviews.map { $0.sizeThatFits(.unspecified) }
    }

    private func laneSizes(_ naturalSizes: [CGSize]) -> [CGSize] {
        var sizes = naturalSizes
        // A native shortcut label may report its unpadded text width (39pt)
        // even though the shared badge owns a 52pt minimum. Explicitly reserve
        // that lane when there is a following action. A genuinely empty slot
        // must continue to occupy zero space, and numeric editors keep their
        // own larger measured width.
        let visibleTrailing = trailingIndices(in: sizes)
        for index in visibleTrailing.dropLast() {
            sizes[index].width = max(sizes[index].width, minimumIntermediateWidth)
        }
        // SwiftUI can similarly return the button label's intrinsic width
        // (75pt) for an action which owns a fixed 88pt Core column. Reserve
        // the semantic action width before allocating the Picker lane.
        if let actionIndex = visibleTrailing.last {
            sizes[actionIndex].width = max(sizes[actionIndex].width, minimumActionWidth)
        }
        return sizes
    }

    private func trailingIndices(in sizes: [CGSize]) -> [Int] {
        sizes.indices.filter { $0 > pickers && sizes[$0].width > 0.5 }
    }

    /// The action with its shortcut, and the values that belong to a Picker.
    private func split(_ trailing: [Int], _ subviews: Subviews) -> (ends: [Int], values: [Int]) {
        let ends = trailing.filter { $0 == trailing.last || subviews[$0][TrainerShortcutLane.self] }
        return (ends, trailing.filter { !ends.contains($0) })
    }

    /// Trailing controls with the gap before each.
    private func occupied(_ trailing: [Int], sizes: [CGSize]) -> CGFloat {
        trailing.reduce(CGFloat.zero) { $0 + spacing + sizes[$1].width }
    }

    private func place(_ trailing: [Int], from start: CGFloat, sizes: [CGSize]) -> [Placement] {
        var x = start
        return trailing.map { index in
            x += spacing
            defer { x += sizes[index].width }
            return Placement(index: index, x: x, width: sizes[index].width)
        }
    }

    private func lane(from start: CGFloat, width: CGFloat) -> [Placement] {
        let each = max(0, (width - CGFloat(pickers - 1) * pickerSpacing) / CGFloat(pickers))
        return (0..<pickers).map {
            Placement(index: $0 + 1, x: start + CGFloat($0) * (each + pickerSpacing), width: each)
        }
    }

    /// The smallest width on one line, and on two.
    private func minimums(_ sizes: [CGSize], _ subviews: Subviews) -> (line: CGFloat, stacked: CGFloat) {
        let trailing = trailingIndices(in: sizes), (ends, values) = split(trailing, subviews)
        return (labelWidth + minimumLabelGap + spacing + minimumPickerWidth + occupied(trailing, sizes: sizes),
                max(labelWidth + minimumLabelGap + occupied(ends, sizes: sizes),
                    indent + minimumPickerWidth + occupied(values, sizes: sizes)))
    }

    private func lines(in width: CGFloat, sizes: [CGSize], subviews: Subviews) -> [[Placement]] {
        let trailing = trailingIndices(in: sizes), label = Placement(index: 0, x: 0, width: labelWidth)
        // Always preserve the label column; surplus belongs before the Picker.
        if width + 0.5 >= minimums(sizes, subviews).line {
            let picker = TrainerPickerActionSizing.width(
                rowWidth: width, labelWidth: labelWidth, trailingWidths: trailing.map { sizes[$0].width },
                minimumWidth: minimumPickerWidth, maximumWidth: maximumPickerWidth,
                spacing: spacing, minimumLabelGap: minimumLabelGap
            )
            let end = width - occupied(trailing, sizes: sizes)
            return [[label] + lane(from: end - picker, width: picker) + place(trailing, from: end, sizes: sizes)]
        }
        let (ends, values) = split(trailing, subviews)
        let end = width - occupied(values, sizes: sizes)
        let picker = max(minimumPickerWidth, min(maximumPickerWidth, end - indent))
        return [[label] + place(ends, from: width - occupied(ends, sizes: sizes), sizes: sizes),
                lane(from: end - picker, width: picker) + place(values, from: end, sizes: sizes)]
    }

    private func height(of line: [Placement], sizes: [CGSize], subviews: Subviews) -> CGFloat {
        line.map { placed in
            guard (1...pickers).contains(placed.index) else { return sizes[placed.index].height }
            let fitted = subviews[placed.index].sizeThatFits(ProposedViewSize(width: placed.width, height: nil)).height
            return max(fitted, sizes[placed.index].height)
        }.max() ?? 0
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout [CGSize]) -> CGSize {
        guard subviews.count > pickers else { return .zero }
        let sizes = laneSizes(cache), minimums = minimums(sizes, subviews)
        let proposed = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? minimums.line
        let width = max(proposed, min(minimums.line, minimums.stacked))
        let heights = lines(in: width, sizes: sizes, subviews: subviews).map { height(of: $0, sizes: sizes, subviews: subviews) }
        // One line is centered in the row's own minimum height.
        let wrapped = heights.count > 1 ? lineSpacing + 2 * verticalPadding : 0
        return CGSize(width: width, height: heights.reduce(0, +) + wrapped)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize,
                       subviews: Subviews, cache: inout [CGSize]) {
        guard subviews.count > pickers else { return }
        let sizes = laneSizes(cache), trailing = trailingIndices(in: sizes)
        // A nil shortcut slot occupies no width or phantom 16pt gap.
        for index in sizes.indices where index > pickers && !trailing.contains(index) {
            subviews[index].place(at: bounds.origin, proposal: .zero)
        }
        let lines = lines(in: bounds.width, sizes: sizes, subviews: subviews)
        let heights = lines.map { height(of: $0, sizes: sizes, subviews: subviews) }
        let content = heights.reduce(0, +) + lineSpacing * CGFloat(heights.count - 1)
        var y = bounds.midY - content / 2
        for (line, height) in zip(lines, heights) {
            for placed in line {
                subviews[placed.index].place(at: CGPoint(x: bounds.minX + placed.x, y: y + height / 2), anchor: .leading,
                                             proposal: ProposedViewSize(width: placed.width, height: nil))
            }
            y += height + lineSpacing
        }
    }
}
