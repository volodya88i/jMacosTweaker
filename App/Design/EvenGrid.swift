import Core
import SwiftUI

/// Tiles in equal rows that always reach the right edge. `LazyVGrid` with adaptive columns leaves empty columns in a wide
/// window and a lone tile on a second row in a narrow one. Tiles in a row get the height of its tallest one.
/// When the width calls for other rows, the tiles glide to their new places. The size comes from the window or the sidebar,
/// outside any SwiftUI animation, so without this they would jump there in one frame.
struct EvenGrid<Content: View>: View {
    /// The narrowest a tile may get before the grid takes fewer columns.
    var minimum: CGFloat
    var spacing: CGFloat = 14
    @ViewBuilder let content: Content

    /// Nil until the first layout, which works it out itself, so nothing moves when a page opens.
    @State private var fitting: Int?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        EvenGridLayout(minimum: minimum, spacing: spacing, fitting: fitting) { content }
            .onGeometryChange(for: Int.self) { [minimum, spacing] in
                EvenGridLayout.fitting(width: $0.size.width, minimum: minimum, spacing: spacing)
            } action: { new in
                withAnimation(fitting == nil || reduceMotion ? nil : .smooth(duration: 0.35)) { fitting = new }
            }
    }
}

private struct EvenGridLayout: Layout {
    let minimum: CGFloat
    let spacing: CGFloat
    let fitting: Int?

    static func fitting(width: CGFloat, minimum: CGFloat, spacing: CGFloat) -> Int {
        Int((width + spacing) / (minimum + spacing))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard !subviews.isEmpty else { return .zero }
        // Without a width to fill, one row at the smallest width.
        let ideal = CGFloat(subviews.count) * (minimum + spacing) - spacing
        let width = proposal.width.map { $0.isFinite ? $0 : ideal } ?? ideal
        let heights = rows(count: subviews.count, width: width).map { height($0, width: width, subviews: subviews) }
        return CGSize(width: width, height: heights.reduce(0, +) + CGFloat(heights.count - 1) * spacing)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for items in rows(count: subviews.count, width: bounds.width) {
            let width = tileWidth(items.count, in: bounds.width)
            let height = height(items, width: bounds.width, subviews: subviews)
            for (column, index) in items.enumerated() {
                subviews[index].place(
                    at: CGPoint(x: bounds.minX + CGFloat(column) * (width + spacing), y: y),
                    proposal: ProposedViewSize(width: width, height: height)
                )
            }
            y += height + spacing
        }
    }

    /// None of its own. Otherwise SwiftUI looks for it in the tiles and lays all of them out once more to ask them.
    func explicitAlignment(of guide: HorizontalAlignment, in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGFloat? { nil }
    func explicitAlignment(of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGFloat? { nil }

    private func rows(count: Int, width: CGFloat) -> [Range<Int>] {
        GridMath.rows(count: count, fitting: fitting ?? Self.fitting(width: width, minimum: minimum, spacing: spacing))
    }

    private func tileWidth(_ count: Int, in width: CGFloat) -> CGFloat {
        max((width - CGFloat(count - 1) * spacing) / CGFloat(count), 0)
    }

    private func height(_ items: Range<Int>, width: CGFloat, subviews: Subviews) -> CGFloat {
        let proposal = ProposedViewSize(width: tileWidth(items.count, in: width), height: nil)
        return items.map { subviews[$0].sizeThatFits(proposal).height }.max() ?? 0
    }
}
