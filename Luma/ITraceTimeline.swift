import LumaCore
import SwiftUI

struct ITraceTimeline: View {
    let reader: ITraceReader
    @Binding var selectedCallIndex: Int?
    var viewportToRestore: FlameChartViewport?
    var onViewportRestored: () -> Void = {}
    var onViewportChange: (FlameChartViewport) -> Void = { _ in }

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        FlameChart(
            reader: reader,
            selectedCallIndex: $selectedCallIndex,
            colorScheme: colorScheme,
            viewportToRestore: viewportToRestore,
            onViewportRestored: onViewportRestored,
            onViewportChange: onViewportChange)
            .frame(height: FlameChartView.preferredHeight(maximumDepth: reader.functionCalls.maximumDepth))
    }
}

private struct FlameChart: PlatformViewRepresentable {
    let reader: ITraceReader
    @Binding var selectedCallIndex: Int?
    let colorScheme: ColorScheme
    let viewportToRestore: FlameChartViewport?
    let onViewportRestored: () -> Void
    let onViewportChange: (FlameChartViewport) -> Void

    #if canImport(AppKit)
        func makeNSView(context: Context) -> FlameChartView {
            FlameChartView()
        }

        func updateNSView(_ view: FlameChartView, context: Context) {
            update(view)
        }
    #else
        func makeUIView(context: Context) -> FlameChartView {
            FlameChartView()
        }

        func updateUIView(_ view: FlameChartView, context: Context) {
            update(view)
        }
    #endif

    private func update(_ view: FlameChartView) {
        view.onSelect = { [binding = $selectedCallIndex] in binding.wrappedValue = $0 }
        view.onViewportChange = onViewportChange
        view.show(reader: reader, selectedCall: selectedCallIndex, colorScheme: colorScheme)
        if let viewportToRestore {
            view.restore(viewportToRestore)
            DispatchQueue.main.async(execute: onViewportRestored)
        }
    }
}

final class FlameChartView: PlatformView {
    var onSelect: (Int) -> Void = { _ in }

    private var reader: ITraceReader?
    private var selectedCall: Int?
    private var colorScheme: ColorScheme = .dark
    private var viewport = TimelineViewport()
    private var reportedViewport: FlameChartViewport?
    var onViewportChange: (FlameChartViewport) -> Void = { _ in }
    private var hoveredCall: Int?
    private var palette = FunctionPalette()
    private var overview = OverviewColumns()
    private var drag: Drag = .idle

    private static let overviewHeight: CGFloat = 14
    private static let overviewGap: CGFloat = 4
    private static let rowHeight: CGFloat = 16
    private static let maximumVisibleRows = 12
    private static let minimumLabelWidth: CGFloat = 24
    private static let dragThreshold: CGFloat = 3
    private static let labelAttributes: [NSAttributedString.Key: Any] = {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        return [.font: PlatformFont.systemFont(ofSize: 10), .paragraphStyle: paragraph]
    }()

    static func preferredHeight(maximumDepth: Int) -> CGFloat {
        overviewHeight + overviewGap + CGFloat(min(maximumDepth + 1, maximumVisibleRows)) * rowHeight
    }

    init() {
        super.init(frame: .zero)
        #if canImport(UIKit)
            isOpaque = false
            contentMode = .redraw
            installGestures()
        #endif
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("FlameChartView is not loaded from a nib")
    }

    func show(reader: ITraceReader, selectedCall: Int?, colorScheme: ColorScheme) {
        if reader.entryCount != self.reader?.entryCount {
            hover(nil)
        }
        if colorScheme != self.colorScheme {
            palette = FunctionPalette()
        }
        let selectionChanged = selectedCall != self.selectedCall
        self.reader = reader
        self.selectedCall = selectedCall
        self.colorScheme = colorScheme
        if selectionChanged, let selectedCall {
            reveal(selectedCall)
        }
        invalidate()
    }

    func restore(_ restored: FlameChartViewport) {
        guard let reader else { return }
        if let window = restored.window {
            viewport.frame(lowerBound: window.start, count: window.count, entryCount: reader.entryCount)
        } else {
            viewport.framing = .wholeTrace
        }
        viewport.depthOffset = restored.depthOffset
        clampDepthOffset()
        invalidate()
    }

