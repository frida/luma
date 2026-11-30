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
        widget.marginEnd = Int(ConversationMinimap.margin)
        widget.marginBottom = Int(ConversationMinimap.margin)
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

    func show(_ map: ConversationMinimap, size: ConversationSize, palette: ConversationPalette) {
        self.map = map
        self.palette = palette
        widget.setSizeRequest(width: Int(size.width), height: Int(size.height))
        widget.visible = true
        widget.queueDraw()
    }

    func show(viewport: ConversationRect) {
        guard viewport != self.viewport else { return }
        self.viewport = viewport
        widget.queueDraw()
    }

    private func draw(_ ctx: Cairo.ContextRef, width: Double, height: Double) {
        guard let map, let palette, map.height > 0 else { return }
        let size = ConversationSize(width: width, height: height)
        cairo_set_source_surface(ctx._ptr, cardSurface(map, palette: palette, size: size), 0, 0)
        cairo_paint(ctx._ptr)
        let frame = map.frame(showing: viewport, in: size)
        ctx.setSource(palette.accent.with(alpha: 0.18))
        cairo_rectangle(ctx._ptr, frame.x, frame.y, frame.width, frame.height)
        cairo_fill_preserve(ctx._ptr)
        ctx.setSource(palette.accent)
        cairo_set_line_width(ctx._ptr, 1.5)
        cairo_stroke(ctx._ptr)
    }

    private func cardSurface(_ map: ConversationMinimap, palette: ConversationPalette, size: ConversationSize)
        -> UnsafeMutablePointer<cairo_surface_t>
    {
        let deviceScale = gtk_widget_get_scale_factor(widget.widget_ptr)
        let key = CardsKey(version: map.version, width: Int(size.width), height: Int(size.height), scale: Int(deviceScale))
        if let cards, key == cardsKey {
            return cards
        }
        if let cards {
            cairo_surface_destroy(cards)
        }
        let surface = cairo_image_surface_create(
            CAIRO_FORMAT_ARGB32, gint(size.width) * deviceScale, gint(size.height) * deviceScale)!
        cairo_surface_set_device_scale(surface, Double(deviceScale), Double(deviceScale))
        let cr = Cairo.ContextRef(cairo_create(surface)!)
        var color: ConversationColor?
        for fill in map.cardFills(in: size, palette: palette) {
            if fill.color != color {
                cr.fill()
                cr.setSource(fill.color)
                color = fill.color
            }
            cairo_rectangle(cr._ptr, fill.frame.x, fill.frame.y, fill.frame.width, fill.frame.height)
        }
        cr.fill()
        cairo_destroy(cr._ptr)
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
        onPan(map.point(at: point.x, point.y, in: ConversationSize(width: Double(widget.width), height: Double(widget.height))))
    }
}
