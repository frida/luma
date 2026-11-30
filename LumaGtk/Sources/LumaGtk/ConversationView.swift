import Adw
import CCairo
import CGtk
import Cairo
import Foundation
import Gdk
import Gtk
import LumaCore
import Pango

@MainActor
final class ConversationView {
    let widget = Grid()
    let scroller = ScrolledWindow()

    var onSelectEntry: ([RuntimeEvent.ID]) -> Void {
        get { browser.onSelectEvents }
        set { browser.onSelectEvents = newValue }
    }
    var onSelectStream: (UUID) -> Void {
        get { browser.onSelectStream }
        set { browser.onSelectStream = newValue }
    }
    var onHiddenStreamsChanged: () -> Void {
        get { browser.onHiddenStreamsChanged }
        set { browser.onHiddenStreamsChanged = newValue }
    }
    var onMenu: (RuntimeEvent.ID, WidgetRef, Double, Double) -> Void = { _, _, _, _ in }
    var following: ConversationFollowing {
        get { browser.following }
        set { browser.following = newValue }
    }

    private let canvas = ScrollableCanvas(accessibleRole: .group)
    private let headings = DrawingArea()
    private let ruler = DrawingArea()
    private let corner = Box(orientation: .horizontal, spacing: 0)
    private let overlay = Overlay()
    private let minimap = ConversationMinimapView()
    private let browser: ConversationBrowser
    private var fonts: Fonts
    private var cards: [ConversationEntryID: CardText] = [:]
    private var palette: ConversationPalette?

    init() {
        fonts = Fonts(widget: canvas.widget)
        browser = ConversationBrowser(geometry: Self.measure(fonts, in: canvas.widget))
        corner.add(cssClass: "luma-conversation-corner")
        headings.add(cssClass: "luma-conversation-heading")
        headings.hexpand = true
        ruler.add(cssClass: "luma-conversation-ruler")
        ruler.vexpand = true

        scroller.hexpand = true
        scroller.vexpand = true
        scroller.set(child: canvas.widget)
        overlay.set(child: WidgetRef(scroller))
        overlay.addOverlay(widget: minimap.widget)
        minimap.onPan = { [weak self] point in self?.browser.center(on: point) }
        overlay.hexpand = true
        overlay.vexpand = true

        widget.attach(child: corner, column: 0, row: 0, width: 1, height: 1)
        widget.attach(child: headings, column: 1, row: 0, width: 1, height: 1)
        widget.attach(child: ruler, column: 0, row: 1, width: 1, height: 1)
        widget.attach(child: overlay, column: 1, row: 1, width: 1, height: 1)
        fitMargins()

        canvas.widget.setAccessibleLabel("Conversations")
        canvas.onDraw = { [weak self] snapshot, _, _ in self?.draw(snapshot) }
        canvas.onScrolled = { [weak self] in self?.scrolled() }
        canvas.onStyleChanged = { [weak self] in self?.restyle() }
        canvas.onResized = { [weak self] in
            guard let self else { return }
            self.browser.resized(to: self.viewport)
        }
        headings.setDrawFunc { [weak self] _, ctx, _, height in
            MainActor.assumeIsolated { self?.drawHeadings(ctx, height: Double(height)) }
        }
        ruler.setDrawFunc { [weak self] _, ctx, width, _ in
            MainActor.assumeIsolated { self?.drawRuler(ctx, width: Double(width)) }
        }
        followBrowser()
        followPointer()
        followKeys()
        followHeadings()
    }

    var hiddenStreams: Set<UUID> {
        browser.hiddenStreams
    }

    func open(engine: Engine, filter: EventFilter) {
        browser.open(engine: engine, filter: filter)
    }

    func close() {
        browser.close()
        cards.removeAll()
    }

    func show(filter: EventFilter) {
        browser.show(filter: filter)
    }

    func showHiddenStreams() {
        browser.showHiddenStreams()
    }

    func show(selection events: [RuntimeEvent.ID], reveal: Bool) {
        browser.show(selection: events, revealing: reveal ? .centered : .none)
        describeFocus()
        canvas.queueDraw()
    }

    func scrollToNewest() {
        browser.scrollToNewest()
    }

    private var viewport: ConversationFrame {
        let viewport = canvas.viewport
        return ConversationFrame(x: viewport.x, y: viewport.y, width: viewport.width, height: viewport.height)
    }