    override func draw(_ rect: CGRect) {
        guard let reader else { return }
        let context = currentContext
        reportViewportIfMoved()
        drawOverview(of: reader, in: context)
        drawFlames(of: reader, in: context)
    }

    private func reportViewportIfMoved() {
        let current = viewport.flameChartViewport
        guard current != reportedViewport else { return }
        reportedViewport = current
        onViewportChange(current)
    }

    private func drawOverview(of reader: ITraceReader, in context: CGContext) {
        let area = overviewArea
        context.saveGState()
        context.addPath(CGPath(roundedRect: area, cornerWidth: 3, cornerHeight: 3, transform: nil))
        context.clip()
        context.setFillColor(backdropColor)
        context.fill(area)

        overview.update(for: reader, width: Int(area.width))
        let nameIDs = overview.nameIDs
        func fillRun(_ columns: Range<Int>) {
            context.setFillColor(palette.color(ofNameID: nameIDs[columns.lowerBound], in: reader.functionCalls, scheme: colorScheme))
            context.fill(CGRect(x: CGFloat(columns.lowerBound), y: area.minY, width: CGFloat(columns.count), height: area.height))
        }
        var runStart = 0
        for column in nameIDs.indices where nameIDs[column] != nameIDs[runStart] {
            fillRun(runStart..<column)
            runStart = column
        }
        fillRun(runStart..<nameIDs.count)

        let window = viewport.window(entryCount: reader.entryCount)
        let scale = area.width / CGFloat(reader.entryCount)
        let visible = CGRect(
            x: CGFloat(window.lowerBound) * scale, y: area.minY, width: max(CGFloat(window.count) * scale, 2), height: area.height)
        context.setFillColor(overviewShadeColor)
        context.fill(CGRect(x: area.minX, y: area.minY, width: visible.minX - area.minX, height: area.height))
        context.fill(CGRect(x: visible.maxX, y: area.minY, width: area.maxX - visible.maxX, height: area.height))
        context.setStrokeColor(emphasisColor)
        context.setLineWidth(1)
        context.stroke(visible.insetBy(dx: 0.5, dy: 0.5))

        if let selectedCall {
            let marker = CGFloat(reader.functionCalls[selectedCall].startIndex) * scale
            context.setFillColor(emphasisColor)
            context.fill(CGRect(x: min(max(marker - 1, 0), area.maxX - 2), y: area.minY, width: 2, height: area.height))
        }
        context.restoreGState()
    }

    private func drawFlames(of reader: ITraceReader, in context: CGContext) {
        let area = flameArea
        let calls = reader.functionCalls
        let window = viewport.window(entryCount: reader.entryCount)
        let firstRow = Int(viewport.depthOffset / Self.rowHeight)
        let rows = firstRow...(firstRow + Int((area.height / Self.rowHeight).rounded(.up)))
        let labelColor = self.labelColor

        context.saveGState()
        context.clip(to: area)
        context.setFillColor(backdropColor)
        context.fill(area)

        let visibleEntries = Int(window.lowerBound)..<Int((window.lowerBound + window.count).rounded(.up))
        calls.forEachCall(overlapping: visibleEntries, minimumEntryCount: minimumVisibleEntryCount(in: window)) { position in
            let depth = calls.depth(ofCallAt: position)
            guard rows.contains(depth) else { return }
            let call = calls[position]
            let rect = bar(of: call, atDepth: depth, in: window)
            context.setFillColor(palette.color(ofNameID: calls.functionNameID(ofCallAt: position), in: calls, scheme: colorScheme))
            context.fill(rect.width > 3 ? rect.insetBy(dx: 0.5, dy: 0.5) : rect)
            if position == hoveredCall {
                context.setFillColor(CGColor(gray: 1, alpha: 0.25))
                context.fill(rect)
            }
            drawLabel(call.shortName, in: rect.intersection(area), color: labelColor)
        }

        if let selectedCall {
            let rect = bar(of: calls[selectedCall], atDepth: calls.depth(ofCallAt: selectedCall), in: window)
            let outline = CGRect(x: rect.minX, y: rect.minY, width: max(rect.width, 2), height: rect.height)
            context.setStrokeColor(emphasisColor)
            context.setLineWidth(1.5)
            context.stroke(outline.insetBy(dx: 0.75, dy: 0.75))
        }
        context.restoreGState()

        drawDepthScroller(maximumDepth: calls.maximumDepth, in: context)
    }

