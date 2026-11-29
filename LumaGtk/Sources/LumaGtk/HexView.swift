import CCairo
import CGtk
import Cairo
import Foundation
import Gdk
import Gtk
import LumaCore

@MainActor
public final class HexView {
    public let widget: ScrolledWindow

    static var rowHeight: Double { HexMetrics.shared.rowHeight }
    static var firstBaseline: Double { HexLayout.marginY + HexMetrics.shared.baselineOffset }

    static let editingHint = "Live memory: type hex or text over the selected byte to change it. Tab switches column."

    var annotations: [HexAnnotation] = [] {
        didSet { annotationsArea.queueDraw() }
    }
    var dashedAnnotations: [HexAnnotation] = [] {
        didSet { annotationsArea.queueDraw() }
    }
    var emphasis: HexAnnotation? {
        didSet { emphasisArea.queueDraw() }
    }
    var onCaretMove: ((Int) -> Void)?
    var onWrite: ((Int, [UInt8]) -> Void)? {
        didSet { showSelection() }
    }
    var menuSections: () -> [[ContextMenu.Item]] = { [] }

    private let surface: Overlay
    private let selectionLayer: Fixed
    private let selectionBands: [Box]
    private let caretBand: Box
    private let bytesArea: DrawingArea
    private let annotationsArea: DrawingArea
    private let emphasisArea: DrawingArea
    private var menuPoint = (x: 0.0, y: 0.0)

    private var bytes: [UInt8]
    private var baseAddress: UInt64
    private var layout: HexLayout
    private var fitting: HexFitting?
    private var selection: Selection?
    private var pendingNibble: UInt8?
    private var themeToken: gulong = 0

    deinit {
        ThemeWatcher.unsubscribe(handlerID: themeToken)
    }

    public init(bytes: Data, baseAddress: UInt64 = 0, fitsWidth: Bool = false) {
        self.bytes = Array(bytes)
        self.baseAddress = baseAddress
        layout = HexLayout(byteCount: self.bytes.count, baseAddress: baseAddress)

        selectionLayer = Fixed()
        selectionLayer.canTarget = false
        selectionBands = (0..<HexLayout.maxSelectionBands).map { _ in
            let band = Box(orientation: .horizontal, spacing: 0)
            band.add(cssClass: "luma-hex-selection")
            band.visible = false
            return band
        }
        for band in selectionBands {
            selectionLayer.put(widget: band, x: 0, y: 0)
        }
        caretBand = Box(orientation: .horizontal, spacing: 0)
        caretBand.add(cssClass: "luma-hex-caret")
        caretBand.visible = false
        selectionLayer.put(widget: caretBand, x: 0, y: 0)

        bytesArea = DrawingArea()
        bytesArea.canTarget = false
        annotationsArea = DrawingArea()
        annotationsArea.canTarget = false
        emphasisArea = DrawingArea()
        emphasisArea.canTarget = false

        surface = Overlay()
        surface.hexpand = true
        surface.vexpand = true
        surface.focusable = true
        surface.canFocus = true
        surface.set(child: selectionLayer)
        surface.addOverlay(widget: bytesArea)
        surface.addOverlay(widget: annotationsArea)
        surface.addOverlay(widget: emphasisArea)

        widget = ScrolledWindow()
        widget.hexpand = true
        widget.vexpand = false
        widget.setPolicy(hscrollbarPolicy: .never, vscrollbarPolicy: .never)
        widget.propagateNaturalHeight = true
        widget.propagateNaturalWidth = fitsWidth
        widget.set(child: fitsWidth ? fittingFrame() : surface)

        bytesArea.setDrawFunc { [weak self] _, ctx, _, _ in
            MainActor.assumeIsolated {
                self?.drawBytes(ctx: ctx)
            }
        }
        annotationsArea.setDrawFunc { [weak self] _, ctx, _, _ in
            MainActor.assumeIsolated {
                self?.drawAnnotations(ctx: ctx)
            }
        }
        emphasisArea.setDrawFunc { [weak self] _, ctx, _, _ in
            MainActor.assumeIsolated {
                self?.drawEmphasis(ctx: ctx)
            }
        }

        installGestures()
        installKeyController()
        applyContentSize()
        themeToken = ThemeWatcher.subscribe(owner: self) { $0.bytesArea.queueDraw() }
    }

    private func fittingFrame() -> Box {
        let fitting = HexFitting(byteCount: bytes.count, baseAddress: baseAddress) { [weak self] bytesPerRow in
            self?.show(bytesPerRow: bytesPerRow)
        }
        self.fitting = fitting
        return fitting.frame(around: surface)
    }