    private func scrolled() {
        browser.scrolled(to: viewport)
        headings.queueDraw()
        ruler.queueDraw()
        minimap.show(viewport: browser.shownRect)
    }

    private func restyle() {
        fonts = Fonts(widget: canvas.widget)
        browser.geometry = Self.measure(fonts, in: canvas.widget)
        fitMargins()
        palette = nil
        layoutChanged(nil)
    }

    private func fitMargins() {
        headings.setSizeRequest(width: -1, height: Int(browser.geometry.heading))
        ruler.setSizeRequest(width: Int(browser.geometry.ruler), height: -1)
    }

    private func followBrowser() {
        browser.onLayoutChanged = { [weak self] change in self?.layoutChanged(change) }
        browser.onMinimapChanged = { [weak self] in self?.refreshMinimap() }
        browser.onScroll = { [weak self] scroll in self?.canvas.scroll(toX: scroll.x, y: scroll.y) }
    }

    private func layoutChanged(_ change: ConversationLayoutChange?) {
        if change?.isReset ?? true {
            cards.removeAll()
        }
        for id in change?.revised ?? [] {
            cards[id] = nil
        }
        let size = browser.contentSize
        canvas.setContentSize(width: size.width, height: size.height)
        canvas.queueDraw()
        ruler.queueDraw()
        if change?.columnsChanged ?? true {
            headings.queueDraw()
        }
    }

    private func refreshMinimap() {
        guard let layout = browser.layout, let size = browser.minimapSize else {
            minimap.widget.visible = false
            return
        }
        minimap.show(layout.minimap, size: size, palette: ensurePalette())
        minimap.show(viewport: browser.shownRect)
    }

    private func draw(_ snapshot: UnsafeMutablePointer<GtkSnapshot>) {
        let palette = ensurePalette()
        let viewport = browser.viewport
        gtk_snapshot_save(snapshot)
        var origin = graphene_point_t(x: Float(-viewport.x), y: Float(-viewport.y))
        gtk_snapshot_translate(snapshot, &origin)
        for backdrop in browser.backdrop(palette: palette) {
            fill(snapshot, backdrop)
        }
        let items = browser.visibleItems
        for item in items {
            drawCard(item, snapshot, palette: palette)
        }
        for link in browser.links(palette: palette) {
            fill(snapshot, link)
        }
        gtk_snapshot_restore(snapshot)
        prune(keeping: items)
        browser.drew()
    }

    private func drawCard(_ item: ConversationItem, _ snapshot: UnsafeMutablePointer<GtkSnapshot>, palette: ConversationPalette) {
        let look = browser.look(of: item, palette: palette)
        guard let card = card(for: item, look: look) else { return }
        var bounds = rect(look.frame)
        var rounded = GskRoundedRect()
        gsk_rounded_rect_init_from_rect(&rounded, &bounds, Float(ConversationGeometry.cornerRadius))
        gtk_snapshot_push_rounded_clip(snapshot, &rounded)
        for fill in look.fills {
            self.fill(snapshot, fill)
        }
        gtk_snapshot_pop(snapshot)
        let widths = [Float](repeating: Float(look.outline.width), count: 4)
        let colors = [GdkRGBA](repeating: GdkRGBA(look.outline.color), count: 4)
        gtk_snapshot_append_border(snapshot, &rounded, widths, colors)
        for row in card.rows {
            drawRow(row, snapshot, x: look.textLeft, y: look.top(ofLine: row.line), palette: palette, tone: look.tone)
        }
    }

    private func drawRow(
        _ row: CardText.Row, _ snapshot: UnsafeMutablePointer<GtkSnapshot>, x: Double, y: Double, palette: ConversationPalette,
        tone: ConversationColor
    ) {
        let line = browser.geometry.line
        let ink = palette.ink(row.ink, tone: tone)
        if case .source = row.ink {
            let padding = ConversationGeometry.badgePadding
            var badge = rect(ConversationFrame(x: x + row.x - padding, y: y + 2, width: row.text.width + 2 * padding, height: line - 4))
            var rounded = GskRoundedRect()
            gsk_rounded_rect_init_from_rect(&rounded, &badge, Float(ConversationGeometry.badgeRadius))
            gtk_snapshot_push_rounded_clip(snapshot, &rounded)
            gtk_snapshot_append_color(snapshot, [GdkRGBA(ink.with(alpha: EventPalette.sourceBadgeAlpha))], &badge)
            gtk_snapshot_pop(snapshot)
        }
        var color = GdkRGBA(ink)
        gtk_snapshot_save(snapshot)
        var origin = graphene_point_t(x: Float(x + row.x), y: Float(y + (line - row.text.height) / 2))
        gtk_snapshot_translate(snapshot, &origin)
        gtk_snapshot_append_layout(snapshot, row.text.layout, &color)
        gtk_snapshot_restore(snapshot)
    }

