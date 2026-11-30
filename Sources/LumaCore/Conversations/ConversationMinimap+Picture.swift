import Foundation

extension ConversationMinimap {
    public func size(fitting room: ConversationSize) -> ConversationSize? {
        extent.map { extent in
            ConversationSize(
                width: min(extent.width * Self.columnWidth, Self.maximumWidth, max(room.width * Self.share, Self.minimumSide)),
                height: min(extent.height * Self.pixelsPerLine, max(room.height * Self.share, Self.minimumSide)).rounded(.up))
        }
    }

    public static let margin = 12.0

    private static let columnWidth = 16.0
    private static let maximumWidth = 160.0
    private static let minimumSide = 48.0
    private static let pixelsPerLine = 1.0
    private static let share = 0.3

    public func cardFills(in size: ConversationSize, palette: ConversationPalette) -> [ConversationFill] {
        guard let scale = scale(in: size) else { return [] }
        let inset = min(scale.x * 0.15, 2)
        return ConversationTone.allCases.flatMap { tone in
            let color = palette.tone(tone).with(alpha: 0.85)
            return cards.filter { $0.tone == tone }.map { card in
                let span: (x: Double, width: Double)
                switch card.span {
                case .column(let column): span = (Double(column) * scale.x, scale.x)
                case .allColumns: span = (0, size.width)
                }
                return ConversationFill(
                    frame: ConversationFrame(
                        x: span.x + inset, y: card.y * scale.y, width: span.width - 2 * inset, height: max(card.height * scale.y, 1)),
                    color: color)
            }
        }
    }

    public func frame(showing rect: ConversationRect, in size: ConversationSize) -> ConversationFrame? {
        scale(in: size).map { scale in
            ConversationFrame(
                x: rect.x * scale.x, y: rect.y * scale.y, width: max(rect.width * scale.x, 4), height: max(rect.height * scale.y, 4))
        }
    }

    public func point(at x: Double, _ y: Double, in size: ConversationSize) -> ConversationPoint? {
        extent.map { extent in ConversationPoint(x: x / size.width * extent.width, y: y / size.height * extent.height) }
    }

    private func scale(in size: ConversationSize) -> (x: Double, y: Double)? {
        extent.map { extent in (size.width / extent.width, size.height / extent.height) }
    }
}
