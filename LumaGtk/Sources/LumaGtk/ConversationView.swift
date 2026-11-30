import Adw
import CCairo
import CGtk
import Cairo
import Foundation
import Gdk
import Gtk
import LumaCore

@MainActor
final class ConversationView {
    let widget = Grid()
    let scroller = ScrolledWindow()

    var onSelectEntry: ([RuntimeEvent.ID]) -> Void = { _ in }
    var onSelectStream: (UUID) -> Void = { _ in }
    var onHiddenStreamsChanged: () -> Void = {}
    var onMenu: (RuntimeEvent.ID, WidgetRef, Double, Double) -> Void = { _, _, _, _ in }
    var following = Following.newest

    private let canvas = ScrollableCanvas(accessibleRole: GTK_ACCESSIBLE_ROLE_GROUP)
    private let headings = DrawingArea()
    private let ruler = DrawingArea()
    private let corner = Box(orientation: .horizontal, spacing: 0)
    private let overlay = Overlay()
    private let minimap = ConversationMinimapView()
    private weak var engine: Engine?
    private var layout: ConversationLayout?
    private var filter = EventFilter()
    private(set) var hiddenStreams: Set<UUID> = []
    private var cards: [ConversationEntryID: CardText] = [:]
    private var selectedEvents: Set<RuntimeEvent.ID> = []
    private var selected: Set<ConversationEntryID> = []
    private var focused: ConversationEntryID?
    private var hovered: ConversationEntryID?
    private var revealing: (id: ConversationEntryID, placement: Placement)?
    private var minimapRefresh: Task<Void, Never>?
    private var hoveredHeading: HeadingSpot?
    private var sizes: Sizes?
    private var palette: ConversationPalette?

    enum Following {
        case newest
        case reader
    }

    init() {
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
        minimap.onPan = { [weak self] point in self?.center(on: point) }
        overlay.hexpand = true
        overlay.vexpand = true

        widget.attach(child: corner, column: 0, row: 0, width: 1, height: 1)
        widget.attach(child: headings, column: 1, row: 0, width: 1, height: 1)
        widget.attach(child: ruler, column: 0, row: 1, width: 1, height: 1)
        widget.attach(child: overlay, column: 1, row: 1, width: 1, height: 1)

        canvas.widget.setAccessibleLabel("Conversations")
        canvas.onDraw = { [weak self] snapshot, width, height in self?.draw(snapshot, width: width, height: height) }
        canvas.onScrolled = { [weak self] in
            self?.headings.queueDraw()
            self?.ruler.queueDraw()
            self?.showViewportInMinimap()
        }
        canvas.onStyleChanged = { [weak self] in self?.restyle() }
        canvas.onResized = { [weak self] in
            guard let self else { return }
            self.refreshMinimap()
            if let revealing = self.revealing {
                self.reveal(revealing.id, revealing.placement)
            } else if self.following == .newest {
                self.scrollToNewest()
            }
        }
        headings.setDrawFunc { [weak self] _, ctx, width, height in
            MainActor.assumeIsolated { self?.drawHeadings(ctx, width: Double(width), height: Double(height)) }
        }
        ruler.setDrawFunc { [weak self] _, ctx, width, height in
            MainActor.assumeIsolated { self?.drawRuler(ctx, width: Double(width), height: Double(height)) }
        }
        followPointer()
        followKeys()
        followHeadings()
    }

    func open(engine: Engine, filter: EventFilter) {
        self.engine = engine
        self.filter = filter
        guard layout == nil else { return admit() }
        let layout = ConversationLayout(log: engine.eventLog.conversations, admission: admission, metrics: Self.layoutMetrics)
        layout.onChange = { [weak self] change in self?.layoutChanged(change) }
        self.layout = layout
        layoutChanged(nil)
    }

    func close() {
        layout = nil
        cards.removeAll()
        focused = nil
        hovered = nil
    }

    func show(filter: EventFilter) {
        self.filter = filter
        admit()
    }

    func hide(stream: UUID) {
        hiddenStreams.insert(stream)
        admit()
        onHiddenStreamsChanged()
    }

    func showHiddenStreams() {
        hiddenStreams.removeAll()
        admit()
        onHiddenStreamsChanged()
    }

    func show(selection events: [RuntimeEvent.ID], reveal: Bool) {
        selectedEvents = Set(events)
        refreshSelection()
        guard let layout else { return }
        if focused.map({ !selected.contains($0) }) ?? true {
            focused = events.lazy.compactMap { layout.items(holding: $0).first?.id }.first
            describeFocus()
        }
        if reveal, let focused {
            revealing = (focused, .centered)
            self.reveal(focused, .centered)
        }
        canvas.queueDraw()
    }

