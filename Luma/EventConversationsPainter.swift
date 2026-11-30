import CoreText
import LumaCore
import SwiftUI

@MainActor
final class EventConversationsPainter {
    let browser: ConversationBrowser
    var palette: ConversationPalette
    private var cards: [ConversationEntryID: TypesetCard] = [:]

    init(browser: ConversationBrowser, palette: ConversationPalette) {
        self.browser = browser
        self.palette = palette
    }

    func forget(_ change: ConversationLayoutChange?) {
        if change?.isReset ?? true {
            cards.removeAll()
        }
        for id in change?.revised ?? [] {
            cards[id] = nil
        }
    }

    func drawCards(in context: CGContext) {
        let viewport = browser.viewport
        context.saveGState()
        context.translateBy(x: -viewport.x, y: -viewport.y)
        for backdrop in browser.backdrop(palette: palette) {
            fill(backdrop, in: context)
        }
        let items = browser.visibleItems
        for item in items {
            drawCard(item, in: context)
        }
        for link in browser.links(palette: palette) {
            fill(link, in: context)
        }
        context.restoreGState()
        prune(keeping: items)
        browser.drew()
    }

    private func drawCard(_ item: ConversationItem, in context: CGContext) {
        let look = browser.look(of: item, palette: palette)
        guard let card = card(for: item, look: look) else { return }
        let frame = CGRect(look.frame)
        let outline = CGPath(
            roundedRect: frame, cornerWidth: ConversationGeometry.cornerRadius, cornerHeight: ConversationGeometry.cornerRadius,
            transform: nil)
        context.saveGState()
        context.addPath(outline)
        context.clip()
        for fill in look.fills {
            self.fill(fill, in: context)
        }
        context.restoreGState()
        let inset = look.outline.width / 2
        context.addPath(
            CGPath(
                roundedRect: frame.insetBy(dx: inset, dy: inset), cornerWidth: ConversationGeometry.cornerRadius - inset,
                cornerHeight: ConversationGeometry.cornerRadius - inset, transform: nil))
        context.setStrokeColor(look.outline.color.cgColor)
        context.setLineWidth(look.outline.width)
        context.strokePath()
        for row in card.rows {
            drawRow(row, at: CGPoint(x: look.textLeft, y: look.top(ofLine: row.line)), tone: look.tone, in: context)
        }
    }

    private func drawRow(_ row: TypesetCard.Row, at origin: CGPoint, tone: ConversationColor, in context: CGContext) {
        let line = browser.geometry.line
        let ink = palette.ink(row.ink, tone: tone)
        if case .source = row.ink {
            let padding = ConversationGeometry.badgePadding
            let badge = CGRect(x: origin.x + row.x - padding, y: origin.y + 2, width: row.text.width + 2 * padding, height: line - 4)
            context.addPath(
                CGPath(
                    roundedRect: badge, cornerWidth: ConversationGeometry.badgeRadius, cornerHeight: ConversationGeometry.badgeRadius,
                    transform: nil))
            context.setFillColor(ink.with(alpha: EventPalette.sourceBadgeAlpha).cgColor)
            context.fillPath()
        }
        row.text.draw(at: CGPoint(x: origin.x + row.x, y: origin.y), lineHeight: line, color: ink, in: context)
    }

    private func fill(_ fill: ConversationFill, in context: CGContext) {
        context.setFillColor(fill.color.cgColor)
        context.fill(CGRect(fill.frame))
    }

    private func prune(keeping items: [ConversationItem]) {
        guard cards.count > items.count * 3 + 64 else { return }
        let kept = Set(items.map(\.id))
        cards = cards.filter { kept.contains($0.key) }
    }

    private func card(for item: ConversationItem, look: ConversationCardLook) -> TypesetCard? {
        if let card = cards[item.id], card.lines == item.lines, card.width == look.textWidth {
            return card
        }
        guard let face = browser.face(of: item) else { return nil }
        let card = TypesetCard(face: face, width: look.textWidth)
        cards[item.id] = card
        return card
    }

