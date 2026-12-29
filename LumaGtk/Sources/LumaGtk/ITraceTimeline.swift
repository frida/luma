import Adw
import CCairo
import CGraphene
import CGtk
import CPango
import Cairo
import Foundation
import Gdk
import Gtk
import LumaCore
import Pango

@MainActor
final class ITraceTimeline {
    let widget = Box(orientation: .vertical, spacing: 2)

    var onSelect: (Int) -> Void = { _ in }
    var onNavigate: (CallStep) -> Void = { _ in }

    private var reader: ITraceReader
    private var selectedCall: Int?
    private var framing = Framing.whole
    private var pointerX: Double = 0
    private var overviewDragOrigin: Double = 0
    private var readerGeneration = 0
    private let chartBars = FlameBarSource()
    private let overviewBars = FlameBarSource()
    private var ownEntryCounts: [Int: Int] = [:]
    private var ownEntryCountTask: Task<Void, Never>?
    private var functionStyles: [Int: FunctionStyle] = [:]
    private let overviewArea = DrawingArea()
    private let chartScroll = ScrolledWindow()
    private let chart = ScrollableCanvas(accessibleRole: .group)
    private let font: UnsafeMutablePointer<PangoFontDescription>
    private let layout: UnsafeMutablePointer<PangoLayout>
    private let rowHeight: Double
    private let textHeight: Double
    private let characterWidth: Double

    private static let maximumVisibleRows = 12
    private static let overviewHeight = 28
    private static let minimumSpan: Double = 16
    private static let zoomStep: Double = 1.25
    private static let panStep: Double = 0.05
    private static let fitMargin: Double = 0.05
    private static let labelInset: Double = 4
    private static let minimumLabelCharacters = 3

    private enum Framing {
        case whole
        case window(start: Double, span: Double)
    }

    init(reader: ITraceReader) {
        self.reader = reader

        font = pango_font_description_from_string("monospace 8")
        layout = gtk_widget_create_pango_layout(chart.widget.widget_ptr, "Ag")!
        pango_layout_set_font_description(layout, font)
        pango_layout_set_single_paragraph_mode(layout, 1)
        var measuredWidth: gint = 0
        var measuredHeight: gint = 0
        pango_layout_get_pixel_size(layout, &measuredWidth, &measuredHeight)
        textHeight = Double(measuredHeight)
        characterWidth = Double(measuredWidth) / 2
        rowHeight = textHeight + 4

        widget.hexpand = true

        overviewArea.setSizeRequest(width: -1, height: Self.overviewHeight)
        overviewArea.hexpand = true
        overviewArea.setDrawFunc { [weak self] _, ctx, width, height in
            MainActor.assumeIsolated {
                self?.drawOverview(ctx, width: Double(width), height: Double(height))
            }
        }
        widget.append(child: overviewArea)

        chartScroll.hexpand = true
        chartScroll.setPolicy(hscrollbarPolicy: .never, vscrollbarPolicy: .automatic)
        chartScroll.set(child: chart.widget)
        chart.widget.setAccessibleLabel("Call timeline")
        chart.onDraw = { [weak self] snapshot, width, height in
            self?.drawChart(snapshot, width: width, height: height)
        }
        widget.append(child: chartScroll)

        installOverviewDragging()
        installChartPointer()
        installChartScrolling()
        installChartTooltip()
        installKeyNavigation()
        sizeToDepth()
    }

    isolated deinit {
        g_object_unref(layout)
        pango_font_description_free(font)
    }

    func update(reader: ITraceReader, change: ITraceReaderChange) {
        self.reader = reader
        readerGeneration += 1
        if change == .reopened {
            chartBars.reset()
            overviewBars.reset()
            functionStyles.removeAll()
        }
        ownEntryCountTask?.cancel()
        ownEntryCountTask = nil
        ownEntryCounts.removeAll()
        sizeToDepth()
        redraw()
    }

    func setSelected(index: Int) {
        selectedCall = index
        reveal(callAt: index)
        redraw()
    }

    var viewport: FlameChartViewport {
        switch framing {
        case .whole:
            FlameChartViewport(window: nil, depthOffset: chart.viewport.y)
        case .window(let start, let span):
            FlameChartViewport(window: .init(start: start, count: span), depthOffset: chart.viewport.y)
        }
    }