    func scrollToNewest() {
        guard let layout, let sizes = ensureSizes(), let vadjustment = canvas.vadjustment else { return }
        let newest = layout.items(in: ConversationRect(x: 0, y: layout.height - 1, width: Double(layout.columns.count), height: 1))
            .max { $0.rect.y + $0.rect.height < $1.rect.y + $1.rect.height }
        let viewport = canvas.viewport
        let x = newest.map { item in
            let left = sizes.x(of: item.rect.x)
            return min(max(viewport.x, left + sizes.column + sizes.gap - viewport.width), left - sizes.gap)
        }
        canvas.scroll(toX: x, y: vadjustment.upper - vadjustment.pageSize)
    }

    private static let layoutMetrics = ConversationLayout.Metrics(bytesPerHexLine: 8)

    private var admission: ConversationAdmission {
        let base = engine!.conversationAdmission(for: filter)
        let hidden = hiddenStreams
        return ConversationAdmission(
            events: base.events, streams: { !hidden.contains($0.id) && base.streams($0) }, query: base.query)
    }

    private func admit() {
        layout?.admission = admission
    }

    private func layoutChanged(_ change: ConversationLayoutChange?) {
        guard let layout, let sizes = ensureSizes() else { return }
        if change?.isReset ?? true {
            cards.removeAll()
            refreshSelection()
        }
        for id in change?.revised ?? [] {
            cards[id] = nil
        }
        canvas.setContentSize(
            width: sizes.gap + Double(layout.columns.count) * sizes.pitch, height: sizes.top + layout.height * sizes.line + sizes.gap)
        if following == .newest {
            scrollToNewest()
        }
        canvas.queueDraw()
        ruler.queueDraw()
        if change?.columnsChanged ?? true {
            headings.queueDraw()
        }
        scheduleMinimapRefresh()
    }