    private func show(bytesPerRow: Int) {
        layout = HexLayout(byteCount: bytes.count, baseAddress: baseAddress, bytesPerRow: bytesPerRow)
        bytesArea.queueDraw()
        annotationsArea.queueDraw()
        emphasisArea.queueDraw()
        Task { @MainActor [weak self] in self?.showSelection() }
    }

    public func setBytes(_ bytes: Data, baseAddress: UInt64 = 0) {
        self.bytes = Array(bytes)
        self.baseAddress = baseAddress
        layout = HexLayout(byteCount: self.bytes.count, baseAddress: baseAddress, bytesPerRow: layout.bytesPerRow)
        if let selection, selection.caret >= self.bytes.count {
            let last = self.bytes.count - 1
            self.selection = self.bytes.isEmpty ? nil : Selection(anchor: last, caret: last, section: selection.section)
        }
        applyContentSize()
        bytesArea.queueDraw()
        annotationsArea.queueDraw()
        emphasisArea.queueDraw()
        showSelection()
    }

    var caret: Int {
        selection?.caret ?? 0
    }

    func rowSpan(containing index: Int) -> (top: Double, height: Double) {
        layout.rowSpan(ofRow: index / layout.bytesPerRow)
    }

    func presentMenu(_ sections: [[ContextMenu.Item]]) {
        ContextMenu.present(sections, at: surface, x: menuPoint.x, y: menuPoint.y)
    }

    private func drawBytes(ctx: Cairo.ContextRef) {
        HexMetrics.selectFont(on: ctx._ptr)
        let palette = GlyphPalette(appearance: ThemeWatcher.currentAppearance(), foreground: foregroundColor())

        if bytes.isEmpty {
            palette.dimmed.setSource(on: ctx._ptr)
            ctx.moveTo(HexLayout.marginX, layout.baseline(ofRow: 0))
            "(no data)".withCString { ctx.showText($0) }
            return
        }

        var runs = GlyphRuns()
        for row in 0..<layout.rowCount {
            runs.removeAll()
            collectGlyphs(ofRow: row, into: &runs)
            runs.show(on: ctx._ptr, palette: palette)
        }
    }

    private func drawAnnotations(ctx: Cairo.ContextRef) {
        let cr: UnsafeMutablePointer<cairo_t> = ctx._ptr
        cairo_set_line_width(cr, 1)
        for annotation in annotations {
            layout.appendOutline(of: annotation.range, byteCount: bytes.count, to: cr)
            annotation.color.scalingAlpha(by: 0.7).setSource(on: cr)
            cairo_stroke(cr)
        }
        cairo_set_dash(cr, Self.dashPattern, Int32(Self.dashPattern.count), 0)
        for annotation in dashedAnnotations {
            layout.appendOutline(of: annotation.range, byteCount: bytes.count, to: cr)
            annotation.color.setSource(on: cr)
            cairo_stroke(cr)
        }
    }

    private static let dashPattern: [Double] = [3, 2]

    private func drawEmphasis(ctx: Cairo.ContextRef) {
        guard let emphasis else { return }
        let cr: UnsafeMutablePointer<cairo_t> = ctx._ptr
        layout.appendOutline(of: emphasis.range, byteCount: bytes.count, to: cr)
        emphasis.color.scalingAlpha(by: 0.22).setSource(on: cr)
        cairo_fill_preserve(cr)
        emphasis.color.setSource(on: cr)
        cairo_set_line_width(cr, 2)
        cairo_stroke(cr)
    }

    private func foregroundColor() -> GdkRGBA {
        var color = GdkRGBA()
        gtk_widget_get_color(bytesArea.widget_ptr, &color)
        return color
    }