    private func fill(_ snapshot: UnsafeMutablePointer<GtkSnapshot>, _ fill: ConversationFill) {
        var bounds = rect(fill.frame)
        var color = GdkRGBA(fill.color)
        gtk_snapshot_append_color(snapshot, &color, &bounds)
    }

    private func rect(_ frame: ConversationFrame) -> graphene_rect_t {
        graphene_rect_t(
            origin: graphene_point_t(x: Float(frame.x), y: Float(frame.y)),
            size: graphene_size_t(width: Float(frame.width), height: Float(frame.height)))
    }

    private func prune(keeping items: [ConversationItem]) {
        guard cards.count > items.count * 3 + 64 else { return }
        let kept = Set(items.map(\.id))
        cards = cards.filter { kept.contains($0.key) }
    }

    private func card(for item: ConversationItem, look: ConversationCardLook) -> CardText? {
        if let card = cards[item.id], card.lines == item.lines, card.width == look.textWidth {
            return card
        }
        guard let face = browser.face(of: item) else { return nil }
        let card = CardText(face: face, width: look.textWidth, typesetter: typesetter)
        cards[item.id] = card
        return card
    }

    private var typesetter: Typesetter {
        Typesetter(widget: canvas.widget, fonts: fonts)
    }

    private func drawHeadings(_ ctx: Cairo.ContextRef, height: Double) {
        let palette = ensurePalette()
        for heading in browser.headings {
            if heading.isHovered {
                ctx.setSource(palette.text.with(alpha: 0.06))
                cairo_rectangle(ctx._ptr, heading.x, 0, heading.width, height)
                ctx.fill()
            }
            if let labelWidth = heading.labelWidth {
                drawLabel(of: heading.stream, ctx, x: heading.labelX, width: labelWidth, height: height, palette: palette)
            }
            if heading.isCloserHovered {
                ctx.setSource(palette.text.with(alpha: 0.12))
                cairo_arc(ctx._ptr, heading.closerCenter, height / 2, heading.closerRadius, 0, 2 * .pi)
                ctx.fill()
            }
            let glyph = typesetter.text(ConversationGeometry.closerGlyph, font: .regular)
            ctx.setSource(palette.dim)
            cairo_move_to(ctx._ptr, heading.closerCenter - glyph.width / 2, height / 2 - glyph.height / 2)
            pango_cairo_show_layout(ctx._ptr, glyph.layout)
        }
    }

    private func drawLabel(
        of stream: ConversationStream, _ ctx: Cairo.ContextRef, x: Double, width: Double, height: Double, palette: ConversationPalette
    ) {
        let label = typesetter.text(stream.label, font: .bold, width: width)
        let caption = stream.caption.map { typesetter.text($0, font: .small, width: width) }
        var y = (height - label.height - (caption?.height ?? 0)) / 2
        ctx.setSource(stream.isOpen ? palette.text : palette.dim)
        cairo_move_to(ctx._ptr, x, y)
        pango_cairo_show_layout(ctx._ptr, label.layout)
        guard let caption else { return }
        y += label.height
        ctx.setSource(palette.dim)
        cairo_move_to(ctx._ptr, x, y)
        pango_cairo_show_layout(ctx._ptr, caption.layout)
    }

    private func drawRuler(_ ctx: Cairo.ContextRef, width: Double) {
        let palette = ensurePalette()
        let geometry = browser.geometry
        for label in browser.rulerLabels {
            let text = typesetter.text(label.text, font: .monospaceSmall)
            ctx.setSource(label.precision == .full ? palette.text : palette.dim)
            cairo_move_to(ctx._ptr, width - text.width - geometry.inset, label.y + (geometry.line - text.height) / 2)
            pango_cairo_show_layout(ctx._ptr, text.layout)
        }
    }