    func restore(_ viewport: FlameChartViewport) {
        if let window = viewport.window {
            frame(start: window.start, span: window.count)
        } else {
            frame(start: 0, span: totalSpan)
        }
        chart.scroll(y: viewport.depthOffset)
    }

    private func focus() {
        _ = chart.widget.grabFocus()
    }

    private func sizeToDepth() {
        let rows = reader.functionCalls.maximumDepth + 1
        chart.setContentSize(width: 0, height: Double(rows) * rowHeight)
        chartScroll.setSizeRequest(width: -1, height: Int(Double(min(rows, Self.maximumVisibleRows)) * rowHeight))
    }

    private func redraw() {
        overviewArea.queueDraw()
        chart.queueDraw()
    }

    private func installOverviewDragging() {
        let drag = GestureDrag()
        drag.onDragBegin { [weak self] _, x, _ in
            MainActor.assumeIsolated {
                self?.overviewDragOrigin = x
                self?.centerWindow(onOverviewX: x)
            }
        }
        drag.onDragUpdate { [weak self] _, offsetX, _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.centerWindow(onOverviewX: self.overviewDragOrigin + offsetX)
            }
        }
        overviewArea.add(controller: drag)
    }

    private func installChartPointer() {
        let click = GestureClick()
        click.set(button: 1)
        click.onPressed { [weak self] _, presses, x, y in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.focus()
                guard let call = self.call(atX: x, y: y) else { return }
                if presses == 2 {
                    self.zoom(toFit: call)
                } else {
                    self.selectedCall = call
                    self.redraw()
                    self.onSelect(call)
                }
            }
        }
        chart.widget.add(controller: click)

        let motion = EventControllerMotion()
        motion.onMotion { [weak self] _, x, _ in
            MainActor.assumeIsolated {
                self?.pointerX = x
            }
        }
        chart.widget.add(controller: motion)
    }

    private func installChartScrolling() {
        let scroll = EventControllerScroll(flags: .bothAxes)
        scroll.onScroll { [weak self] controller, dx, dy in
            MainActor.assumeIsolated {
                guard let self else { return false }
                if controller.currentEventState.contains(.shiftMask) {
                    self.chart.scroll(y: self.chart.viewport.y + dy * self.rowHeight)
                    return true
                }
                if dy != 0 {
                    self.zoom(by: pow(Self.zoomStep, dy), around: self.pointerX)
                }
                if dx != 0 {
                    self.pan(by: dx * Self.panStep)
                }
                return true
            }
        }
        chart.widget.add(controller: scroll)
    }

    private func installChartTooltip() {
        chart.widget.set(hasTooltip: true)
        chart.widget.onQueryTooltip { [weak self] _, x, y, _, tooltip in
            MainActor.assumeIsolated {
                guard let self, let call = self.call(atX: Double(x), y: Double(y)) else { return false }
                tooltip.set(text: self.tooltipText(of: call))
                return true
            }
        }
    }

    private func installKeyNavigation() {
        let keys = EventControllerKey()
        keys.onKeyPressed { [weak self] _, keyval, _, _ in
            MainActor.assumeIsolated {
                guard let self, let step = Self.step(for: keyval) else { return false }
                self.onNavigate(step)
                return true
            }
        }
        chart.widget.add(controller: keys)
    }

    private static func step(for keyval: UInt) -> CallStep? {
        switch Int32(keyval) {
        case GDK_KEY_Up, GDK_KEY_KP_Up: return .parent
        case GDK_KEY_Down, GDK_KEY_KP_Down: return .firstChild
        case GDK_KEY_Left, GDK_KEY_KP_Left: return .previousSibling
        case GDK_KEY_Right, GDK_KEY_KP_Right: return .nextSibling
        default: return nil
        }
    }

    private func tooltipText(of call: Int) -> String {
        let calls = reader.functionCalls
        let entries = "\(calls[call].functionName)\n\(calls.entryCount(ofCallAt: call).formatted()) entries"
        guard let ownCount = ownEntryCounts[call] else {
            countOwnEntries(ofCallAt: call)
            return entries
        }
        return "\(entries) \u{00B7} \(ownCount.formatted()) own"
    }

    private func countOwnEntries(ofCallAt call: Int) {
        guard ownEntryCountTask == nil else { return }
        let calls = reader.functionCalls
        ownEntryCountTask = Task { @MainActor [weak self] in
            let count = await Self.ownEntryCount(ofCallAt: call, in: calls)
            guard !Task.isCancelled, let self else { return }
            self.ownEntryCounts[call] = count
            self.ownEntryCountTask = nil
            gtk_widget_trigger_tooltip_query(self.chart.widget.widget_ptr)
        }
    }

    @concurrent
    private nonisolated static func ownEntryCount(ofCallAt call: Int, in calls: TraceFunctionCalls) async -> Int {
        calls.ownEntryCount(ofCallAt: call)
    }

    private var totalSpan: Double {
        Double(max(1, reader.entryCount))
    }

    private var visibleWindow: (start: Double, span: Double) {
        switch framing {
        case .whole:
            return (0, totalSpan)
        case .window(let start, let span):
            return (start, span)
        }
    }

    private func zoom(by factor: Double, around x: Double) {
        let width = Double(chart.widget.width)
        let (start, span) = visibleWindow
        let anchor = start + x / width * span
        let newSpan = min(totalSpan, max(Self.minimumSpan, span * factor))
        frame(start: anchor - x / width * newSpan, span: newSpan)
    }

    private func zoom(toFit call: Int) {
        let entries = Double(reader.functionCalls.entryCount(ofCallAt: call))
        let margin = entries * Self.fitMargin
        frame(start: Double(reader.functionCalls[call].startIndex) - margin, span: max(Self.minimumSpan, entries + 2 * margin))
    }

    private func pan(by fraction: Double) {
        let (start, span) = visibleWindow
        frame(start: start + fraction * span, span: span)
    }

    private func centerWindow(onOverviewX x: Double) {
        let span = visibleWindow.span
        frame(start: x / Double(overviewArea.width) * totalSpan - span / 2, span: span)
    }

    private func reveal(callAt index: Int) {
        let call = reader.functionCalls[index]
        let (start, span) = visibleWindow
        if Double(call.endIndex) <= start || Double(call.startIndex) >= start + span {
            frame(start: Double(call.startIndex + call.endIndex) / 2 - span / 2, span: span)
        }

        let viewport = chart.viewport
        let rowTop = Double(reader.functionCalls.depth(ofCallAt: index)) * rowHeight
        guard viewport.height > 0 else { return }
        if rowTop < viewport.y {
            chart.scroll(y: rowTop)
        } else if rowTop + rowHeight > viewport.y + viewport.height {
            chart.scroll(y: rowTop + rowHeight - viewport.height)
        }
    }

    private func frame(start: Double, span: Double) {
        if span >= totalSpan {
            framing = .whole
        } else {
            framing = .window(start: min(max(0, start), totalSpan - span), span: span)
        }
        redraw()
    }

    private func call(atX x: Double, y: Double) -> Int? {
        let width = Double(chart.widget.width)
        let (start, span) = visibleWindow
        let entry = Int(start + x / width * span)
        guard entry < reader.entryCount else { return nil }
        let depth = Int((chart.viewport.y + y) / rowHeight)
        let calls = reader.functionCalls
        let threshold = minimumEntryCount(span: span, width: width)
        return calls.callStack(at: entry).first { calls.depth(ofCallAt: $0) == depth && calls.entryCount(ofCallAt: $0) >= threshold }
    }

    private func minimumEntryCount(span: Double, width: Double) -> Int {
        max(1, Int((span / width).rounded(.up)))
    }

    private func drawChart(_ snapshot: UnsafeMutablePointer<GtkSnapshot>, width: Double, height: Double) {
        let top = chart.viewport.y
        let rows = Int(top / rowHeight)..<Int(((top + height) / rowHeight).rounded(.up))
        let (start, span) = visibleWindow
        let scale = width / span
        let request = BarRequest(
            entries: Int(start)..<Int((start + span).rounded(.up)), minimumEntryCount: minimumEntryCount(span: span, width: width),
            readerGeneration: readerGeneration)

        for flameBar in chartBars.bars(for: request, in: reader, onReady: { [weak self] in self?.chart.queueDraw() }).bars
        where rows.contains(flameBar.depth) {
            let left = max(0, (Double(flameBar.start) - start) * scale)
            let right = min(width, (Double(flameBar.end) - start) * scale)
            guard right > 0, left < width else { continue }
            let bar = graphene_rect_t(
                origin: graphene_point_t(x: Float(left), y: Float(Double(flameBar.depth) * rowHeight - top)),
                size: graphene_size_t(width: Float(max(1, right - left - 1)), height: Float(rowHeight - 1)))
            drawBar(snapshot, bar, style: style(ofFunctionNamed: flameBar.nameID))
        }

        if let selectedCall {
            drawSelection(snapshot, call: selectedCall, start: start, scale: scale, top: top, width: width)
        }
    }

    private func drawBar(_ snapshot: UnsafeMutablePointer<GtkSnapshot>, _ bar: graphene_rect_t, style: FunctionStyle) {
        var bounds = bar
        var color = style.color
        gtk_snapshot_append_color(snapshot, &color, &bounds)

        let room = Int((Double(bar.size.width) - 2 * Self.labelInset) / characterWidth)
        guard room >= Self.minimumLabelCharacters else { return }
        let label = style.label.count <= room ? style.label : "\u{2026}" + style.label.suffix(room - 1)
        pango_layout_set_text(layout, label, -1)
        gtk_snapshot_push_clip(snapshot, &bounds)
        gtk_snapshot_save(snapshot)
        var origin = graphene_point_t(
            x: bar.origin.x + Float(Self.labelInset), y: bar.origin.y + Float((rowHeight - 1 - textHeight) / 2))
        gtk_snapshot_translate(snapshot, &origin)
        var textColor = GdkRGBA(red: 1, green: 1, blue: 1, alpha: 0.95)
        gtk_snapshot_append_layout(snapshot, layout, &textColor)
        gtk_snapshot_restore(snapshot)
        gtk_snapshot_pop(snapshot)
    }

    private func drawSelection(
        _ snapshot: UnsafeMutablePointer<GtkSnapshot>, call: Int, start: Double, scale: Double, top: Double, width: Double
    ) {
        let selected = reader.functionCalls[call]
        let left = max(0, (Double(selected.startIndex) - start) * scale)
        let right = min(width, (Double(selected.endIndex) - start) * scale)
        guard right > 0, left < width else { return }
        var bounds = graphene_rect_t(
            origin: graphene_point_t(x: Float(left), y: Float(Double(reader.functionCalls.depth(ofCallAt: call)) * rowHeight - top)),
            size: graphene_size_t(width: Float(max(2, right - left)), height: Float(rowHeight - 1)))
        var outline = GskRoundedRect()
        gsk_rounded_rect_init_from_rect(&outline, &bounds, 0)
        var foreground = GdkRGBA()
        gtk_widget_get_color(chart.widget.widget_ptr, &foreground)
        let widths = [Float](repeating: 2, count: 4)
        let colors = [GdkRGBA](repeating: foreground, count: 4)
        gtk_snapshot_append_border(snapshot, &outline, widths, colors)
    }

    private func drawOverview(_ ctx: Cairo.ContextRef, width: Double, height: Double) {
        ctx.setSource(red: 0, green: 0, blue: 0, alpha: 0.35)
        ctx.rectangle(x: 0, y: 0, width: width, height: height)
        ctx.fill()

        let request = BarRequest(
            entries: 0..<reader.entryCount, minimumEntryCount: minimumEntryCount(span: totalSpan, width: width),
            readerGeneration: readerGeneration)
        let silhouette = overviewBars.bars(for: request, in: reader, onReady: { [weak self] in self?.overviewArea.queueDraw() })
        let rowHeight = height / Double(reader.functionCalls.maximumDepth + 1)
        let scale = width / totalSpan
        for bar in silhouette.bars {
            let color = style(ofFunctionNamed: bar.nameID).color
            ctx.setSource(red: Double(color.red), green: Double(color.green), blue: Double(color.blue), alpha: 1)
            ctx.rectangle(
                x: Double(bar.start) * scale, y: Double(bar.depth) * rowHeight, width: max(1, Double(bar.end - bar.start) * scale),
                height: max(1, rowHeight))
            ctx.fill()
        }

        let (start, span) = visibleWindow
        let left = start / totalSpan * width
        let right = max(left + 2, (start + span) / totalSpan * width)
        ctx.setSource(red: 0, green: 0, blue: 0, alpha: 0.45)
        ctx.rectangle(x: 0, y: 0, width: left, height: height)
        ctx.rectangle(x: right, y: 0, width: width - right, height: height)
        ctx.fill()
        ctx.setSource(red: 1, green: 1, blue: 1, alpha: 0.9)
        ctx.lineWidth = 1.5
        ctx.rectangle(x: left + 0.75, y: 0.75, width: right - left - 1.5, height: height - 1.5)
        ctx.stroke()
    }

    private func style(ofFunctionNamed nameID: Int) -> FunctionStyle {
        if let style = functionStyles[nameID] {
            return style
        }
        let style = FunctionStyle(name: reader.functionCalls.functionName(forID: nameID))
        functionStyles[nameID] = style
        return style
    }
}