    private func collectGlyphs(ofRow row: Int, into runs: inout GlyphRuns) {
        let baseline = layout.baseline(ofRow: row)
        let start = row * layout.bytesPerRow
        let rowBytes = bytes[start..<min(start + layout.bytesPerRow, bytes.count)]

        let address = layout.formatAddress(baseAddress &+ UInt64(start))
        for (column, digit) in zip(0..., address.utf8) {
            runs.append(layout.glyph(digit, atColumn: column, baseline: baseline), style: .address)
        }

        for (index, byte) in zip(0..., rowBytes) {
            let hexColumn = layout.hexStartColumn + index * HexLayout.hexCellColumns
            let pending = selection?.caret == start + index ? pendingNibble : nil
            let style: GlyphStyle = pending == nil ? GlyphStyle(classifying: byte) : .pending
            runs.append(layout.glyph(HexLayout.hexDigits[Int(pending ?? byte >> 4)], atColumn: hexColumn, baseline: baseline), style: style)
            runs.append(layout.glyph(HexLayout.hexDigits[Int(byte & 0xf)], atColumn: hexColumn + 1, baseline: baseline), style: style)
            let asciiColumn = layout.asciiStartColumn + index
            runs.append(layout.glyph(HexLayout.asciiCode(for: byte), atColumn: asciiColumn, baseline: baseline), style: .ascii)
        }
    }

    private func installGestures() {
        let drag = GestureDrag()
        drag.set(button: 1)
        drag.onDragBegin { [weak self] _, x, y in
            MainActor.assumeIsolated {
                self?.beginDrag(atX: x, y: y)
            }
        }
        drag.onDragUpdate { [weak self] gesture, offsetX, offsetY in
            MainActor.assumeIsolated {
                self?.continueDrag(gesture, offsetX: offsetX, offsetY: offsetY)
            }
        }
        surface.add(controller: drag)

        let rightClick = GestureClick()
        rightClick.set(button: 3)
        rightClick.onPressed { [weak self] _, _, x, y in
            MainActor.assumeIsolated {
                self?.presentContextMenu(atX: x, y: y)
            }
        }
        surface.add(controller: rightClick)
    }

    private func beginDrag(atX x: Double, y: Double) {
        _ = surface.grabFocus()
        guard let cell = cell(atX: x, y: y) else { return }
        select(anchor: cell.index, caret: cell.index, section: cell.section)
    }

    private func continueDrag(_ gesture: GestureDragRef, offsetX: Double, offsetY: Double) {
        var startX = 0.0
        var startY = 0.0
        _ = gesture.getStartPoint(x: &startX, y: &startY)
        guard let anchor = cell(atX: startX, y: startY),
            let caret = cell(atX: startX + offsetX, y: startY + offsetY)
        else { return }
        select(anchor: anchor.index, caret: caret.index, section: anchor.section)
    }

    private func presentContextMenu(atX x: Double, y: Double) {
        guard !bytes.isEmpty else { return }
        if let cell = cell(atX: x, y: y), selection?.range.contains(cell.index) != true {
            select(anchor: cell.index, caret: cell.index, section: cell.section)
        }
        menuPoint = (x, y)
        ContextMenu.present([
            [
                .init("Copy Hex") { [weak self] in self?.copySelection(.hex) },
                .init("Copy ASCII") { [weak self] in self?.copySelection(.ascii) },
                .init("Copy Base64") { [weak self] in self?.copySelection(.base64) },
            ],
        ] + menuSections(), at: surface, x: x, y: y)
    }

    private func installKeyController() {
        let key = EventControllerKey()
        key.onKeyPressed { [weak self] _, keyval, _, state in
            MainActor.assumeIsolated {
                self?.handleKey(keyval: keyval, state: state) ?? false
            }
        }
        surface.add(controller: key)
    }

    private func handleKey(keyval: UInt, state: Gdk.ModifierType) -> Bool {
        guard !bytes.isEmpty else { return false }
        let key = Int32(truncatingIfNeeded: keyval)
        if let motion = caretMotion(for: key) {
            moveCaret(rows: motion.rows, columns: motion.columns, extending: state.contains(.shiftMask))
            return true
        }
        guard onWrite != nil, state.isDisjoint(with: [.controlMask, .altMask, .superMask]) else { return false }
        if key == Gdk.keyTab || key == Gdk.keyISOLeftTab {
            switchSection()
            return true
        }
        let typed = Gdk.keyvalToUnicode(keyval: Int(keyval))
        switch section {
        case .hex:
            guard let nibble = HexLayout.nibble(typedAs: typed) else { return false }
            type(nibble)
        case .ascii:
            guard let byte = HexLayout.byte(typedAs: typed) else { return false }
            write(byte)
        }
        return true
    }

    private func caretMotion(for keyval: Int32) -> (rows: Int, columns: Int)? {
        switch keyval {
        case Gdk.keyLeft: (0, -1)
        case Gdk.keyRight: (0, 1)
        case Gdk.keyUp: (-1, 0)
        case Gdk.keyDown: (1, 0)
        case Gdk.keyh, Gdk.keyH: onWrite == nil ? (0, -1) : nil
        case Gdk.keyl, Gdk.keyL: onWrite == nil ? (0, 1) : nil
        case Gdk.keyk, Gdk.keyK: onWrite == nil ? (-1, 0) : nil
        case Gdk.keyj, Gdk.keyJ: onWrite == nil ? (1, 0) : nil
        default: nil
        }
    }

