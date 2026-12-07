import Adw
import CGraphene
import CGtk
import CPango
import Foundation
import Gdk
import Gtk
import LumaCore
import Pango

@MainActor
final class ITraceEntryList {
    let widget = ScrolledWindow()
    var onSelect: (Int) -> Void = { _ in }

    private var reader: ITraceReader
    private var selectedIndex: Int?
    private var followedCall: Swift.Range<Int> = 0..<0
    private var page = EntryPage(range: 0..<0, entries: [], sampleHits: [:], patchHits: [:], syscalls: [:])
    private let canvas = ScrollableCanvas(accessibleRole: .list)
    private let font: UnsafeMutablePointer<PangoFontDescription>
    private let layout: UnsafeMutablePointer<PangoLayout>
    private let rowHeight: Double
    private let textHeight: Double
    private let characterWidth: Double

    private static let rowPadding: Double = 3
    private static let textInset: Double = 8
    private static let depthColumnCharacters = 5

    init(reader: ITraceReader) {
        self.reader = reader

        let base = pango_context_get_font_description(gtk_widget_get_pango_context(canvas.widget.widget_ptr))!
        font = pango_font_description_copy(base)
        pango_font_description_set_family(font, "monospace")
        layout = gtk_widget_create_pango_layout(canvas.widget.widget_ptr, "Ag")!
        pango_layout_set_font_description(layout, font)
        pango_layout_set_single_paragraph_mode(layout, 1)
        pango_layout_set_ellipsize(layout, EllipsizeMode.middle.value)
        var measuredWidth: gint = 0
        var measuredHeight: gint = 0
        pango_layout_get_pixel_size(layout, &measuredWidth, &measuredHeight)
        textHeight = Double(measuredHeight)
        characterWidth = Double(measuredWidth) / 2
        rowHeight = textHeight + 2 * Self.rowPadding

        widget.hexpand = true
        widget.vexpand = true
        widget.setPolicy(hscrollbarPolicy: .never, vscrollbarPolicy: .automatic)
        widget.set(child: canvas.widget)
        canvas.widget.setAccessibleLabel("Executed blocks")
        canvas.onDraw = { [weak self] snapshot, width, height in
            self?.draw(snapshot, width: width, height: height)
        }
        canvas.onStyleChanged = { [weak self] in self?.canvas.queueDraw() }
        installPointerSelection()
        installKeyNavigation()
        installEntryTooltip()
        sizeToEntries()
    }

    isolated deinit {
        g_object_unref(layout)
        pango_font_description_free(font)
    }

    func update(reader: ITraceReader, followedCall: Swift.Range<Int>) {
        self.reader = reader
        self.followedCall = followedCall
        page = EntryPage(range: 0..<0, entries: [], sampleHits: [:], patchHits: [:], syscalls: [:])
        sizeToEntries()
        canvas.queueDraw()
    }

    func select(_ index: Int) {
        selectedIndex = index
        reveal(index)
        canvas.queueDraw()
    }

    func follow(call entries: Swift.Range<Int>) {
        followedCall = entries
        selectedIndex = entries.lowerBound
        canvas.scroll(y: Double(entries.lowerBound) * rowHeight)
        canvas.queueDraw()
    }

    func highlight(call entries: Swift.Range<Int>) {
        followedCall = entries
        canvas.queueDraw()
    }

    func focus() {
        _ = canvas.widget.grabFocus()
    }

    private func sizeToEntries() {
        canvas.setContentSize(width: 0, height: Double(reader.entryCount) * rowHeight)
    }

    private func reveal(_ index: Int) {
        let viewport = canvas.viewport
        let rowTop = Double(index) * rowHeight
        if rowTop < viewport.y {
            canvas.scroll(y: rowTop)
        } else if rowTop + rowHeight > viewport.y + viewport.height {
            canvas.scroll(y: rowTop + rowHeight - viewport.height)
        }
    }

    private func draw(_ snapshot: UnsafeMutablePointer<GtkSnapshot>, width: Double, height: Double) {
        let top = canvas.viewport.y
        let visible = visibleRange(top: top, height: height)
        guard !visible.isEmpty else { return }

        var foreground = GdkRGBA()
        gtk_widget_get_color(canvas.widget.widget_ptr, &foreground)
        var dimmed = foreground
        dimmed.alpha *= 0.55
        let indexColumnWidth = Double(String(reader.entryCount).count + 3) * characterWidth
        let depthColumnWidth = Double(Self.depthColumnCharacters + 2) * characterWidth
        let entries = entries(in: visible)
        for (offset, entry) in entries.enumerated() {
            let index = visible.lowerBound + offset
            let y = Double(index) * rowHeight - top
            if index == selectedIndex {
                drawHighlight(snapshot, y: y, width: width, alpha: 0.3)
            } else if followedCall.contains(index) {
                drawHighlight(snapshot, y: y, width: width, alpha: 0.08)
            }
            var x = Self.textInset
            drawText("#\(index)", snapshot, x: x, y: y, color: &foreground)
            x += indexColumnWidth
            drawText(depthText(of: index), snapshot, x: x, y: y, color: &dimmed)
            x += depthColumnWidth
            drawText(text(of: entry, at: index), snapshot, x: x, y: y, color: &foreground, maximumWidth: width - x - Self.textInset)
        }
    }

    private func visibleRange(top: Double, height: Double) -> Swift.Range<Int> {
        let first = Int(top / rowHeight)
        let end = min(reader.entryCount, Int(((top + height) / rowHeight).rounded(.up)))
        return first..<max(first, end)
    }