private struct FunctionStyle {
    let label: String
    let color: GdkRGBA

    init(name: String) {
        label = name.firstIndex(of: "!").map { String(name[name.index(after: $0)...]) } ?? name
        color = Self.color(hue: Self.hue(of: name))
    }

    private static func hue(of name: String) -> Double {
        var hash: UInt64 = 5381
        for byte in name.utf8 {
            hash = hash &* 33 &+ UInt64(byte)
        }
        return Double(hash % 360) / 360
    }

    private static func color(hue: Double) -> GdkRGBA {
        let saturation = 0.55
        let value = 0.62
        let sector = Int(hue * 6)
        let fraction = hue * 6 - Double(sector)
        let p = value * (1 - saturation)
        let q = value * (1 - fraction * saturation)
        let t = value * (1 - (1 - fraction) * saturation)
        let (red, green, blue) =
            switch sector % 6 {
            case 0: (value, t, p)
            case 1: (q, value, p)
            case 2: (p, value, t)
            case 3: (p, q, value)
            case 4: (t, p, value)
            default: (value, p, q)
            }
        return GdkRGBA(red: Float(red), green: Float(green), blue: Float(blue), alpha: 1)
    }
}

@MainActor
private final class FlameBarSource {
    private var latest = FlameBars(request: nil, bars: [])
    private var task: Task<Void, Never>?