    private func moveCaret(rows: Int, columns: Int, extending: Bool) {
        let row = min(max(caret / layout.bytesPerRow + rows, 0), layout.rowCount - 1)
        let column = caret % layout.bytesPerRow
        let newCaret = min(max(row * layout.bytesPerRow + column + columns, 0), bytes.count - 1)
        select(anchor: extending ? selection?.anchor ?? 0 : newCaret, caret: newCaret, section: section)
    }

    private func switchSection() {
        select(anchor: caret, caret: caret, section: section == .hex ? .ascii : .hex)
    }

    private func type(_ nibble: UInt8) {
        guard let high = pendingNibble else {
            pendingNibble = nibble
            bytesArea.queueDraw()
            return
        }
        write(high << 4 | nibble)
    }

    private func write(_ byte: UInt8) {
        let caret = caret
        onWrite?(caret, [byte])
        let next = min(caret + 1, bytes.count - 1)
        select(anchor: next, caret: next, section: section)
    }

    private var section: HexSection {
        selection?.section ?? .hex
    }

    private func applyContentSize() {
        if let fitting {
            fitting.follow(byteCount: bytes.count, baseAddress: baseAddress)
            surface.queueResize()
        } else {
            let width = Int(layout.contentWidth.rounded(.up))
            selectionLayer.setSizeRequest(width: width, height: max(40, Int(layout.contentHeight.rounded(.up))))
            widget.setSizeRequest(width: width, height: -1)
        }
    }

    private func cell(atX x: Double, y: Double) -> (index: Int, section: HexSection)? {
        guard let cell = layout.cell(atX: x, y: y) else { return nil }
        return (min(cell.index, bytes.count - 1), cell.section)
    }

    private func select(anchor: Int, caret: Int, section: HexSection) {
        selection = Selection(anchor: anchor, caret: caret, section: section)
        if pendingNibble != nil {
            pendingNibble = nil
            bytesArea.queueDraw()
        }
        showSelection()
        onCaretMove?(caret)
    }

    private func showSelection() {
        let bands = selection.map { layout.selectionBands(covering: $0.range) } ?? []
        for (band, rect) in zip(selectionBands, bands) {
            place(band, over: rect)
        }
        for band in selectionBands.dropFirst(bands.count) {
            band.visible = false
        }
        if onWrite != nil, let selection {
            place(caretBand, over: layout.cellRect(selection.caret, in: selection.section))
        } else {
            caretBand.visible = false
        }
    }

    private func place(_ band: Box, over rect: CGRect) {
        let pixelRect = rect.integral
        band.visible = true
        selectionLayer.move(widget: band, x: pixelRect.minX, y: pixelRect.minY)
        band.setSizeRequest(width: Int(pixelRect.width), height: Int(pixelRect.height))
    }

    private enum CopyFormat { case hex, ascii, base64 }

    private func copySelection(_ format: CopyFormat) {
        let slice = bytes[selection?.range ?? 0...(bytes.count - 1)]
        let text: String
        switch format {
        case .hex:
            text = slice.map { String(format: "%02X", $0) }.joined(separator: " ")
        case .ascii:
            text = String(decoding: slice.map(HexLayout.asciiCode), as: UTF8.self)
        case .base64:
            text = Data(slice).base64EncodedString()
        }
        Display.getDefault()?.clipboard.set(text: text)
    }

    private struct Selection {
        var anchor: Int
        var caret: Int
        var section: HexSection

        var range: ClosedRange<Int> { min(anchor, caret)...max(anchor, caret) }
    }
}

@MainActor
private final class HexFitting {
    private var byteCount: Int
    private var baseAddress: UInt64
    private var bytesPerRow = HexLayout.widestBytesPerRow
    private let onBytesPerRow: (Int) -> Void

    private static let key = "luma-hex-fitting"

    init(byteCount: Int, baseAddress: UInt64, onBytesPerRow: @escaping (Int) -> Void) {
        self.byteCount = byteCount
        self.baseAddress = baseAddress
        self.onBytesPerRow = onBytesPerRow
    }