    private func followPointer() {
        let click = GestureClick()
        click.onPressed { [weak self] _, presses, x, y in
            MainActor.assumeIsolated { self?.press(presses, x: x, y: y) }
        }
        canvas.widget.add(controller: click)
        let motion = EventControllerMotion()
        motion.onMotion { [weak self] _, x, y in
            MainActor.assumeIsolated { self?.hover(at: (x, y)) }
        }
        motion.onLeave { [weak self] _ in
            MainActor.assumeIsolated { self?.hover(at: nil) }
        }
        canvas.widget.add(controller: motion)
        ContextMenu.attach(to: Widget(retaining: canvas.widget.widget_ptr), anchor: Widget(retaining: canvas.widget.widget_ptr)) {
            [weak self] x, y in
            self?.presentMenu(x: x, y: y)
        }
    }

    private func press(_ presses: Int, x: Double, y: Double) {
        _ = canvas.widget.grabFocus()
        browser.press(at: x, y, clicks: presses == 2 ? .double : .single)
        describeFocus()
        canvas.queueDraw()
    }

    private func hover(at location: (x: Double, y: Double)?) {
        if browser.hover(at: location) == .needed {
            canvas.queueDraw()
        }
    }

    private func presentMenu(x: Double, y: Double) {
        guard let event = browser.menuEvent(at: x, y) else { return }
        describeFocus()
        canvas.queueDraw()
        onMenu(event, canvas.widget, x, y)
    }

    private func describeFocus() {
        guard let description = browser.focusDescription else { return }
        canvas.widget.setAccessibleDescription(description)
    }

    private func followKeys() {
        let keys = EventControllerKey()
        keys.onKeyPressed { [weak self] _, keyval, _, _ in
            MainActor.assumeIsolated { self?.press(key: Int32(keyval)) ?? false }
        }
        canvas.widget.add(controller: keys)
    }

    private func press(key: Int32) -> Bool {
        guard let key = Self.conversationKey(key), browser.press(key) == .handled else { return false }
        describeFocus()
        canvas.queueDraw()
        return true
    }

    private static func conversationKey(_ key: Int32) -> ConversationKey? {
        switch key {
        case Gdk.keyUp: return .arrow(.up)
        case Gdk.keyDown: return .arrow(.down)
        case Gdk.keyLeft: return .arrow(.left)
        case Gdk.keyRight: return .arrow(.right)
        case Gdk.keyReturn, Gdk.keyKPEnter, Gdk.keyISOEnter: return .activate
        default: return nil
        }
    }

    private func followHeadings() {
        let click = GestureClick()
        click.onPressed { [weak self] _, _, x, _ in
            MainActor.assumeIsolated { self?.pressHeading(at: x) }
        }
        headings.add(controller: click)
        let motion = EventControllerMotion()
        motion.onMotion { [weak self] _, x, _ in
            MainActor.assumeIsolated { self?.hoverHeading(at: x) }
        }
        motion.onLeave { [weak self] _ in
            MainActor.assumeIsolated { self?.hoverHeading(at: nil) }
        }
        headings.add(controller: motion)
    }

    private func pressHeading(at x: Double) {
        browser.pressHeading(at: x)
        headings.queueDraw()
    }

    private func hoverHeading(at x: Double?) {
        if browser.hoverHeading(at: x) == .needed {
            headings.queueDraw()
        }
    }

    private static func measure(_ fonts: Fonts, in widget: WidgetRef) -> ConversationGeometry {
        let typesetter = Typesetter(widget: widget, fonts: fonts)
        return ConversationGeometry(
            textHeight: max(typesetter.text("Ag", font: .regular).height, typesetter.text("Ag", font: .monospace).height),
            digitWidth: typesetter.text(String(repeating: "0", count: 10), font: .monospace).width / 10,
            rulerTextWidth: typesetter.text(ConversationGeometry.rulerSample, font: .monospaceSmall).width,
            captionHeight: typesetter.text("Ag", font: .small).height)
    }

    private func ensurePalette() -> ConversationPalette {
        if let palette {
            return palette
        }
        var foreground = GdkRGBA()
        gtk_widget_get_color(canvas.widget.widget_ptr, &foreground)
        let styleManager = Adw.StyleManager.getDefault()!
        let accent = styleManager.getAccentColorRgba()!
        defer { gdk_rgba_free(accent.rgba_ptr) }
        let palette = ConversationPalette(
            foreground: ConversationColor(foreground), accent: ConversationColor(accent.rgba_ptr.pointee),
            appearance: styleManager.dark ? .dark : .light)
        self.palette = palette
        return palette
    }
}

private final class CardText {
    let lines: ConversationCardLines
    let width: Double
    let rows: [Row]

