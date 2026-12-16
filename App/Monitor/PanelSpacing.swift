import SwiftUI

/// The menu bar panel's spacing, in one place so every page lines up the same way: the header,
/// the tab strip, the page and the footer start at the same left edge, every card keeps the same
/// distance between its border and what it holds, and cards sit the same distance apart.
enum PanelMetrics {
    /// Left and right edge of the header, the tab strip, the page and the footer.
    static let edge: CGFloat = 16
    /// Between a card's border and its content.
    static let cardPadding: CGFloat = 16
    /// Between two cards on a page. The soft look's raised cards cast a shadow on each side, so
    /// they stand a little further apart to keep the same visible gap.
    @MainActor static var cardSpacing: CGFloat { ThemeStore.shared.isSoft ? 14 : 12 }
    /// Between the title, the chart and the rows inside one card.
    static let contentSpacing: CGFloat = 10
    /// A card's title, whichever header draws it.
    static var titleFont: Font { .mh(size: 13.5, weight: .bold) }
}

extension View {
    /// A section that is a card in every look (charts with range chips, per-app tables): the
    /// panel's card padding on the page's surface.
    func panelSurfaceCard() -> some View {
        padding(PanelMetrics.cardPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .surface(Palette.base)
    }
}