    func frame(around surface: Widget) -> Box {
        let frame = Box(orientation: .vertical, spacing: 0)
        frame.append(child: surface)
        g_object_set_data_full(
            UnsafeMutableRawPointer(frame.widget_ptr).assumingMemoryBound(to: GObject.self), Self.key, Unmanaged.passRetained(self).toOpaque()
        ) { Unmanaged<HexFitting>.fromOpaque($0!).release() }
        gtk_widget_set_layout_manager(frame.widget_ptr, gtk_custom_layout_new(Self.requestMode, Self.measure, Self.allocate))
        return frame
    }

    func follow(byteCount: Int, baseAddress: UInt64) {
        self.byteCount = byteCount
        self.baseAddress = baseAddress
    }

    private static let requestMode: GtkCustomRequestModeFunc = { _ in GTK_SIZE_REQUEST_HEIGHT_FOR_WIDTH }

    private static let measure: GtkCustomMeasureFunc = { frame, orientation, forSize, minimum, natural, _, _ in
        nonisolated(unsafe) let frame = frame
        nonisolated(unsafe) let minimum = minimum
        nonisolated(unsafe) let natural = natural
        MainActor.assumeIsolated {
            let fitting = HexFitting.of(frame)
            let size = orientation == GTK_ORIENTATION_HORIZONTAL ? fitting.widths() : fitting.heights(forWidth: forSize)
            minimum?.pointee = size.minimum
            natural?.pointee = size.natural
        }
    }

    private static let allocate: GtkCustomAllocateFunc = { frame, width, height, _ in
        nonisolated(unsafe) let frame = frame
        MainActor.assumeIsolated {
            HexFitting.of(frame).fit(width: width)
            gtk_widget_allocate(gtk_widget_get_first_child(frame), width, height, -1, nil)
        }
    }

    private static func of(_ frame: UnsafeMutablePointer<GtkWidget>?) -> HexFitting {
        let data = g_object_get_data(UnsafeMutableRawPointer(frame)?.assumingMemoryBound(to: GObject.self), key)!
        return Unmanaged<HexFitting>.fromOpaque(data).takeUnretainedValue()
    }

    private func widths() -> (minimum: Int32, natural: Int32) {
        let narrowest = HexLayout(byteCount: byteCount, baseAddress: baseAddress, bytesPerRow: HexLayout.fittingBytesPerRow.last!)
        let widest = HexLayout(byteCount: byteCount, baseAddress: baseAddress)
        return (Int32(narrowest.contentWidth.rounded(.up)), Int32(widest.contentWidth.rounded(.up)))
    }

    private func heights(forWidth width: Int32) -> (minimum: Int32, natural: Int32) {
        let layout = width < 0
            ? HexLayout(byteCount: byteCount, baseAddress: baseAddress)
            : HexLayout.fitting(width: Double(width), byteCount: byteCount, baseAddress: baseAddress)
        let height = max(40, Int32(layout.contentHeight.rounded(.up)))
        return (height, height)
    }

    private func fit(width: Int32) {
        let chosen = HexLayout.fitting(width: Double(width), byteCount: byteCount, baseAddress: baseAddress).bytesPerRow
        guard chosen != bytesPerRow else { return }
        bytesPerRow = chosen
        onBytesPerRow(chosen)
    }
}

struct HexAnnotation {
    let id: UUID
    let range: Swift.Range<Int>
    let color: GdkRGBA
}

private enum HexSection {
    case hex
    case ascii
}

@MainActor
private struct HexLayout {
    let bytesPerRow: Int
    let rowCount: Int
    let addressDigits: Int

    static let widestBytesPerRow = 16
    static let fittingBytesPerRow = [widestBytesPerRow, 8, 4]
    static let maxSelectionBands = 6
    static let hexCellColumns = 3
    static let sectionGapColumns = 3
    static let marginX = 8.0
    static let marginY = 6.0
    static let hexDigits = Array("0123456789ABCDEF".utf8)

    private let metrics = HexMetrics.shared

    init(byteCount: Int, baseAddress: UInt64, bytesPerRow: Int = widestBytesPerRow) {
        self.bytesPerRow = bytesPerRow
        rowCount = (byteCount + bytesPerRow - 1) / bytesPerRow
        let lastRowAddress = baseAddress &+ UInt64(max(rowCount - 1, 0) * bytesPerRow)
        addressDigits = max(8, String(lastRowAddress, radix: 16).count)
    }