    private func scheduleMinimapRefresh() {
        guard minimapRefresh == nil else { return }
        minimapRefresh = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: Self.minimapRefreshInterval)
            self?.minimapRefresh = nil
            self?.refreshMinimap()
        }
    }

    private static let minimapRefreshInterval: UInt64 = 200_000_000

    private func refreshMinimap() {
        guard let layout, let sizes = ensureSizes() else { return }
        let viewport = canvas.viewport
        let fits =
            Double(layout.columns.count) * sizes.pitch + sizes.gap <= viewport.width
            && sizes.top + layout.height * sizes.line + sizes.gap <= viewport.height
        guard !fits else {
            minimap.widget.visible = false
            return
        }
        minimap.show(layout.minimap, version: layout.version, palette: ensurePalette(), room: (viewport.width, viewport.height))
        showViewportInMinimap()
    }

    private func showViewportInMinimap() {
        guard let sizes = ensureSizes() else { return }
        let viewport = canvas.viewport
        minimap.show(
            viewport: ConversationRect(
                x: (viewport.x - sizes.gap) / sizes.pitch, y: (viewport.y - sizes.top) / sizes.line, width: viewport.width / sizes.pitch,
                height: viewport.height / sizes.line))
    }

    private func center(on point: ConversationPoint) {
        guard let sizes = ensureSizes() else { return }
        let viewport = canvas.viewport
        canvas.scroll(toX: sizes.x(of: point.x) - viewport.width / 2, y: sizes.top + point.y * sizes.line - viewport.height / 2)
    }

    private func refreshSelection() {
        guard let layout else { return }
        selected = Set(selectedEvents.flatMap { layout.items(holding: $0).map(\.id) })
    }

    private func restyle() {
        sizes = nil
        palette = nil
        cards.removeAll()
        layoutChanged(nil)
    }

    private func draw(_ snapshot: UnsafeMutablePointer<GtkSnapshot>, width: Double, height: Double) {
        guard let layout, let sizes = ensureSizes() else { return }
        let palette = ensurePalette()
        let viewport = canvas.viewport
        let visible = ConversationRect(
            x: (viewport.x - sizes.gap) / sizes.pitch, y: (viewport.y - sizes.top) / sizes.line, width: width / sizes.pitch + 1,
            height: height / sizes.line + 1)
        gtk_snapshot_save(snapshot)
        var origin = graphene_point_t(x: Float(-viewport.x), y: Float(-viewport.y))
        gtk_snapshot_translate(snapshot, &origin)
        drawLanes(snapshot, columns: layout.columns.count, visible: visible, sizes: sizes, palette: palette, height: viewport.y + height)
        for mark in layout.rulerMarks(in: visible.y..<(visible.y + visible.height)).dropFirst() {
            fill(
                snapshot, x: 0, y: sizes.top + (mark.y - Self.layoutMetrics.bandSpacing / 2) * sizes.line, width: viewport.x + width,
                height: 1,
                palette.bandLine)
        }
        let items = layout.items(in: visible)
        let partners = Set([focused, hovered].compactMap { $0.flatMap { layout.partner(of: $0)?.id } })
        for item in items {
            drawCard(item, snapshot, sizes: sizes, palette: palette, isPartner: partners.contains(item.id))
        }
        if let hovered, hovered != focused, let item = layout.item(hovered), let partner = layout.partner(of: hovered) {
            link(item, partner, snapshot, sizes: sizes, color: palette.hoverLink)
        }
        if let focused, let item = layout.item(focused), let partner = layout.partner(of: focused) {
            link(item, partner, snapshot, sizes: sizes, color: palette.accent)
        }
        gtk_snapshot_restore(snapshot)
        prune(keeping: items)
        revealing = nil
    }

    private func drawLanes(
        _ snapshot: UnsafeMutablePointer<GtkSnapshot>, columns: Int, visible: ConversationRect, sizes: Sizes, palette: ConversationPalette,
        height: Double
    ) {
        let first = max(Int(visible.x.rounded(.down)), 0)
        let last = min(Int((visible.x + visible.width).rounded(.up)), columns)
        guard first < last else { return }
        for column in first..<last {
            fill(
                snapshot, x: sizes.x(of: Double(column)) - sizes.gap / 4, y: 0, width: sizes.column + sizes.gap / 2, height: height,
                palette.lane)
        }
    }

    private func drawCard(
        _ item: ConversationItem, _ snapshot: UnsafeMutablePointer<GtkSnapshot>, sizes: Sizes, palette: ConversationPalette, isPartner: Bool
    ) {
        guard let card = card(for: item, sizes: sizes) else { return }
        let frame = sizes.frame(of: item.rect)
        let tone = palette.tone(item.tone)
        let isSelected = selected.contains(item.id)
        var bounds = rect(frame.x, frame.y, frame.width, frame.height)
        var rounded = GskRoundedRect()
        gsk_rounded_rect_init_from_rect(&rounded, &bounds, Self.cornerRadius)
        gtk_snapshot_push_rounded_clip(snapshot, &rounded)
        fill(snapshot, x: frame.x, y: frame.y, width: frame.width, height: frame.height, palette.card)
        let headline = (Self.layoutMetrics.cardPadding + 1) * sizes.line
        fill(snapshot, x: frame.x, y: frame.y, width: frame.width, height: headline, tone.with(alpha: 0.16))
        let headerLines = Double(item.lines.fields + (item.lines.hiddenFields > 0 ? 1 : 0))
        if headerLines > 0 {
            fill(snapshot, x: frame.x, y: frame.y + headline, width: frame.width, height: headerLines * sizes.line, tone.with(alpha: 0.06))
        }
        if isSelected {
            fill(snapshot, x: frame.x, y: frame.y, width: frame.width, height: frame.height, palette.accent.with(alpha: 0.12))
        } else if item.id == hovered {
            fill(snapshot, x: frame.x, y: frame.y, width: frame.width, height: frame.height, palette.text.with(alpha: 0.04))
        }
        gtk_snapshot_pop(snapshot)
        outline(snapshot, &rounded, width: isSelected ? 2 : 1, isSelected || isPartner ? palette.accent : tone.with(alpha: 0.7))
        let top = frame.y + Self.layoutMetrics.cardPadding * sizes.line
        for row in card.rows {
            drawRow(
                row, snapshot, x: frame.x + sizes.inset, y: top + Double(row.line) * sizes.line, sizes: sizes, palette: palette, tone: tone)
        }
    }

    private func drawRow(
        _ row: CardText.Row, _ snapshot: UnsafeMutablePointer<GtkSnapshot>, x: Double, y: Double, sizes: Sizes,
        palette: ConversationPalette,
        tone: GdkRGBA
    ) {
        var color: GdkRGBA
        switch row.ink {
        case .text: color = palette.text
        case .dim: color = palette.dim
        case .tone: color = tone
        case .traffic(let kind): color = palette.traffic(kind)
        case .source(let index):
            color = palette.sources[index]
            var badge = rect(x + row.x - Self.badgePadding, y + 2, row.width + 2 * Self.badgePadding, sizes.line - 4)
            var rounded = GskRoundedRect()
            gsk_rounded_rect_init_from_rect(&rounded, &badge, 4)
            gtk_snapshot_push_rounded_clip(snapshot, &rounded)
            gtk_snapshot_append_color(snapshot, [color.with(alpha: Float(StyleSheet.eventSourceBadgeAlpha))], &badge)
            gtk_snapshot_pop(snapshot)
        }
        gtk_snapshot_save(snapshot)
        var origin = graphene_point_t(x: Float(x + row.x), y: Float(y + (sizes.line - row.height) / 2))
        gtk_snapshot_translate(snapshot, &origin)
        gtk_snapshot_append_layout(snapshot, row.layout, &color)
        gtk_snapshot_restore(snapshot)
    }

    private func link(
        _ item: ConversationItem, _ partner: ConversationItem, _ snapshot: UnsafeMutablePointer<GtkSnapshot>, sizes: Sizes, color: GdkRGBA
    ) {
        let a = sizes.frame(of: item.rect)
        let b = sizes.frame(of: partner.rect)
        let ends = [a.y + min(a.height, sizes.line * 2) / 2, b.y + min(b.height, sizes.line * 2) / 2].sorted()
        let spine = min(a.x, b.x) - sizes.gap / 2
        fill(snapshot, x: spine - 1, y: ends[0] - 1, width: 2, height: ends[1] - ends[0] + 2, color)
        for (frame, end) in [(a, a.y + min(a.height, sizes.line * 2) / 2), (b, b.y + min(b.height, sizes.line * 2) / 2)] {
            fill(snapshot, x: spine - 1, y: end - 1, width: frame.x - spine + 1, height: 2, color)
        }
    }

    private func outline(_ snapshot: UnsafeMutablePointer<GtkSnapshot>, _ rounded: inout GskRoundedRect, width: Float, _ color: GdkRGBA) {
        let widths = [Float](repeating: width, count: 4)
        let colors = [GdkRGBA](repeating: color, count: 4)
        gtk_snapshot_append_border(snapshot, &rounded, widths, colors)
    }

    private func fill(_ snapshot: UnsafeMutablePointer<GtkSnapshot>, x: Double, y: Double, width: Double, height: Double, _ color: GdkRGBA)
    {
        var bounds = rect(x, y, width, height)
        var color = color
        gtk_snapshot_append_color(snapshot, &color, &bounds)
    }

    private func rect(_ x: Double, _ y: Double, _ width: Double, _ height: Double) -> graphene_rect_t {
        graphene_rect_t(
            origin: graphene_point_t(x: Float(x), y: Float(y)), size: graphene_size_t(width: Float(width), height: Float(height)))
    }

    private static let cornerRadius: Float = 5
    private static let badgePadding = 5.0

    private func prune(keeping items: [ConversationItem]) {
        guard cards.count > items.count * 3 + 64 else { return }
        let kept = Set(items.map(\.id))
        cards = cards.filter { kept.contains($0.key) }
    }

    private func card(for item: ConversationItem, sizes: Sizes) -> CardText? {
        if let card = cards[item.id], card.lines == item.lines {
            return card
        }
        guard let card = makeCard(for: item, sizes: sizes) else { return nil }
        cards[item.id] = card
        return card
    }

    private func makeCard(for item: ConversationItem, sizes: Sizes) -> CardText? {
        guard let engine, let text = layout?.text(of: item.id), let entry = engine.eventLog.conversations.entry(item.id) else { return nil }
        let typesetter = Typesetter(widget: canvas.widget, sizes: sizes)
        var rows: [CardText.Row] = []
        switch entry {
        case .message(let message):
            let kind: RuntimeEvent.Traffic.Kind = message.direction == .sent ? .sent : .received
            let arrow = typesetter.row(EventStreamPane.arrow(kind), line: 0, x: 0, font: .bold, ink: .traffic(kind))
            rows.append(arrow)
            rows.append(typesetter.row(text.headline, line: 0, x: arrow.width + 6, font: .bold, ink: .text))
            for (index, field) in text.fields.enumerated() {
                rows.append(
                    typesetter.row(
                        "\(field.name): \(field.value)", line: 1 + index, x: 0, font: .regular, ink: .text,
                        boldPrefix: field.name.utf8.count + 1))
            }
        case .event(_, let event):
            let summary = engine.eventSummary(for: event)
            if let traffic = event.traffic {
                let arrow = typesetter.row(EventStreamPane.arrow(traffic.kind), line: 0, x: 0, font: .bold, ink: .traffic(traffic.kind))
                rows.append(arrow)
                rows.append(typesetter.row(summary.summary, line: 0, x: arrow.width + 6, font: .regular, ink: .dim))
            } else {
                let badge = typesetter.row(summary.source, line: 0, x: Self.badgePadding, font: .small, ink: .source(summary.sourceColor))
                rows.append(badge)
                let ink: CardText.Ink = item.tone == .error || item.tone == .warning ? .tone : .text
                rows.append(typesetter.row(summary.summary, line: 0, x: badge.width + 2 * Self.badgePadding + 6, font: .regular, ink: ink))
            }
        }
        var line = 1 + text.fields.count
        if let more = text.moreFields {
            rows.append(typesetter.row(more, line: line, x: 0, font: .italic, ink: .dim))
            line += 1
        }
        for body in text.body {
            rows.append(typesetter.row(body, line: line, x: 0, font: entry.isMessage ? .monospace : .regular, ink: .text))
            line += 1
        }
        if let cut = text.cut {
            rows.append(typesetter.row("\u{2026} \(cut)", line: line, x: 0, font: .italic, ink: .dim))
        }
        return CardText(lines: item.lines, rows: rows)
    }

    private func drawHeadings(_ ctx: Cairo.ContextRef, width: Double, height: Double) {
        guard let layout, let sizes = ensureSizes() else { return }
        let palette = ensurePalette()
        let scrolled = canvas.viewport.x
        let typesetter = Typesetter(widget: canvas.widget, sizes: sizes)
        for (index, column) in layout.columns.enumerated() {
            let x = sizes.x(of: Double(index)) - scrolled
            guard x + sizes.column > 0, x < width else { continue }
            let isStream = column.stream != nil
            if case .heading(index) = hoveredHeading {
                ctx.setSource(palette.text.with(alpha: 0.06))
                cairo_rectangle(ctx._ptr, x, 0, sizes.column, height)
                ctx.fill()
            }
            let label = column.stream?.label ?? "Events"
            let closer = isStream ? sizes.line : 0
            let start = max(x, 0)
            let labelWidth = x + sizes.column - start - closer - 2 * sizes.inset
            if labelWidth > sizes.inset {
                let row = typesetter.row(label, line: 0, x: 0, font: .bold, ink: .text, width: labelWidth)
                ctx.setSource(column.stream?.isOpen == false ? palette.dim : palette.text)
                cairo_move_to(ctx._ptr, start + sizes.inset, (height - row.height) / 2)
                pango_cairo_show_layout(ctx._ptr, row.layout)
                g_object_unref(row.layout)
            }
            guard isStream else { continue }
            let center = (x: x + sizes.column - closer / 2 - 4, y: height / 2)
            if case .closer(index) = hoveredHeading {
                ctx.setSource(palette.text.with(alpha: 0.12))
                cairo_arc(ctx._ptr, center.x, center.y, closer / 2, 0, 2 * .pi)
                ctx.fill()
            }
            let glyph = typesetter.row("\u{2715}", line: 0, x: 0, font: .regular, ink: .dim)
            defer { g_object_unref(glyph.layout) }
            ctx.setSource(palette.dim)
            cairo_move_to(ctx._ptr, center.x - glyph.width / 2, center.y - glyph.height / 2)
            pango_cairo_show_layout(ctx._ptr, glyph.layout)
        }
    }

    private func drawRuler(_ ctx: Cairo.ContextRef, width: Double, height: Double) {
        guard let layout, let sizes = ensureSizes() else { return }
        let palette = ensurePalette()
        let scrolled = canvas.viewport.y
        let typesetter = Typesetter(widget: canvas.widget, sizes: sizes)
        let top = (scrolled - sizes.top) / sizes.line
        let marks = layout.rulerMarks(in: top..<(top + height / sizes.line + 1))
        var previous: Date?
        for (index, mark) in marks.enumerated() {
            var y = sizes.top + mark.y * sizes.line - scrolled
            if index == 0 {
                y = max(y, 0)
                if marks.count > 1 {
                    y = min(y, sizes.top + marks[1].y * sizes.line - scrolled - sizes.line)
                }
            }
            let isNewSecond = previous.map { Int($0.timeIntervalSince1970) != Int(mark.time.timeIntervalSince1970) } ?? true
            let instant = Date(timeIntervalSince1970: (mark.time.timeIntervalSince1970 * 1000).rounded(.down) / 1000)
            let text = Self.rulerFormatter(isNewSecond ? .full : .fraction).string(from: instant)
            let row = typesetter.row(text, line: 0, x: 0, font: .monospaceSmall, ink: isNewSecond ? .text : .dim)
            defer { g_object_unref(row.layout) }
            ctx.setSource(isNewSecond ? palette.text : palette.dim)
            cairo_move_to(ctx._ptr, width - row.width - sizes.inset, y + (sizes.line - row.height) / 2)
            pango_cairo_show_layout(ctx._ptr, row.layout)
            previous = mark.time
        }
    }

    private enum RulerPrecision {
        case full
        case fraction
    }

    private static func rulerFormatter(_ precision: RulerPrecision) -> DateFormatter {
        switch precision {
        case .full: return fullTimeFormatter
        case .fraction: return fractionFormatter
        }
    }

    private static let fullTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss.SSS"
        return formatter
    }()

    private static let fractionFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = ".SSS"
        return formatter
    }()

    private func followPointer() {
        let click = GestureClick()
        click.onPressed { [weak self] _, presses, x, y in
            MainActor.assumeIsolated { self?.press(presses, x: x, y: y) }
        }
        canvas.widget.add(controller: click)
        let motion = EventControllerMotion()
        motion.onMotion { [weak self] _, x, y in
            MainActor.assumeIsolated { self?.hover(at: x, y: y) }
        }
        motion.onLeave { [weak self] _ in
            MainActor.assumeIsolated { self?.hover(at: nil, y: nil) }
        }
        canvas.widget.add(controller: motion)
        ContextMenu.attach(to: Widget(retaining: canvas.widget.widget_ptr), anchor: Widget(retaining: canvas.widget.widget_ptr)) {
            [weak self] x, y in
            self?.presentMenu(x: x, y: y)
        }
    }

    private func press(_ presses: Int, x: Double, y: Double) {
        _ = canvas.widget.grabFocus()
        guard let item = item(at: x, y: y) else { return }
        if presses == 2, let stream = stream(of: item) {
            onSelectStream(stream)
            return
        }
        choose(item.id, revealing: nil)
    }

    private func hover(at x: Double?, y: Double?) {
        let id = x.flatMap { x in y.flatMap { item(at: x, y: $0)?.id } }
        guard id != hovered else { return }
        hovered = id
        canvas.queueDraw()
    }

    private func presentMenu(x: Double, y: Double) {
        guard let id = item(at: x, y: y)?.id ?? focused, let layout else { return }
        if !selected.contains(id) {
            choose(id, revealing: nil)
        }
        guard let event = layout.events(of: id).first else { return }
        onMenu(event, canvas.widget, x, y)
    }

    private func choose(_ id: ConversationEntryID, revealing placement: Placement?) {
        guard let layout else { return }
        focused = id
        describeFocus()
        if let placement {
            revealing = (id, placement)
            reveal(id, placement)
        }
        onSelectEntry(layout.events(of: id))
        canvas.queueDraw()
    }

    private func describeFocus() {
        guard let focused, let text = layout?.text(of: focused) else { return }
        canvas.widget.setAccessibleDescription(([text.headline] + text.fields.map { "\($0.name): \($0.value)" }).joined(separator: "\n"))
    }

    private func item(at x: Double, y: Double) -> ConversationItem? {
        guard let layout, let sizes = ensureSizes() else { return nil }
        let viewport = canvas.viewport
        let lane = (x + viewport.x - sizes.gap) / sizes.pitch
        guard lane >= 0, (lane - lane.rounded(.down)) * sizes.pitch < sizes.column else { return nil }
        return layout.item(at: ConversationPoint(x: lane, y: (y + viewport.y - sizes.top) / sizes.line))
    }

    private func stream(of item: ConversationItem) -> UUID? {
        layout?.columns[Int(item.rect.x)].stream?.id
    }

    private enum Placement {
        case centered
        case nearest
    }

    private func reveal(_ id: ConversationEntryID, _ placement: Placement) {
        guard let item = layout?.item(id), let sizes = ensureSizes() else { return }
        let frame = sizes.frame(of: item.rect)
        let viewport = canvas.viewport
        switch placement {
        case .centered:
            canvas.scroll(
                toX: frame.x + frame.width / 2 - viewport.width / 2,
                y: frame.y + min(frame.height, viewport.height) / 2 - viewport.height / 2)
        case .nearest:
            canvas.scroll(
                toX: min(max(viewport.x, frame.x + frame.width + sizes.gap - viewport.width), frame.x - sizes.gap),
                y: min(max(viewport.y, frame.y + frame.height + sizes.gap - viewport.height), frame.y - sizes.gap))
        }
    }

    private func followKeys() {
        let keys = EventControllerKey()
        keys.onKeyPressed { [weak self] _, keyval, _, _ in
            MainActor.assumeIsolated { self?.press(key: Int32(keyval)) ?? false }
        }
        canvas.widget.add(controller: keys)
    }

    private func press(key: Int32) -> Bool {
        switch key {
        case Gdk.keyUp: return step(.up)
        case Gdk.keyDown: return step(.down)
        case Gdk.keyLeft: return step(.left)
        case Gdk.keyRight: return step(.right)
        case Gdk.keyReturn, Gdk.keyKPEnter, Gdk.keyISOEnter:
            guard let item = focused.flatMap({ layout?.item($0) }), let stream = stream(of: item) else { return false }
            onSelectStream(stream)
            return true
        default:
            return false
        }
    }

    private enum Step {
        case up
        case down
        case left
        case right
    }

    private func step(_ step: Step) -> Bool {
        guard let layout else { return false }
        guard let current = focused.flatMap({ layout.item($0) }) else {
            let top = (canvas.viewport.y - (sizes?.top ?? 0)) / (sizes?.line ?? 1)
            let first = layout.items(in: ConversationRect(x: 0, y: top, width: Double(layout.columns.count), height: layout.height))
                .min { ($0.rect.y, $0.rect.x) < ($1.rect.y, $1.rect.x) }
            first.map { choose($0.id, revealing: .nearest) }
            return first != nil
        }
        let next: ConversationItem?
        switch step {
        case .up: next = neighbour(of: current, inColumn: current.rect.x, toward: -1)
        case .down: next = neighbour(of: current, inColumn: current.rect.x, toward: 1)
        case .left: next = nearest(to: current, inColumn: current.rect.x - 1)
        case .right: next = nearest(to: current, inColumn: current.rect.x + 1)
        }
        guard let next else { return true }
        choose(next.id, revealing: .nearest)
        return true
    }

    private func neighbour(of item: ConversationItem, inColumn column: Double, toward direction: Double) -> ConversationItem? {
        guard let layout else { return nil }
        var reach = 32.0
        while true {
            let start = direction > 0 ? item.rect.y + item.rect.height : item.rect.y - reach
            let found = layout.items(in: ConversationRect(x: column, y: start, width: 1, height: reach))
                .filter { direction > 0 ? $0.rect.y > item.rect.y : $0.rect.y < item.rect.y }
            if let closest = found.min(by: { abs($0.rect.y - item.rect.y) < abs($1.rect.y - item.rect.y) }) {
                return closest
            }
            guard start > 0 || direction > 0, start + reach < layout.height || direction < 0 else { return nil }
            reach *= 4
        }
    }

    private func nearest(to item: ConversationItem, inColumn column: Double) -> ConversationItem? {
        guard let layout, column >= 0, Int(column) < layout.columns.count else { return nil }
        var reach = 32.0
        while true {
            let found = layout.items(in: ConversationRect(x: column, y: item.rect.y - reach, width: 1, height: 2 * reach))
            if let closest = found.min(by: { abs($0.rect.y - item.rect.y) < abs($1.rect.y - item.rect.y) }) {
                return closest
            }
            guard item.rect.y - reach > 0 || item.rect.y + reach < layout.height else { return nil }
            reach *= 4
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

    private enum HeadingSpot: Equatable {
        case heading(Int)
        case closer(Int)
    }

    private func headingSpot(at x: Double) -> HeadingSpot? {
        guard let layout, let sizes = ensureSizes() else { return nil }
        let lane = (x + canvas.viewport.x - sizes.gap) / sizes.pitch
        let index = Int(lane.rounded(.down))
        let offset = (lane - Double(index)) * sizes.pitch
        guard lane >= 0, index < layout.columns.count, offset < sizes.column else { return nil }
        let isStream = layout.columns[index].stream != nil
        return isStream && offset > sizes.column - sizes.line - 8 ? .closer(index) : .heading(index)
    }

    private func pressHeading(at x: Double) {
        guard let layout, let spot = headingSpot(at: x) else { return }
        switch spot {
        case .heading(let index):
            layout.columns[index].stream.map { onSelectStream($0.id) }
        case .closer(let index):
            hoveredHeading = nil
            hide(stream: layout.columns[index].stream!.id)
        }
    }

    private func hoverHeading(at x: Double?) {
        let spot = x.flatMap(headingSpot)
        guard spot != hoveredHeading else { return }
        hoveredHeading = spot
        headings.queueDraw()
    }

    private func ensureSizes() -> Sizes? {
        if let sizes {
            return sizes
        }
        let fonts = Fonts(widget: canvas.widget)
        let measure = { (font: FontDescription, text: String) -> (width: Double, height: Double) in
            let layout = gtk_widget_create_pango_layout(self.canvas.widget.widget_ptr, text)!
            defer { g_object_unref(layout) }
            pango_layout_set_font_description(layout, font)
            var width: gint = 0
            var height: gint = 0
            pango_layout_get_pixel_size(layout, &width, &height)
            return (Double(width), Double(height))
        }
        let line = (max(measure(fonts.regular, "Ag").height, measure(fonts.monospace, "Ag").height) + 3).rounded(.up)
        let digit = measure(fonts.monospace, String(repeating: "0", count: 10)).width / 10
        let inset = 8.0
        let sizes = Sizes(
            fonts: fonts, line: line, column: (digit * Self.columnCharacters + 2 * inset).rounded(), gap: 16, top: 8,
            ruler: measure(fonts.monospaceSmall, "00:00:00.000").width + 2 * inset, heading: line + 10, inset: inset)
        self.sizes = sizes
        headings.setSizeRequest(width: -1, height: Int(sizes.heading))
        ruler.setSizeRequest(width: Int(sizes.ruler), height: -1)
        return sizes
    }

    private static let columnCharacters = 44.0

    private func ensurePalette() -> ConversationPalette {
        if let palette {
            return palette
        }
        var foreground = GdkRGBA()
        gtk_widget_get_color(canvas.widget.widget_ptr, &foreground)
        let styleManager = Adw.StyleManager.getDefault()!
        let accent = styleManager.getAccentColorRgba()!
        defer { gdk_rgba_free(accent.rgba_ptr) }
        let palette = ConversationPalette(foreground: foreground, accent: accent.rgba_ptr.pointee, isDark: styleManager.dark)
        self.palette = palette
        return palette
    }
}

private struct Sizes {
    let fonts: Fonts
    let line: Double
    let column: Double
    let gap: Double
    let top: Double
    let ruler: Double
    let heading: Double
    let inset: Double

    var pitch: Double {
        column + gap
    }

    func x(of column: Double) -> Double {
        gap + column * pitch
    }

    func frame(of rect: ConversationRect) -> (x: Double, y: Double, width: Double, height: Double) {
        (x(of: rect.x), top + rect.y * line, column, rect.height * line)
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
        pango_font_description_set_weight(bold, PANGO_WEIGHT_BOLD)
        italic = pango_font_description_copy(base)
        pango_font_description_set_style(italic, PANGO_STYLE_ITALIC)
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
}

private final class CardText {
    let lines: ConversationCardLines
    let rows: [Row]

    struct Row {
        let layout: UnsafeMutablePointer<PangoLayout>
        let line: Int
        let x: Double
        let width: Double
        let height: Double
        let ink: Ink
    }

    enum Ink {
        case text
        case dim
        case tone
        case traffic(RuntimeEvent.Traffic.Kind)
        case source(Int)
    }

    init(lines: ConversationCardLines, rows: [Row]) {
        self.lines = lines
        self.rows = rows
    }

    deinit {
        for row in rows {
            g_object_unref(row.layout)
        }
    }
}

@MainActor
private struct Typesetter {
    let widget: WidgetRef
    let sizes: Sizes

    enum Font {
        case regular
        case bold
        case italic
        case small
        case monospace
        case monospaceSmall
    }

    func row(
        _ text: String, line: Int, x: Double, font: Font, ink: CardText.Ink, boldPrefix: Int = 0, width: Double? = nil
    ) -> CardText.Row {
        let layout = gtk_widget_create_pango_layout(widget.widget_ptr, text)!
        pango_layout_set_font_description(layout, description(of: font))
        pango_layout_set_single_paragraph_mode(layout, 1)
        pango_layout_set_ellipsize(layout, PANGO_ELLIPSIZE_END)
        pango_layout_set_width(layout, gint((width ?? (sizes.column - 2 * sizes.inset - x)) * Double(PANGO_SCALE)))
        if boldPrefix > 0 {
            let attributes = pango_attr_list_new()
            let weight = pango_attr_weight_new(PANGO_WEIGHT_BOLD)!
            weight.pointee.start_index = 0
            weight.pointee.end_index = guint(boldPrefix)
            pango_attr_list_insert(attributes, weight)
            pango_layout_set_attributes(layout, attributes)
            pango_attr_list_unref(attributes)
        }
        var measuredWidth: gint = 0
        var measuredHeight: gint = 0
        pango_layout_get_pixel_size(layout, &measuredWidth, &measuredHeight)
        return CardText.Row(layout: layout, line: line, x: x, width: Double(measuredWidth), height: Double(measuredHeight), ink: ink)
    }

    private func description(of font: Font) -> FontDescription {
        switch font {
        case .regular: return sizes.fonts.regular
        case .bold: return sizes.fonts.bold
        case .italic: return sizes.fonts.italic
        case .small: return sizes.fonts.small
        case .monospace: return sizes.fonts.monospace
        case .monospaceSmall: return sizes.fonts.monospaceSmall
        }
    }
}

struct ConversationPalette {
    let text: GdkRGBA
    let dim: GdkRGBA
    let accent: GdkRGBA
    let sent: GdkRGBA
    let received: GdkRGBA
    let warning: GdkRGBA
    let error: GdkRGBA
    let card: GdkRGBA
    let lane: GdkRGBA
    let bandLine: GdkRGBA
    let hoverLink: GdkRGBA
    let sources: [GdkRGBA]

    init(foreground: GdkRGBA, accent: GdkRGBA, isDark: Bool) {
        text = foreground
        dim = foreground.with(alpha: 0.55)
        self.accent = accent
        sent = GdkRGBA(hex: StyleSheet.sentColor).mixed(with: foreground, by: 0.2)
        received = GdkRGBA(hex: isDark ? "#78e9ab" : "#1b8553")
        warning = GdkRGBA(hex: StyleSheet.warningColor)
        error = GdkRGBA(hex: StyleSheet.errorColor)
        card = isDark ? GdkRGBA(red: 1, green: 1, blue: 1, alpha: 0.03) : GdkRGBA(red: 1, green: 1, blue: 1, alpha: 0.9)
        lane = foreground.with(alpha: 0.025)
        bandLine = foreground.with(alpha: 0.06)
        hoverLink = accent.with(alpha: 0.5)
        sources = StyleSheet.eventSourceColors.map { GdkRGBA(hex: $0) }
    }

    func tone(_ tone: ConversationTone) -> GdkRGBA {
        switch tone {
        case .request: return sent
        case .response: return received
        case .notification, .event: return dim
        case .warning: return warning
        case .error: return error
        }
    }

    func traffic(_ kind: RuntimeEvent.Traffic.Kind) -> GdkRGBA {
        switch kind {
        case .sent: return sent
        case .received: return received
        case .opened, .closed: return dim
        }
    }
}

extension GdkRGBA {
    init(hex: String) {
        let value = UInt32(hex.dropFirst(), radix: 16)!
        self.init(
            red: Float((value >> 16) & 0xff) / 255, green: Float((value >> 8) & 0xff) / 255, blue: Float(value & 0xff) / 255, alpha: 1)
    }

    func with(alpha: Float) -> GdkRGBA {
        GdkRGBA(red: red, green: green, blue: blue, alpha: self.alpha * alpha)
    }

    func mixed(with other: GdkRGBA, by fraction: Float) -> GdkRGBA {
        GdkRGBA(
            red: red + (other.red - red) * fraction, green: green + (other.green - green) * fraction,
            blue: blue + (other.blue - blue) * fraction, alpha: alpha + (other.alpha - alpha) * fraction)
    }
}

extension Cairo.ContextRef {
    func setSource(_ color: GdkRGBA) {
        setSource(red: Double(color.red), green: Double(color.green), blue: Double(color.blue), alpha: Double(color.alpha))
    }
}

extension ConversationEntry {
    fileprivate var isMessage: Bool {
        if case .message = self {
            return true
        }
        return false
    }
}