    private func drawLabel(_ name: String, in rect: CGRect, color: PlatformColor) {
        guard rect.width >= Self.minimumLabelWidth else { return }
        var attributes = Self.labelAttributes
        attributes[.foregroundColor] = color
        let textRect = CGRect(x: rect.minX + 3, y: rect.minY + 1.5, width: rect.width - 6, height: rect.height - 2)
        (name as NSString).draw(in: textRect, withAttributes: attributes)
    }

    private func drawDepthScroller(maximumDepth: Int, in context: CGContext) {
        let area = flameArea
        let contentHeight = CGFloat(maximumDepth + 1) * Self.rowHeight
        guard contentHeight > area.height else { return }
        let knobHeight = max(area.height * area.height / contentHeight, 12)
        let knobY = area.minY + (area.height - knobHeight) * viewport.depthOffset / (contentHeight - area.height)
        let knob = CGRect(x: area.maxX - 5, y: knobY, width: 3, height: knobHeight)
        context.setFillColor(emphasisColor.copy(alpha: 0.45)!)
        context.addPath(CGPath(roundedRect: knob, cornerWidth: 1.5, cornerHeight: 1.5, transform: nil))
        context.fillPath()
    }

    private func bar(of call: TraceFunctionCall, atDepth depth: Int, in window: TimelineViewport.Window) -> CGRect {
        let scale = bounds.width / CGFloat(window.count)
        let minX = max(CGFloat(Double(call.startIndex) - window.lowerBound) * scale, -1)
        let maxX = min(CGFloat(Double(call.endIndex) - window.lowerBound) * scale, bounds.width + 1)
        let y = flameArea.minY + CGFloat(depth) * Self.rowHeight - viewport.depthOffset
        return CGRect(x: minX, y: y, width: maxX - minX, height: Self.rowHeight)
    }

    private func minimumVisibleEntryCount(in window: TimelineViewport.Window) -> Int {
        max(1, Int(window.count / Double(bounds.width * pixelsPerPoint)))
    }

    private func call(at point: CGPoint) -> Int? {
        guard let reader, flameArea.contains(point) else { return nil }
        let window = viewport.window(entryCount: reader.entryCount)
        let entry = Int(window.lowerBound + Double(point.x / bounds.width) * window.count)
        guard let innermost = reader.callIndex(containing: min(entry, reader.entryCount - 1)) else { return nil }
        let calls = reader.functionCalls
        let depth = Int((point.y - flameArea.minY + viewport.depthOffset) / Self.rowHeight)
        let hit = sequence(first: innermost) { calls.parent(ofCallAt: $0) }.first { calls.depth(ofCallAt: $0) <= depth }
        guard let hit, calls.depth(ofCallAt: hit) == depth, calls.entryCount(ofCallAt: hit) >= minimumVisibleEntryCount(in: window)
        else { return nil }
        return hit
    }

    private func select(_ call: Int, zoomingToFit zoom: Zoom) {
        if case .fit = zoom {
            zoomToFit(call)
        }
        onSelect(call)
    }

    private func navigate(_ navigation: CallNavigation) {
        guard let reader, let selectedCall, let target = reader.functionCalls.call(navigation, from: selectedCall) else { return }
        onSelect(target)
    }

    private func reveal(_ position: Int) {
        guard let reader else { return }
        let call = reader.functionCalls[position]
        let window = viewport.window(entryCount: reader.entryCount)
        let isVisible = Double(call.endIndex) > window.lowerBound && Double(call.startIndex) < window.lowerBound + window.count
        if !isVisible {
            let lowerBound = Double(call.entryCount) <= window.count
                ? Double(call.startIndex) + Double(call.entryCount) / 2 - window.count / 2
                : Double(call.startIndex) - window.count / 10
            viewport.frame(lowerBound: lowerBound, count: window.count, entryCount: reader.entryCount)
        }
        revealDepth(reader.functionCalls.depth(ofCallAt: position))
    }