    static func fitting(width: Double, byteCount: Int, baseAddress: UInt64) -> HexLayout {
        let candidates = fittingBytesPerRow.map { HexLayout(byteCount: byteCount, baseAddress: baseAddress, bytesPerRow: $0) }
        return candidates.first { $0.contentWidth <= width } ?? candidates.last!
    }

    var hexStartColumn: Int { addressDigits + Self.sectionGapColumns }

    var asciiStartColumn: Int { hexStartColumn + hexColumnCount + Self.sectionGapColumns }

    private var hexColumnCount: Int { bytesPerRow * Self.hexCellColumns - 1 }

    var contentWidth: Double { Self.marginX * 2 + Double(asciiStartColumn + bytesPerRow) * metrics.advance }

    var contentHeight: Double { Self.marginY * 2 + Double(rowCount) * metrics.rowHeight }

    func formatAddress(_ address: UInt64) -> String {
        let hex = String(address, radix: 16, uppercase: true)
        return String(repeating: "0", count: addressDigits - hex.count) + hex
    }

    func baseline(ofRow row: Int) -> Double {
        top(ofRow: row) + metrics.baselineOffset
    }

    func glyph(_ code: UInt8, atColumn column: Int, baseline: Double) -> cairo_glyph_t {
        cairo_glyph_t(index: metrics.glyphIndex(for: code), x: x(ofColumn: column), y: baseline)
    }

    func selectionBands(covering range: ClosedRange<Int>) -> [CGRect] {
        let first = (row: range.lowerBound / bytesPerRow, column: range.lowerBound % bytesPerRow)
        let last = (row: range.upperBound / bytesPerRow, column: range.upperBound % bytesPerRow)
        if first.row == last.row {
            return bands(rows: first.row...first.row, columns: first.column...last.column)
        }
        var bands = bands(rows: first.row...first.row, columns: first.column...(bytesPerRow - 1))
        if last.row - first.row > 1 {
            bands += self.bands(rows: (first.row + 1)...(last.row - 1), columns: 0...(bytesPerRow - 1))
        }
        bands += self.bands(rows: last.row...last.row, columns: 0...last.column)
        return bands
    }

    func rowSpan(ofRow row: Int) -> (top: Double, height: Double) {
        (top(ofRow: row), metrics.rowHeight)
    }

    func appendOutline(of range: Swift.Range<Int>, byteCount: Int, to cr: UnsafeMutablePointer<cairo_t>) {
        let visible = range.clamped(to: 0..<byteCount)
        guard !visible.isEmpty else { return }
        appendOutline(of: visible, in: .hex, to: cr)
        appendOutline(of: visible, in: .ascii, to: cr)
    }

    func cell(atX x: Double, y: Double) -> (index: Int, section: HexSection)? {
        guard y >= Self.marginY else { return nil }
        let row = Int((y - Self.marginY) / metrics.rowHeight)
        guard row < rowCount, let cell = cell(atX: x) else { return nil }
        return (row * bytesPerRow + cell.column, cell.section)
    }

    static func nibble(typedAs code: guint32) -> UInt8? {
        guard let scalar = UnicodeScalar(code), let digit = Character(scalar).hexDigitValue else { return nil }
        return UInt8(digit)
    }

    static func byte(typedAs code: guint32) -> UInt8? {
        (0x20...0x7E).contains(code) ? UInt8(code) : nil
    }

    private func appendOutline(of range: Swift.Range<Int>, in section: HexSection, to cr: UnsafeMutablePointer<cairo_t>) {
        let first = cellRect(range.lowerBound, in: section)
        let last = cellRect(range.upperBound - 1, in: section)
        guard first.minY != last.minY else {
            cairo_rectangle(cr, first.minX, first.minY, last.maxX - first.minX, first.height)
            return
        }
        let left = cellRect(0, in: section).minX
        let right = cellRect(bytesPerRow - 1, in: section).maxX
        cairo_move_to(cr, first.minX, first.minY)
        cairo_line_to(cr, right, first.minY)
        cairo_line_to(cr, right, last.minY)
        cairo_line_to(cr, last.maxX, last.minY)
        cairo_line_to(cr, last.maxX, last.maxY)
        cairo_line_to(cr, left, last.maxY)
        cairo_line_to(cr, left, first.maxY)
        cairo_line_to(cr, first.minX, first.maxY)
        cairo_close_path(cr)
    }