    struct Row {
        let text: TypesetText
        let line: Int
        let x: Double
        let ink: ConversationInk
    }

    @MainActor
    init(face: ConversationCardFace, width: Double, typesetter: Typesetter) {
        lines = face.lines
        self.width = width
        var rows: [Row] = []
        for row in face.rows {
            let x: Double
            switch row.placement {
            case .leading(let offset): x = offset
            case .following(let spacing): x = rows.last.map { $0.x + $0.text.width + spacing } ?? 0
            }
            let text = typesetter.text(row.whole, font: row.font, width: max(width - x, 0), boldPrefix: row.lead.utf8.count)
            rows.append(Row(text: text, line: row.line, x: x, ink: row.ink))
        }
        self.rows = rows
    }
}

private final class TypesetText {
    let layout: UnsafeMutablePointer<PangoLayout>
    let width: Double
    let height: Double

    init(layout: UnsafeMutablePointer<PangoLayout>) {
        self.layout = layout
        var measuredWidth: gint = 0
        var measuredHeight: gint = 0
        pango_layout_get_pixel_size(layout, &measuredWidth, &measuredHeight)
        width = Double(measuredWidth)
        height = Double(measuredHeight)
    }

    deinit {
        g_object_unref(layout)
    }
}

@MainActor
private struct Typesetter {
    let widget: WidgetRef
    let fonts: Fonts

    func text(_ text: String, font: ConversationFont, width: Double? = nil, boldPrefix: Int = 0) -> TypesetText {
        let layout = gtk_widget_create_pango_layout(widget.widget_ptr, text)!
        pango_layout_set_font_description(layout, fonts.description(of: font))
        pango_layout_set_single_paragraph_mode(layout, 1)
        if let width {
            pango_layout_set_ellipsize(layout, EllipsizeMode.end.value)
            pango_layout_set_width(layout, gint(width * Double(PANGO_SCALE)))
        }
        if boldPrefix > 0 {
            let attributes = pango_attr_list_new()
            let weight = pango_attr_weight_new(Weight.bold.value)!
            weight.pointee.start_index = 0
            weight.pointee.end_index = guint(boldPrefix)
            pango_attr_list_insert(attributes, weight)
            pango_layout_set_attributes(layout, attributes)
            pango_attr_list_unref(attributes)
        }
        return TypesetText(layout: layout)
    }
}

private typealias FontDescription = UnsafeMutablePointer<PangoFontDescription>

private final class Fonts {
    let regular: FontDescription
    let bold: FontDescription
    let italic: FontDescription
    let small: FontDescription
    let monospace: FontDescription
    let monospaceSmall: FontDescription

    @MainActor
    init(widget: WidgetRef) {
        let base = pango_context_get_font_description(gtk_widget_get_pango_context(widget.widget_ptr))!
        regular = pango_font_description_copy(base)
        bold = pango_font_description_copy(base)
        pango_font_description_set_weight(bold, Weight.bold.value)
        italic = pango_font_description_copy(base)
        pango_font_description_set_style(italic, Pango.Style.italic.value)
        small = pango_font_description_copy(base)
        pango_font_description_set_size(small, gint(Double(pango_font_description_get_size(base)) * 0.82))
        monospace = pango_font_description_copy(base)
        pango_font_description_set_family(monospace, "monospace")
        monospaceSmall = pango_font_description_copy(small)
        pango_font_description_set_family(monospaceSmall, "monospace")
    }

    deinit {
        for font in [regular, bold, italic, small, monospace, monospaceSmall] {
            pango_font_description_free(font)
        }
    }

    func description(of font: ConversationFont) -> FontDescription {
        switch font {
        case .regular: return regular
        case .bold: return bold
        case .italic: return italic
        case .small: return small
        case .monospace: return monospace
        case .monospaceSmall: return monospaceSmall
        }
    }
}

extension GdkRGBA {
    init(_ color: ConversationColor) {
        self.init(red: Float(color.red), green: Float(color.green), blue: Float(color.blue), alpha: Float(color.alpha))
    }
}

extension ConversationColor {
    init(_ color: GdkRGBA) {
        self.init(red: Double(color.red), green: Double(color.green), blue: Double(color.blue), alpha: Double(color.alpha))
    }
}

extension Cairo.ContextRef {
    func setSource(_ color: ConversationColor) {
        setSource(red: color.red, green: color.green, blue: color.blue, alpha: color.alpha)
    }
}