    private func zoomToFit(_ position: Int) {
        guard let reader else { return }
        let call = reader.functionCalls[position]
        let margin = Double(call.entryCount) / 20
        viewport.frame(lowerBound: Double(call.startIndex) - margin, count: Double(call.entryCount) + margin * 2, entryCount: reader.entryCount)
        revealDepth(reader.functionCalls.depth(ofCallAt: position))
        invalidate()
    }

    private func revealDepth(_ depth: Int) {
        let top = CGFloat(depth) * Self.rowHeight
        if top < viewport.depthOffset {
            viewport.depthOffset = top
        } else if top + Self.rowHeight > viewport.depthOffset + flameArea.height {
            viewport.depthOffset = top + Self.rowHeight - flameArea.height
        }
        clampDepthOffset()
    }

    private func zoom(by factor: Double, around x: CGFloat) {
        guard let reader else { return }
        let window = viewport.window(entryCount: reader.entryCount)
        let fraction = Double(x / bounds.width)
        let anchor = window.lowerBound + fraction * window.count
        let count = window.count / factor
        viewport.frame(lowerBound: anchor - fraction * count, count: count, entryCount: reader.entryCount)
        invalidate()
    }

    private func scroll(by delta: CGSize) {
        guard let reader else { return }
        let window = viewport.window(entryCount: reader.entryCount)
        let entriesPerPoint = window.count / Double(bounds.width)
        viewport.frame(lowerBound: window.lowerBound - Double(delta.width) * entriesPerPoint, count: window.count, entryCount: reader.entryCount)
        viewport.depthOffset -= delta.height
        clampDepthOffset()
        invalidate()
    }

    private func pan(from start: TimelineViewport, by delta: CGSize) {
        viewport = start
        scroll(by: delta)
    }

    private func scrub(toOverviewX x: CGFloat) {
        guard let reader else { return }
        let window = viewport.window(entryCount: reader.entryCount)
        let center = Double(x / overviewArea.width) * Double(reader.entryCount)
        viewport.frame(lowerBound: center - window.count / 2, count: window.count, entryCount: reader.entryCount)
        invalidate()
    }

    private func hover(_ call: Int?) {
        guard call != hoveredCall else { return }
        hoveredCall = call
        #if canImport(AppKit)
            removeAllToolTips()
            if let call, let reader {
                let calls = reader.functionCalls
                let rect = bar(of: calls[call], atDepth: calls.depth(ofCallAt: call), in: viewport.window(entryCount: reader.entryCount))
                addToolTip(rect.intersection(flameArea), owner: self, userData: nil)
            }
        #endif
        invalidate()
    }

    private func clampDepthOffset() {
        guard let reader else { return }
        let contentHeight = CGFloat(reader.functionCalls.maximumDepth + 1) * Self.rowHeight
        viewport.depthOffset = min(max(viewport.depthOffset, 0), max(contentHeight - flameArea.height, 0))
    }

    private var overviewArea: CGRect {
        CGRect(x: 0, y: 0, width: bounds.width, height: Self.overviewHeight)
    }

    private var flameArea: CGRect {
        let top = Self.overviewHeight + Self.overviewGap
        return CGRect(x: 0, y: top, width: bounds.width, height: bounds.height - top)
    }

    private var backdropColor: CGColor {
        colorScheme == .dark ? CGColor(gray: 0, alpha: 0.7) : CGColor(gray: 0.9, alpha: 1)
    }

    private var overviewShadeColor: CGColor {
        colorScheme == .dark ? CGColor(gray: 0, alpha: 0.55) : CGColor(gray: 1, alpha: 0.6)
    }

    private var emphasisColor: CGColor {
        colorScheme == .dark ? CGColor(gray: 1, alpha: 0.95) : CGColor(gray: 0, alpha: 0.8)
    }