    func cellRect(_ index: Int, in section: HexSection) -> CGRect {
        let row = index / bytesPerRow
        let column = index % bytesPerRow
        let top = top(ofRow: row)
        switch section {
        case .hex:
            let inset = metrics.advance / 4
            let x = x(ofColumn: hexStartColumn + column * Self.hexCellColumns) - inset
            return CGRect(x: x, y: top, width: 2 * metrics.advance + 2 * inset, height: metrics.rowHeight)
        case .ascii:
            return CGRect(x: x(ofColumn: asciiStartColumn + column), y: top, width: metrics.advance, height: metrics.rowHeight)
        }
    }

    private func bands(rows: ClosedRange<Int>, columns: ClosedRange<Int>) -> [CGRect] {
        let top = top(ofRow: rows.lowerBound)
        let height = Double(rows.count) * metrics.rowHeight
        let hexFirst = Double(hexStartColumn + columns.lowerBound * Self.hexCellColumns) - 0.5
        let hexLast = Double(hexStartColumn + columns.upperBound * Self.hexCellColumns) + 2.5
        let asciiFirst = Double(asciiStartColumn + columns.lowerBound)
        let asciiLast = Double(asciiStartColumn + columns.upperBound + 1)
        return [
            CGRect(x: x(ofColumn: hexFirst), y: top, width: (hexLast - hexFirst) * metrics.advance, height: height),
            CGRect(x: x(ofColumn: asciiFirst), y: top, width: (asciiLast - asciiFirst) * metrics.advance, height: height),
        ]
    }

    private func cell(atX x: Double) -> (column: Int, section: HexSection)? {
        let column = (x - Self.marginX) / metrics.advance
        let hexStart = Double(hexStartColumn)
        let hexEnd = hexStart + Double(hexColumnCount)
        let asciiStart = Double(asciiStartColumn)
        let asciiEnd = asciiStart + Double(bytesPerRow)

        if (hexStart..<hexEnd).contains(column) {
            let cellCenteredColumn = column - hexStart + 0.5
            return (Int(cellCenteredColumn) / Self.hexCellColumns, .hex)
        }
        if (asciiStart..<asciiEnd).contains(column) {
            return (Int(column - asciiStart), .ascii)
        }
        return nil
    }

    private func top(ofRow row: Int) -> Double {
        Self.marginY + Double(row) * metrics.rowHeight
    }

    private func x(ofColumn column: Int) -> Double {
        x(ofColumn: Double(column))
    }

    private func x(ofColumn column: Double) -> Double {
        Self.marginX + column * metrics.advance
    }

    static func asciiCode(for byte: UInt8) -> UInt8 {
        (0x20...0x7E).contains(byte) ? byte : UInt8(ascii: ".")
    }
}

private enum GlyphStyle: Int, CaseIterable {
    case address
    case zero
    case printable
    case control
    case high
    case ascii
    case pending

    init(classifying byte: UInt8) {
        switch byte {
        case 0x00: self = .zero
        case 0x20...0x7E: self = .printable
        case 0x01...0x1F, 0x7F: self = .control
        default: self = .high
        }
    }
}

private struct GlyphRuns {
    private var glyphs = Array(repeating: [cairo_glyph_t](), count: GlyphStyle.allCases.count)

    mutating func append(_ glyph: cairo_glyph_t, style: GlyphStyle) {
        glyphs[style.rawValue].append(glyph)
    }

    mutating func removeAll() {
        for style in GlyphStyle.allCases {
            glyphs[style.rawValue].removeAll(keepingCapacity: true)
        }
    }

    func show(on cr: UnsafeMutablePointer<cairo_t>, palette: GlyphPalette) {
        for style in GlyphStyle.allCases where !glyphs[style.rawValue].isEmpty {
            palette.color(for: style).setSource(on: cr)
            glyphs[style.rawValue].withUnsafeBufferPointer {
                cairo_show_glyphs(cr, $0.baseAddress, Int32($0.count))
            }
        }
    }
}

private struct GlyphPalette {
    let appearance: Appearance
    let foreground: GdkRGBA