    func drawHeadings(in context: CGContext, size: CGSize) {
        fillMargin(in: context, size: size, rule: CGRect(x: 0, y: size.height - 1, width: size.width, height: 1))
        for heading in browser.headings {
            if heading.isHovered {
                context.setFillColor(palette.text.with(alpha: 0.06).cgColor)
                context.fill(CGRect(x: heading.x, y: 0, width: heading.width, height: size.height))
            }
            if let labelWidth = heading.labelWidth {
                drawLabel(of: heading.stream, at: heading.labelX, width: labelWidth, height: size.height, in: context)
            }
            if heading.isCloserHovered {
                context.setFillColor(palette.text.with(alpha: 0.12).cgColor)
                context.fillEllipse(
                    in: CGRect(
                        x: heading.closerCenter - heading.closerRadius, y: size.height / 2 - heading.closerRadius,
                        width: 2 * heading.closerRadius, height: 2 * heading.closerRadius))
            }
            let glyph = TypesetText(ConversationGeometry.closerGlyph, font: .regular)
            glyph.draw(
                at: CGPoint(x: heading.closerCenter - glyph.width / 2, y: size.height / 2 - glyph.height / 2), lineHeight: glyph.height,
                color: palette.dim, in: context)
        }
    }

    private func drawLabel(of stream: ConversationStream, at x: Double, width: Double, height: Double, in context: CGContext) {
        let label = TypesetText(stream.label, font: .bold, width: width)
        let caption = stream.caption.map { TypesetText($0, font: .small, width: width) }
        let top = (height - label.height - (caption?.height ?? 0)) / 2
        label.draw(at: CGPoint(x: x, y: top), lineHeight: label.height, color: stream.isOpen ? palette.text : palette.dim, in: context)
        guard let caption else { return }
        caption.draw(at: CGPoint(x: x, y: top + label.height), lineHeight: caption.height, color: palette.dim, in: context)
    }

    func drawRuler(in context: CGContext, size: CGSize) {
        fillMargin(in: context, size: size, rule: CGRect(x: size.width - 1, y: 0, width: 1, height: size.height))
        let geometry = browser.geometry
        for label in browser.rulerLabels {
            let text = TypesetText(label.text, font: .monospaceSmall)
            text.draw(
                at: CGPoint(x: size.width - text.width - geometry.inset, y: label.y), lineHeight: geometry.line,
                color: label.precision == .full ? palette.text : palette.dim, in: context)
        }
    }

    func drawCorner(in context: CGContext, size: CGSize) {
        fillMargin(in: context, size: size, rule: CGRect(x: 0, y: size.height - 1, width: size.width, height: 1))
        context.fill(CGRect(x: size.width - 1, y: 0, width: 1, height: size.height))
    }

    private func fillMargin(in context: CGContext, size: CGSize, rule: CGRect) {
        context.setFillColor(palette.margin.cgColor)
        context.fill(CGRect(origin: .zero, size: size))
        context.setFillColor(palette.rule.cgColor)
        context.fill(rule)
    }

    func drawMinimap(_ map: ConversationMinimap, in context: CGContext, size: CGSize) {
        let room = ConversationSize(width: size.width, height: size.height)
        for fill in map.cardFills(in: room, palette: palette) {
            self.fill(fill, in: context)
        }
    }
}

@MainActor
private final class TypesetCard {
    let lines: ConversationCardLines
    let width: Double
    let rows: [Row]

    struct Row {
        let text: TypesetText
        let line: Int
        let x: Double
        let ink: ConversationInk
    }

    init(face: ConversationCardFace, width: Double) {
        lines = face.lines
        self.width = width
        var rows: [Row] = []
        for row in face.rows {
            let x: Double
            switch row.placement {
            case .leading(let offset): x = offset
            case .following(let spacing): x = rows.last.map { $0.x + $0.text.width + spacing } ?? 0
            }
            let text = TypesetText(row.whole, font: row.font, width: max(width - x, 0), boldLead: row.lead.utf16.count)
            rows.append(Row(text: text, line: row.line, x: x, ink: row.ink))
        }
        self.rows = rows
    }
}