    private var labelColor: PlatformColor {
        colorScheme == .dark ? PlatformColor(white: 1, alpha: 0.85) : PlatformColor(white: 0, alpha: 0.75)
    }

    private enum Drag {
        case idle
        case scrubbingOverview
        case pressed(origin: CGPoint, viewport: TimelineViewport)
        case panning(origin: CGPoint, viewport: TimelineViewport)
    }

    private enum Zoom {
        case unchanged
        case fit
    }

    #if canImport(AppKit)
        override var isFlipped: Bool { true }
        override var acceptsFirstResponder: Bool { true }

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func layout() {
            super.layout()
            clampDepthOffset()
            needsDisplay = true
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            for area in trackingAreas {
                removeTrackingArea(area)
            }
            addTrackingArea(
                NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
        }

        override func mouseMoved(with event: NSEvent) {
            hover(call(at: location(of: event)))
        }

        override func mouseExited(with event: NSEvent) {
            hover(nil)
        }

        override func mouseDown(with event: NSEvent) {
            window?.makeFirstResponder(self)
            let point = location(of: event)
            if overviewArea.contains(point) {
                drag = .scrubbingOverview
                scrub(toOverviewX: point.x)
            } else {
                drag = .pressed(origin: point, viewport: viewport)
            }
        }

        override func mouseDragged(with event: NSEvent) {
            let point = location(of: event)
            switch drag {
            case .idle:
                break
            case .scrubbingOverview:
                scrub(toOverviewX: point.x)
            case .pressed(let origin, let start):
                guard hypot(point.x - origin.x, point.y - origin.y) >= Self.dragThreshold else { return }
                drag = .panning(origin: origin, viewport: start)
                pan(from: start, by: CGSize(width: point.x - origin.x, height: point.y - origin.y))
            case .panning(let origin, let start):
                pan(from: start, by: CGSize(width: point.x - origin.x, height: point.y - origin.y))
            }
        }

        override func mouseUp(with event: NSEvent) {
            if case .pressed = drag, let call = call(at: location(of: event)) {
                select(call, zoomingToFit: event.clickCount == 2 ? .fit : .unchanged)
            }
            drag = .idle
        }

        override func scrollWheel(with event: NSEvent) {
            let unit: CGFloat = event.hasPreciseScrollingDeltas ? 1 : Self.rowHeight
            if event.modifierFlags.contains(.command) {
                zoom(by: exp(Double(event.scrollingDeltaY * unit) / 100), around: location(of: event).x)
            } else {
                scroll(by: CGSize(width: event.scrollingDeltaX * unit, height: event.scrollingDeltaY * unit))
            }
        }

        override func magnify(with event: NSEvent) {
            zoom(by: 1 + event.magnification, around: location(of: event).x)
        }

        override func keyDown(with event: NSEvent) {
            switch event.keyCode {
            case 123: navigate(.previousSibling)
            case 124: navigate(.nextSibling)
            case 125: navigate(.firstChild)
            case 126: navigate(.parent)
            default: super.keyDown(with: event)
            }
        }

        private func location(of event: NSEvent) -> CGPoint {
            convert(event.locationInWindow, from: nil)
        }

        private var currentContext: CGContext {
            NSGraphicsContext.current!.cgContext
        }

        private var pixelsPerPoint: CGFloat {
            window?.backingScaleFactor ?? 2
        }

        private func invalidate() {
            needsDisplay = true
        }
    #else
        override func layoutSubviews() {
            super.layoutSubviews()
            clampDepthOffset()
            setNeedsDisplay()
        }

        private func installGestures() {
            let doubleTap = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap(_:)))
            doubleTap.numberOfTapsRequired = 2
            addGestureRecognizer(doubleTap)
            addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(handleTap(_:))))
            addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:))))
            addGestureRecognizer(UIPinchGestureRecognizer(target: self, action: #selector(handlePinch(_:))))
        }

        @objc private func handleTap(_ gesture: UITapGestureRecognizer) {
            let point = gesture.location(in: self)
            if overviewArea.contains(point) {
                scrub(toOverviewX: point.x)
            } else if let call = call(at: point) {
                select(call, zoomingToFit: .unchanged)
            }
        }

        @objc private func handleDoubleTap(_ gesture: UITapGestureRecognizer) {
            guard let call = call(at: gesture.location(in: self)) else { return }
            select(call, zoomingToFit: .fit)
        }

        @objc private func handlePan(_ gesture: UIPanGestureRecognizer) {
            let translation = gesture.translation(in: self)
            scroll(by: CGSize(width: translation.x, height: translation.y))
            gesture.setTranslation(.zero, in: self)
        }

        @objc private func handlePinch(_ gesture: UIPinchGestureRecognizer) {
            zoom(by: gesture.scale, around: gesture.location(in: self).x)
            gesture.scale = 1
        }

        private var currentContext: CGContext {
            UIGraphicsGetCurrentContext()!
        }

        private var pixelsPerPoint: CGFloat {
            traitCollection.displayScale
        }

        private func invalidate() {
            setNeedsDisplay()
        }
    #endif
}