    private func entries(in range: Swift.Range<Int>) -> ArraySlice<TraceEntry> {
        if range.clamped(to: page.range) != range {
            let margin = range.count
            let fetched = max(0, range.lowerBound - margin)..<min(reader.entryCount, range.upperBound + margin)
            page = EntryPage(
                range: fetched, entries: reader.entries(in: fetched),
                sampleHits: Dictionary(grouping: reader.sampleHits(in: fetched), by: \.entryIndex),
                patchHits: Dictionary(grouping: reader.patchHits(in: fetched), by: \.entryIndex),
                syscalls: Dictionary(grouping: reader.syscalls(in: fetched), by: \.entryIndex))
        }
        let start = range.lowerBound - page.range.lowerBound
        return page.entries[start..<(start + range.count)]
    }

    private func drawHighlight(_ snapshot: UnsafeMutablePointer<GtkSnapshot>, y: Double, width: Double, alpha: Float) {
        let accent = Adw.StyleManager.getDefault()!.getAccentColorRgba()!
        defer { gdk_rgba_free(accent.rgba_ptr) }
        var color = accent.rgba_ptr.pointee
        color.alpha = alpha
        var bounds = graphene_rect_t(
            origin: graphene_point_t(x: 0, y: Float(y)), size: graphene_size_t(width: Float(width), height: Float(rowHeight)))
        gtk_snapshot_append_color(snapshot, &color, &bounds)
    }

    private func drawText(
        _ text: String, _ snapshot: UnsafeMutablePointer<GtkSnapshot>, x: Double, y: Double, color: inout GdkRGBA,
        maximumWidth: Double? = nil
    ) {
        pango_layout_set_width(layout, maximumWidth.map { Int32($0 * Double(PANGO_SCALE)) } ?? -1)
        pango_layout_set_text(layout, text, -1)
        gtk_snapshot_save(snapshot)
        var origin = graphene_point_t(x: Float(x), y: Float(y + Self.rowPadding))
        gtk_snapshot_translate(snapshot, &origin)
        gtk_snapshot_append_layout(snapshot, layout, &color)
        gtk_snapshot_restore(snapshot)
    }

    private func depthText(of index: Int) -> String {
        let depth = reader.functionCalls.depth(ofCallAt: reader.callIndex(containing: index)!)
        return String(format: "%*d", Self.depthColumnCharacters, depth)
    }

    private func text(of entry: TraceEntry, at index: Int) -> String {
        let text = String(
            format: "0x%016llx  %@  [+%d writes]",
            entry.blockAddress,
            entry.blockName.compactSymbolName,
            entry.registerWrites.count
        )
        let marks = entryMarks(at: index)
        return ([text] + marks.instructions.compactMap(marks.marker(at:))).joined(separator: "  ")
    }

    private func entryMarks(at index: Int) -> TraceMarks {
        TraceMarks(
            sampleHits: page.sampleHits[index] ?? [], patchHits: page.patchHits[index] ?? [], syscalls: page.syscalls[index] ?? [],
            scope: .block)
    }

    private func installPointerSelection() {
        let click = GestureClick()
        click.set(button: 1)
        click.onPressed { [weak self] _, _, _, y in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.focus()
                let index = Int((self.canvas.viewport.y + y) / self.rowHeight)
                guard index < self.reader.entryCount else { return }
                self.choose(index)
            }
        }
        canvas.widget.add(controller: click)
    }

    private func installKeyNavigation() {
        let keys = EventControllerKey()
        keys.onKeyPressed { [weak self] _, keyval, _, _ in
            MainActor.assumeIsolated {
                guard let self, let target = self.navigationTarget(for: keyval) else { return false }
                self.choose(target)
                return true
            }
        }
        canvas.widget.add(controller: keys)
    }

    private func installEntryTooltip() {
        canvas.widget.set(hasTooltip: true)
        canvas.widget.onQueryTooltip { [weak self] _, _, y, _, tooltip in
            MainActor.assumeIsolated {
                guard let self else { return false }
                let index = Int((self.canvas.viewport.y + Double(y)) / self.rowHeight)
                guard index < self.reader.entryCount else { return false }
                let name = self.entries(in: index..<(index + 1)).first!.blockName
                let marks = self.entryMarks(at: index)
                tooltip.set(text: ([name] + marks.instructions.compactMap(marks.details(at:))).joined(separator: "\n\n"))
                return true
            }
        }
    }

    private func navigationTarget(for keyval: UInt) -> Int? {
        let last = reader.entryCount - 1
        let current = selectedIndex ?? Int(canvas.viewport.y / rowHeight)
        let pageRows = max(1, Int(canvas.viewport.height / rowHeight) - 1)
        switch Int32(keyval) {
        case GDK_KEY_Up, GDK_KEY_KP_Up: return max(0, current - 1)
        case GDK_KEY_Down, GDK_KEY_KP_Down: return min(last, selectedIndex.map { $0 + 1 } ?? current)
        case GDK_KEY_Page_Up, GDK_KEY_KP_Page_Up: return max(0, current - pageRows)
        case GDK_KEY_Page_Down, GDK_KEY_KP_Page_Down: return min(last, current + pageRows)
        case GDK_KEY_Home, GDK_KEY_KP_Home: return 0
        case GDK_KEY_End, GDK_KEY_KP_End: return last
        default: return nil
        }
    }

    private func choose(_ index: Int) {
        select(index)
        onSelect(index)
    }
}

private struct EntryPage {
    let range: Swift.Range<Int>
    let entries: [TraceEntry]
    let sampleHits: [Int: [TraceSampleHit]]
    let patchHits: [Int: [TracePatchHit]]
    let syscalls: [Int: [TraceSyscall]]
}