    func bars(for request: BarRequest, in reader: ITraceReader, onReady: @escaping @MainActor () -> Void) -> FlameBars {
        if latest.request != request, task == nil {
            task = Task { @MainActor [weak self] in
                let computed = await FlameBars.compute(request, in: reader)
                guard !Task.isCancelled, let self else { return }
                self.latest = computed
                self.task = nil
                onReady()
            }
        }
        return latest
    }

    func reset() {
        task?.cancel()
        task = nil
        latest = FlameBars(request: nil, bars: [])
    }
}

private struct FlameBars: Sendable {
    let request: BarRequest?
    let bars: [FlameBar]

    @concurrent
    static func compute(_ request: BarRequest, in reader: ITraceReader) async -> FlameBars {
        let calls = reader.functionCalls
        var bars: [FlameBar] = []
        calls.forEachCall(overlapping: request.entries, minimumEntryCount: request.minimumEntryCount) { position in
            let call = calls[position]
            bars.append(
                FlameBar(
                    start: call.startIndex, end: call.endIndex, depth: calls.depth(ofCallAt: position),
                    nameID: calls.functionNameID(ofCallAt: position)))
        }
        return FlameBars(request: request, bars: bars)
    }
}

private struct BarRequest: Equatable, Sendable {
    let entries: Swift.Range<Int>
    let minimumEntryCount: Int
    let readerGeneration: Int
}

private struct FlameBar: Sendable {
    let start: Int
    let end: Int
    let depth: Int
    let nameID: Int
}