#if canImport(AppKit)
    extension FlameChartView: NSViewToolTipOwner {
        func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint, userData data: UnsafeMutableRawPointer?) -> String {
            guard let reader, let hoveredCall else { return "" }
            let calls = reader.functionCalls
            let inclusive = calls.entryCount(ofCallAt: hoveredCall).formatted()
            let own = calls.ownEntryCount(ofCallAt: hoveredCall).formatted()
            return "\(calls[hoveredCall].functionName)\n\(inclusive) blocks, \(own) own"
        }
    }
#endif

private struct TimelineViewport {
    var framing: Framing = .wholeTrace
    var depthOffset: CGFloat = 0

    enum Framing {
        case wholeTrace
        case entries(Window)
    }

    struct Window {
        let lowerBound: Double
        let count: Double
    }

    private static let minimumEntryCount: Double = 10

    func window(entryCount: Int) -> Window {
        switch framing {
        case .wholeTrace: Window(lowerBound: 0, count: Double(entryCount))
        case .entries(let window): window
        }
    }

    var flameChartViewport: FlameChartViewport {
        switch framing {
        case .wholeTrace:
            FlameChartViewport(window: nil, depthOffset: depthOffset)
        case .entries(let window):
            FlameChartViewport(window: .init(start: window.lowerBound, count: window.count), depthOffset: depthOffset)
        }
    }

    mutating func frame(lowerBound: Double, count: Double, entryCount: Int) {
        let total = Double(entryCount)
        let clampedCount = min(max(count, Self.minimumEntryCount), total)
        framing = clampedCount >= total
            ? .wholeTrace
            : .entries(Window(lowerBound: min(max(lowerBound, 0), total - clampedCount), count: clampedCount))
    }
}

private struct FunctionPalette {
    private var colors: [Int: CGColor] = [:]

    mutating func color(ofNameID nameID: Int, in calls: TraceFunctionCalls, scheme: ColorScheme) -> CGColor {
        if let color = colors[nameID] {
            return color
        }
        let color = PlatformColor(
            hue: Self.hue(of: calls.functionName(forID: nameID)),
            saturation: scheme == .dark ? 0.7 : 0.6,
            brightness: scheme == .dark ? 0.55 : 0.8,
            alpha: 1
        ).cgColor
        colors[nameID] = color
        return color
    }

    private static func hue(of name: String) -> CGFloat {
        var hash: UInt64 = 5381
        for byte in name.utf8 {
            hash = hash &* 33 &+ UInt64(byte)
        }
        return CGFloat(hash % 360) / 360
    }
}

private struct OverviewColumns {
    private(set) var nameIDs: [Int] = []
    private var entryCount = 0

    mutating func update(for reader: ITraceReader, width: Int) {
        guard width != nameIDs.count || reader.entryCount != entryCount else { return }
        entryCount = reader.entryCount
        nameIDs = (0..<width).map { column in
            let entry = min(Int((Double(column) + 0.5) / Double(width) * Double(reader.entryCount)), reader.entryCount - 1)
            return reader.functionCalls.functionNameID(ofCallAt: reader.callIndex(containing: entry)!)
        }
    }
}

