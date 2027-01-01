import SwiftUI

/// A trailing line of controls that continues on the next line only when a
/// control no longer fits at its minimum width. The views keep their identity,
/// so a field keeps its focus and its draft.
struct TrainerInlineWrapLayout: Layout {
    /// The first view, a title, stays at the leading edge.
    let pinsFirst: Bool
    /// A title prefers its natural width, but can occupy and wrap on a line of its own.
    var wrapsTitle = false
    /// Option controls may continue as a separate, indented line. Their subviews never move between containers.
    var lowerLine: Range<Int>? = nil
    var spacing: CGFloat = TrainerTheme.inlineGroupSpacing

    struct Item {
        let index: Int
        let minimum: CGFloat
        let maximum: CGFloat
    }

    private struct Placement {
        let index: Int
        let x: CGFloat
        let size: CGSize
    }

    private static let lineSpacing = TrainerTheme.standard.compactControlSpacing

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout [Item]) -> CGSize {
        let items = cache
        guard !items.isEmpty else { return .zero }
        let oneLine = items.reduce(CGFloat.zero) { $0 + (isTitle($1) ? $1.maximum : $1.minimum) }
            + spacing * CGFloat(items.count - 1)
        let proposed = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? oneLine
        let width = max(proposed, items.filter { !isTitle($0) }.map(\.minimum).max() ?? 0)
        let heights = lines(items, in: width, subviews: subviews).map(height)
        return CGSize(width: width, height: heights.reduce(0, +) + Self.lineSpacing * CGFloat(heights.count - 1))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout [Item]) {
        let items = cache
        for index in subviews.indices where !items.contains(where: { $0.index == index }) {
            subviews[index].place(at: bounds.origin, proposal: .zero)
        }
        var y = bounds.minY
        for line in lines(items, in: bounds.width, subviews: subviews) {
            let height = height(line)
            for placed in line {
                subviews[placed.index].place(at: CGPoint(x: bounds.minX + placed.x, y: y + height / 2), anchor: .leading,
                                             proposal: ProposedViewSize(width: placed.size.width, height: nil))
            }
            y += height + Self.lineSpacing
        }
    }

    /// Minimum and maximum widths are independent of the available line width.
    /// SwiftUI rebuilds these on subview changes. Reflow and proposal-specific
    /// height measurements still run at the current width.
    func makeCache(subviews: Subviews) -> [Item] {
        subviews.indices.compactMap { index in
            // A shortcut is an indivisible label. A badge's flexible frame or
            // invisible lane sample can report less at a zero-width proposal
            // than the fixed-size text it actually draws.
            if subviews[index][TrainerShortcutLane.self] {
                let width = subviews[index].sizeThatFits(.unspecified).width
                return width > 0.5 ? Item(index: index, minimum: width, maximum: width) : nil
            }
            let minimum = subviews[index].sizeThatFits(ProposedViewSize(width: 0, height: nil)).width
            let maximum = subviews[index].sizeThatFits(wrapsTitle && index == 0
                ? .unspecified : ProposedViewSize(width: .infinity, height: nil)).width
            return maximum > 0.5 ? Item(index: index, minimum: minimum, maximum: max(minimum, maximum)) : nil
        }
    }

    private func isTitle(_ item: Item) -> Bool { wrapsTitle && item.index == 0 }

    private func height(_ line: [Placement]) -> CGFloat { line.map(\.size.height).max() ?? 0 }

    private func lines(_ items: [Item], in width: CGFloat, subviews: Subviews) -> [[Placement]] {
        func pack(_ items: [Item], width: CGFloat) -> [[Item]] {
            var lines: [[Item]] = []
            var used: CGFloat = 0
            for item in items {
                let extended = used + spacing + item.minimum
                if !lines.isEmpty && extended <= width + 0.5 {
                    lines[lines.count - 1].append(item)
                    used = extended
                } else {
                    lines.append([item])
                    used = item.minimum
                }
            }
            return lines
        }
        let top = items.filter { lowerLine?.contains($0.index) != true }.map { item in
            guard isTitle(item) else { return item }
            let titleWidth = min(width, item.maximum)
            return Item(index: item.index, minimum: titleWidth, maximum: titleWidth)
        }
        let lower = items.filter { lowerLine?.contains($0.index) == true }
        let upperLines = pack(top, width: width)
        let indent = min(TrainerTheme.standard.rowIconSize + TrainerTheme.standard.rowIconSpacing,
                         max(0, width - (lower.map(\.minimum).max() ?? 0)))
        let lowerWidth = width - indent
        return upperLines.enumerated().map { place($0.element, in: width, pinned: pinsFirst && $0.offset == 0, subviews: subviews) }
            + pack(lower, width: lowerWidth).map { line in
                place(line, in: lowerWidth, pinned: false, leading: true, subviews: subviews)
                    .map { Placement(index: $0.index, x: $0.x + indent, size: $0.size) }
            }
    }

    private func place(_ line: [Item], in width: CGFloat, pinned: Bool, leading: Bool = false, subviews: Subviews) -> [Placement] {
        var widths = line.map(\.minimum)
        var spare = max(0, width - widths.reduce(0, +) - spacing * CGFloat(line.count - 1))
        // The least flexible view grows first: a search field gets its full width before a picker takes the rest.
        let growth = line.map { $0.maximum - $0.minimum }
        for slot in line.indices.sorted(by: { growth[$0] < growth[$1] }) {
            let added = min(spare, growth[slot])
            widths[slot] += added
            spare -= added
        }
        var x = pinned || leading ? 0 : spare
        var placed: [Placement] = []
        for slot in line.indices {
            let size = subviews[line[slot].index].sizeThatFits(ProposedViewSize(width: widths[slot], height: nil))
            placed.append(Placement(index: line[slot].index, x: x, size: CGSize(width: widths[slot], height: size.height)))
            x += widths[slot] + spacing + (pinned && slot == 0 ? spare : 0)
        }
        return placed
    }
}