@MainActor
struct TypesetText {
    let line: CTLine
    let width: Double
    let ascent: Double
    let descent: Double

    init(_ text: String, font: ConversationFont, width: Double? = nil, boldLead: Int = 0) {
        let fonts = ConversationFonts.shared
        let attributed = NSMutableAttributedString(
            string: text,
            attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): fonts.font(font),
                NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true,
            ])
        if boldLead > 0 {
            attributed.addAttribute(
                NSAttributedString.Key(kCTFontAttributeName as String), value: fonts.emphasized(font), range: NSRange(location: 0, length: boldLead))
        }
        let whole = CTLineCreateWithAttributedString(attributed)
        if let width, CTLineGetTypographicBounds(whole, nil, nil, nil) > width {
            let ellipsis = CTLineCreateWithAttributedString(
                NSAttributedString(string: "\u{2026}", attributes: attributed.attributes(at: attributed.length - 1, effectiveRange: nil)))
            line = CTLineCreateTruncatedLine(whole, width, .end, ellipsis) ?? ellipsis
        } else {
            line = whole
        }
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        self.width = CTLineGetTypographicBounds(line, &ascent, &descent, nil)
        self.ascent = ascent
        self.descent = descent
    }

    var height: Double {
        ascent + descent
    }

    func draw(at origin: CGPoint, lineHeight: Double, color: ConversationColor, in context: CGContext) {
        context.saveGState()
        context.setFillColor(color.cgColor)
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        context.textPosition = CGPoint(x: origin.x, y: origin.y + (lineHeight - height) / 2 + ascent)
        CTLineDraw(line, context)
        context.restoreGState()
    }
}

@MainActor
struct ConversationFonts {
    static let shared = ConversationFonts()

    let regular: CTFont
    let bold: CTFont
    let italic: CTFont
    let small: CTFont
    let monospace: CTFont
    let monospaceSmall: CTFont

    private init() {
        let size = Self.baseSize
        regular = CTFontCreateUIFontForLanguage(.system, size, nil)!
        bold = CTFontCreateCopyWithSymbolicTraits(regular, size, nil, .traitBold, .traitBold)!
        italic = CTFontCreateCopyWithSymbolicTraits(regular, size, nil, .traitItalic, .traitItalic)!
        small = CTFontCreateCopyWithAttributes(regular, size * Self.smallScale, nil, nil)
        monospace = PlatformFont.monospacedSystemFont(ofSize: size, weight: .regular) as CTFont
        monospaceSmall = PlatformFont.monospacedSystemFont(ofSize: size * Self.smallScale, weight: .regular) as CTFont
    }

    private static var baseSize: CGFloat {
        #if os(macOS)
            NSFont.systemFontSize
        #else
            UIFont.preferredFont(forTextStyle: .subheadline).pointSize
        #endif
    }

    private static let smallScale: CGFloat = 0.82

    func font(_ font: ConversationFont) -> CTFont {
        switch font {
        case .regular: regular
        case .bold: bold
        case .italic: italic
        case .small: small
        case .monospace: monospace
        case .monospaceSmall: monospaceSmall
        }
    }

    func emphasized(_ font: ConversationFont) -> CTFont {
        CTFontCreateCopyWithSymbolicTraits(self.font(font), 0, nil, .traitBold, .traitBold) ?? bold
    }

    var geometry: ConversationGeometry {
        ConversationGeometry(
            textHeight: max(TypesetText("Ag", font: .regular).height, TypesetText("Ag", font: .monospace).height),
            digitWidth: TypesetText(String(repeating: "0", count: 10), font: .monospace).width / 10,
            rulerTextWidth: TypesetText(ConversationGeometry.rulerSample, font: .monospaceSmall).width,
            captionHeight: TypesetText("Ag", font: .small).height)
    }
}

extension ConversationColor {
    var cgColor: CGColor {
        CGColor(srgbRed: red, green: green, blue: blue, alpha: alpha)
    }
}

extension CGRect {
    init(_ frame: ConversationFrame) {
        self.init(x: frame.x, y: frame.y, width: frame.width, height: frame.height)
    }
}
