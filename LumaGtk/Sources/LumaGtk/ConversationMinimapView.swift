import CCairo
import CGtk
import Cairo
import Foundation
import Gtk
import LumaCore

@MainActor
final class ConversationMinimapView {
    let widget = DrawingArea()

    var onPan: (ConversationPoint) -> Void = { _ in }

    private var map: ConversationMinimap?
    private var viewport = ConversationRect(x: 0, y: 0, width: 0, height: 0)
    private var palette: ConversationPalette?
    private var cards: UnsafeMutablePointer<cairo_surface_t>?
    private var cardsKey: CardsKey?
    private var dragOrigin = ConversationPoint(x: 0, y: 0)

    private struct CardsKey: Equatable {
        let version: Int
        let width: Int
        let height: Int
        let scale: Int
    }

    init() {
        widget.add(cssClass: "luma-conversation-minimap")
        widget.halign = .end
        widget.valign = .end
        widget.marginEnd = 12
        widget.marginBottom = 12
        widget.visible = false
        widget.tooltipText = "Click or drag to move around the conversations"
        widget.setAccessibleLabel("Conversation overview")
        widget.setDrawFunc { [weak self] _, ctx, width, height in
            MainActor.assumeIsolated { self?.draw(ctx, width: Double(width), height: Double(height)) }
        }
        followDrags()
    }

    isolated deinit {
        if let cards {
            cairo_surface_destroy(cards)
        }
    }

    func show(_ map: ConversationMinimap, palette: ConversationPalette, room: (width: Double, height: Double)) {
        self.map = map
        self.palette = palette
        let width = min(map.width * Self.columnWidth, Self.maximumWidth, max(room.width * Self.share, Self.minimumSide))
        let height = min(map.height * Self.pixelsPerLine, max(room.height * Self.share, Self.minimumSide))
        widget.setSizeRequest(width: Int(width), height: Int(height.rounded(.up)))
        widget.visible = true
        widget.queueDraw()
    }

    func show(viewport: ConversationRect) {
        guard viewport != self.viewport else { return }
        self.viewport = viewport
        widget.queueDraw()
    }

    private static let columnWidth = 16.0
    private static let maximumWidth = 160.0
    private static let minimumSide = 48.0
    private static let pixelsPerLine = 1.0
    private static let share = 0.3

    private func draw(_ ctx: Cairo.ContextRef, width: Double, height: Double) {
        guard let map, let palette, map.height > 0 else { return }
        let scale = (x: width / map.width, y: height / map.height)
        cairo_set_source_surface(ctx._ptr, cardSurface(map, palette: palette, width: width, height: height, scale: scale), 0, 0)
        cairo_paint(ctx._ptr)
        let frame = (
            x: viewport.x * scale.x, y: viewport.y * scale.y, width: max(viewport.width * scale.x, 4),
            height: max(viewport.height * scale.y, 4)
        )
        ctx.setSource(palette.accent.with(alpha: 0.18))
        cairo_rectangle(ctx._ptr, frame.x, frame.y, frame.width, frame.height)
        cairo_fill_preserve(ctx._ptr)
        ctx.setSource(palette.accent)
        cairo_set_line_width(ctx._ptr, 1.5)
        cairo_stroke(ctx._ptr)
    }

    private func cardSurface(
        _ map: ConversationMinimap, palette: ConversationPalette, width: Double, height: Double, scale: (x: Double, y: Double)
    ) -> UnsafeMutablePointer<cairo_surface_t> {
        let deviceScale = gtk_widget_get_scale_factor(widget.widget_ptr)
        let key = CardsKey(version: map.version, width: Int(width), height: Int(height), scale: Int(deviceScale))
        if let cards, key == cardsKey {
            return cards
        }
        if let cards {
            cairo_surface_destroy(cards)
        }
        let surface = cairo_image_surface_create(CAIRO_FORMAT_ARGB32, gint(width) * deviceScale, gint(height) * deviceScale)!
        cairo_surface_set_device_scale(surface, Double(deviceScale), Double(deviceScale))
        let cr = cairo_create(surface)!
        let inset = min(scale.x * 0.15, 2)
        for tone in ConversationTone.allTones {
            let color = palette.tone(tone)
            cairo_set_source_rgba(cr, Double(color.red), Double(color.green), Double(color.blue), Double(color.alpha) * 0.85)
            for card in map.cards where card.tone == tone {
                let span: (x: Double, width: Double)
                switch card.span {
                case .column(let column): span = (Double(column) * scale.x, scale.x)
                case .allColumns: span = (0, width)
                }
                cairo_rectangle(cr, span.x + inset, card.y * scale.y, span.width - 2 * inset, max(card.height * scale.y, 1))
            }
            cairo_fill(cr)
        }
        cairo_destroy(cr)
        cards = surface
        cardsKey = key
        return surface
    }

    private func followDrags() {
        let drag = GestureDrag()
        drag.onDragBegin { [weak self] _, x, y in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.dragOrigin = ConversationPoint(x: x, y: y)
                self.pan(to: self.dragOrigin)
            }
        }
        drag.onDragUpdate { [weak self] _, dx, dy in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.pan(to: ConversationPoint(x: self.dragOrigin.x + dx, y: self.dragOrigin.y + dy))
            }
        }
        widget.add(controller: drag)
    }

    private func pan(to point: ConversationPoint) {
        guard let map else { return }
        onPan(
            ConversationPoint(
                x: point.x / Double(widget.width) * map.width, y: point.y / Double(widget.height) * map.height))
    }
}

extension ConversationTone {
    fileprivate static let allTones: [ConversationTone] = [.event, .notification, .request, .response, .warning, .error]
}