    func color(for style: GlyphStyle) -> GdkRGBA {
        switch (style, appearance) {
        case (.address, .light): GdkRGBA(red: 0.15, green: 0.64, blue: 0.41, alpha: 1)
        case (.address, .dark): GdkRGBA(red: 0.36, green: 0.78, blue: 0.43, alpha: 0.9)
        case (.zero, _): faint
        case (.printable, .light): GdkRGBA(red: 0.13, green: 0.56, blue: 0.64, alpha: 1)
        case (.printable, .dark): GdkRGBA(red: 0.36, green: 0.82, blue: 0.66, alpha: 1)
        case (.control, .light): GdkRGBA(red: 0.78, green: 0.27, blue: 0.0, alpha: 1)
        case (.control, .dark): GdkRGBA(red: 0.95, green: 0.65, blue: 0.2, alpha: 1)
        case (.high, .light): GdkRGBA(red: 0.11, green: 0.44, blue: 0.85, alpha: 1)
        case (.high, .dark): GdkRGBA(red: 0.35, green: 0.78, blue: 0.92, alpha: 1)
        case (.ascii, _): dimmed
        case (.pending, .light): GdkRGBA(red: 0.55, green: 0.25, blue: 0.75, alpha: 1)
        case (.pending, .dark): GdkRGBA(red: 0.8, green: 0.6, blue: 0.95, alpha: 1)
        }
    }

    var dimmed: GdkRGBA { foreground.scalingAlpha(by: 0.6) }

    private var faint: GdkRGBA { foreground.scalingAlpha(by: 0.4) }
}

extension GdkRGBA {
    func scalingAlpha(by factor: Float) -> GdkRGBA {
        GdkRGBA(red: red, green: green, blue: blue, alpha: alpha * factor)
    }

    func setSource(on cr: UnsafeMutablePointer<cairo_t>) {
        cairo_set_source_rgba(cr, Double(red), Double(green), Double(blue), Double(alpha))
    }
}

@MainActor
private struct HexMetrics {
    let advance: Double
    let rowHeight: Double
    let baselineOffset: Double
    private let glyphIndices: [CUnsignedLong]

    static let shared = HexMetrics()

    private static let fontSize = 13.0
    private static let rowGap = 3.0
    #if os(Windows)
        private static let family = "Consolas"
    #else
        private static let family = "monospace"
    #endif

    private init() {
        let surface = cairo_image_surface_create(CAIRO_FORMAT_ARGB32, 1, 1)
        let cr = cairo_create(surface)!
        defer {
            cairo_destroy(cr)
            cairo_surface_destroy(surface)
        }
        Self.selectFont(on: cr)

        var fontExtents = cairo_font_extents_t()
        cairo_font_extents(cr, &fontExtents)
        var digitExtents = cairo_text_extents_t()
        cairo_text_extents(cr, "0", &digitExtents)

        advance = digitExtents.x_advance
        rowHeight = Self.lineHeight(on: cr).rounded(.up) + Self.rowGap
        baselineOffset = (rowHeight - fontExtents.ascent - fontExtents.descent) / 2 + fontExtents.ascent
        glyphIndices = Self.printableGlyphIndices(in: cairo_get_scaled_font(cr))
    }

    private static func lineHeight(on cr: UnsafeMutablePointer<cairo_t>) -> Double {
        let layout = pango_cairo_create_layout(cr)!
        defer { g_object_unref(layout) }
        let font = pango_font_description_from_string(family)!
        defer { pango_font_description_free(font) }
        pango_font_description_set_absolute_size(font, fontSize * Double(PANGO_SCALE))
        pango_layout_set_font_description(layout, font)
        pango_layout_set_text(layout, "0", -1)
        var height: Int32 = 0
        pango_layout_get_size(layout, nil, &height)
        return Double(height) / Double(PANGO_SCALE)
    }

    static func selectFont(on cr: UnsafeMutablePointer<cairo_t>) {
        cairo_select_font_face(cr, family, CAIRO_FONT_SLANT_NORMAL, CAIRO_FONT_WEIGHT_NORMAL)
        cairo_set_font_size(cr, fontSize)
    }

    func glyphIndex(for code: UInt8) -> CUnsignedLong {
        glyphIndices[Int(code)]
    }

    private static func printableGlyphIndices(in font: UnsafeMutablePointer<cairo_scaled_font_t>) -> [CUnsignedLong] {
        let printable = String(decoding: 0x20...0x7E, as: UTF8.self)
        var glyphs: UnsafeMutablePointer<cairo_glyph_t>?
        var glyphCount: Int32 = 0
        cairo_scaled_font_text_to_glyphs(font, 0, 0, printable, Int32(printable.utf8.count), &glyphs, &glyphCount, nil, nil, nil)
        defer { cairo_glyph_free(glyphs) }

        var indices = [CUnsignedLong](repeating: 0, count: 0x80)
        for (code, glyph) in zip(0x20..., UnsafeBufferPointer(start: glyphs, count: Int(glyphCount))) {
            indices[code] = glyph.index
        }
        return indices
    }
}
