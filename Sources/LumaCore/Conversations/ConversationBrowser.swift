import Foundation

@MainActor
public final class ConversationBrowser {
    public var geometry: ConversationGeometry
    public var following = ConversationFollowing.newest
    public var onLayoutChanged: (ConversationLayoutChange?) -> Void = { _ in }
    public var onMinimapChanged: () -> Void = {}
    public var onScroll: (ConversationScroll) -> Void = { _ in }
    public var onSelectEvents: ([RuntimeEvent.ID]) -> Void = { _ in }
    public var onSelectStream: (UUID) -> Void = { _ in }
    public var onHiddenStreamsChanged: () -> Void = {}
    public private(set) var layout: ConversationLayout?
    public private(set) var viewport = ConversationFrame(x: 0, y: 0, width: 0, height: 0)
    public private(set) var hiddenStreams: Set<UUID> = []
    public private(set) var focused: ConversationEntryID?
    public private(set) var hovered: ConversationEntryID?
    public private(set) var hoveredHeading: ConversationHeadingSpot?
    private weak var engine: Engine?
    private var filter = EventFilter()
    private var selectedEvents: Set<RuntimeEvent.ID> = []
    private var selected: Set<ConversationEntryID> = []
    private var revealing: (id: ConversationEntryID, placement: ConversationPlacement)?
    private var minimapRefresh: Task<Void, Never>?

    public init(geometry: ConversationGeometry) {
        self.geometry = geometry
    }

    public func open(engine: Engine, filter: EventFilter) {
        self.engine = engine
        self.filter = filter
        guard layout == nil else { return admit() }
        let layout = engine.conversationLayout(filter: filter, hiding: hiddenStreams, metrics: Self.layoutMetrics)
        layout.onChange = { [weak self] change in self?.layoutChanged(change) }
        self.layout = layout
        layoutChanged(nil)
    }

    public func close() {
        layout = nil
        focused = nil
        hovered = nil
    }

    public func show(filter: EventFilter) {
        self.filter = filter
        admit()
    }

    public func hide(stream: UUID) {
        hiddenStreams.insert(stream)
        admit()
        onHiddenStreamsChanged()
    }

    public func showHiddenStreams() {
        hiddenStreams.removeAll()
        admit()
        onHiddenStreamsChanged()
    }

    public func show(selection events: [RuntimeEvent.ID], revealing: ConversationRevealing) {
        selectedEvents = Set(events)
        refreshSelection()
        guard let layout else { return }
        if focused.map({ !selected.contains($0) }) ?? true {
            focused = events.lazy.compactMap { layout.items(holding: $0).first?.id }.first
        }
        if case .centered = revealing, let focused {
            reveal(focused, .centered)
        }
    }

    public func resized(to viewport: ConversationFrame) {
        self.viewport = viewport
        onMinimapChanged()
        if let revealing {
            reveal(revealing.id, revealing.placement)
        } else if following == .newest {
            scrollToNewest()
        }
    }

    public func scrolled(to viewport: ConversationFrame) {
        self.viewport = viewport
    }

    public func scrollToNewest() {
        guard let layout else { return }
        let x = layout.newestItem.flatMap { item -> Double? in
            guard case .column = item.span else { return nil }
            let left = geometry.x(of: item.rect.x)
            return min(max(viewport.x, left + geometry.column + geometry.gap - viewport.width), left - geometry.gap)
        }
        onScroll(ConversationScroll(x: x, y: max(contentSize.height - viewport.height, 0)))
    }

    public func center(on point: ConversationPoint) {
        onScroll(
            ConversationScroll(
                x: geometry.x(of: point.x) - viewport.width / 2, y: geometry.top + point.y * geometry.line - viewport.height / 2))
    }

    public var contentSize: ConversationSize {
        guard let layout else { return ConversationSize(width: 0, height: 0) }
        return ConversationSize(
            width: geometry.gap + layout.width * geometry.pitch, height: geometry.top + layout.height * geometry.line + geometry.gap)
    }

    public var minimapSize: ConversationSize? {
        guard let layout, !viewport.isEmpty else { return nil }
        let content = contentSize
        guard content.width > viewport.width || content.height > viewport.height else { return nil }
        return layout.minimap.size(fitting: ConversationSize(width: viewport.width, height: viewport.height))
    }

    public var shownRect: ConversationRect {
        geometry.rect(of: viewport)
    }

    public var focusDescription: String? {
        guard let focused, let text = layout?.text(of: focused) else { return nil }
        return ([text.headline] + text.fields.map { "\($0.name): \($0.value)" }).joined(separator: "\n")
    }

    public static let layoutMetrics = ConversationLayout.Metrics(bytesPerHexLine: 8)

    private var admission: ConversationAdmission {
        engine!.conversationAdmission(for: filter, hiding: hiddenStreams)
    }

    private func admit() {
        layout?.admission = admission
    }

    private func layoutChanged(_ change: ConversationLayoutChange?) {
        if change?.isReset ?? true {
            refreshSelection()
        }
        onLayoutChanged(change)
        if following == .newest {
            scrollToNewest()
        }
        scheduleMinimapRefresh()
    }

    private func refreshSelection() {
        guard let layout else { return }
        selected = Set(selectedEvents.flatMap { layout.items(holding: $0).map(\.id) })
    }

    private func scheduleMinimapRefresh() {
        guard minimapRefresh == nil else { return }
        minimapRefresh = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: Self.minimapRefreshInterval)
            self?.minimapRefresh = nil
            self?.onMinimapChanged()
        }
    }

    private static let minimapRefreshInterval: UInt64 = 200_000_000

    public func press(at x: Double, _ y: Double, clicks: ConversationClicks) {
        guard let item = item(at: x, y) else { return }
        switch clicks {
        case .single:
            choose(item.id, revealing: nil)
        case .double:
            selectStream(of: item.id)
        }
    }

    public func hover(at location: (x: Double, y: Double)?) -> ConversationRedraw {
        let id = location.flatMap { item(at: $0.x, $0.y)?.id }
        guard id != hovered else { return .unchanged }
        hovered = id
        return .needed
    }

    public func menuEvent(at x: Double, _ y: Double) -> RuntimeEvent.ID? {
        guard let id = item(at: x, y)?.id ?? focused, let layout else { return nil }
        if !selected.contains(id) {
            choose(id, revealing: nil)
        }
        return layout.events(of: id).first
    }

    public func frame(ofItemAt x: Double, _ y: Double) -> ConversationFrame? {
        guard let item = item(at: x, y) else { return nil }
        let frame = geometry.frame(of: item.rect)
        return ConversationFrame(x: frame.x - viewport.x, y: frame.y - viewport.y, width: frame.width, height: frame.height)
    }

    public func press(_ key: ConversationKey) -> ConversationKeyOutcome {
        switch key {
        case .arrow(let direction):
            return step(direction)
        case .activate:
            guard let focused, layout?.stream(of: focused) != nil else { return .ignored }
            selectStream(of: focused)
            return .handled
        }
    }

    private func step(_ direction: ConversationDirection) -> ConversationKeyOutcome {
        guard let layout else { return .ignored }
        guard let current = focused.flatMap({ layout.item($0) })?.id else {
            guard let first = layout.firstItem(below: (viewport.y - geometry.top) / geometry.line) else { return .ignored }
            choose(first.id, revealing: .nearest)
            return .handled
        }
        if let next = layout.neighbour(of: current, toward: direction) {
            choose(next.id, revealing: .nearest)
        }
        return .handled
    }

    private func choose(_ id: ConversationEntryID, revealing placement: ConversationPlacement?) {
        guard let layout else { return }
        focused = id
        if let placement {
            reveal(id, placement)
        }
        onSelectEvents(layout.events(of: id))
    }

    private func selectStream(of id: ConversationEntryID) {
        guard let stream = layout?.stream(of: id) else { return }
        onSelectStream(stream.id)
    }

    private func reveal(_ id: ConversationEntryID, _ placement: ConversationPlacement) {
        guard let item = layout?.item(id) else { return }
        revealing = (id, placement)
        let frame = geometry.frame(of: item.rect)
        switch placement {
        case .centered:
            onScroll(
                ConversationScroll(
                    x: frame.x + frame.width / 2 - viewport.width / 2,
                    y: frame.y + min(frame.height, viewport.height) / 2 - viewport.height / 2))
        case .nearest:
            onScroll(
                ConversationScroll(
                    x: min(max(viewport.x, frame.maxX + geometry.gap - viewport.width), frame.x - geometry.gap),
                    y: min(max(viewport.y, frame.maxY + geometry.gap - viewport.height), frame.y - geometry.gap)))
        }
    }

    private func item(at x: Double, _ y: Double) -> ConversationItem? {
        let point = geometry.point(at: x + viewport.x, y + viewport.y)
        guard let item = layout?.item(at: point) else { return nil }
        return item.span == .allColumns || !geometry.isInGap(point) ? item : nil
    }

    public func pressHeading(at x: Double) {
        guard let layout, let spot = headingSpot(at: x) else { return }
        switch spot {
        case .heading(let index):
            onSelectStream(layout.columns[index].id)
        case .closer(let index):
            hoveredHeading = nil
            hide(stream: layout.columns[index].id)
        }
    }

    public func hoverHeading(at x: Double?) -> ConversationRedraw {
        let spot = x.flatMap(headingSpot)
        guard spot != hoveredHeading else { return .unchanged }
        hoveredHeading = spot
        return .needed
    }

    private func headingSpot(at x: Double) -> ConversationHeadingSpot? {
        guard let layout else { return nil }
        let lane = (x + viewport.x - geometry.gap) / geometry.pitch
        let index = Int(lane.rounded(.down))
        let offset = (lane - Double(index)) * geometry.pitch
        guard lane >= 0, index < layout.columns.count, offset < geometry.column else { return nil }
        return offset > geometry.column - geometry.line - 8 ? .closer(index) : .heading(index)
    }
}

extension ConversationBrowser {
    public func backdrop(palette: ConversationPalette) -> [ConversationFill] {
        guard let layout else { return [] }
        let visible = visibleRect
        let first = max(Int(visible.x.rounded(.down)), 0)
        let last = min(Int((visible.x + visible.width).rounded(.up)), layout.columns.count)
        let lanes = (first..<max(first, last)).map { column in
            ConversationFill(
                frame: ConversationFrame(
                    x: geometry.x(of: Double(column)) - geometry.gap / 4, y: 0, width: geometry.column + geometry.gap / 2,
                    height: viewport.maxY),
                color: palette.lane)
        }
        let bandLines = layout.rulerMarks(in: visible.y..<(visible.y + visible.height)).dropFirst().map { mark in
            ConversationFill(
                frame: ConversationFrame(
                    x: 0, y: geometry.top + (mark.y - Self.layoutMetrics.bandSpacing / 2) * geometry.line, width: viewport.maxX, height: 1),
                color: palette.bandLine)
        }
        return lanes + bandLines
    }

    public var visibleItems: [ConversationItem] {
        layout?.items(in: visibleRect) ?? []
    }

    private var visibleRect: ConversationRect {
        let shown = geometry.rect(of: viewport)
        return ConversationRect(x: shown.x, y: shown.y, width: shown.width + 1, height: shown.height + 1)
    }

    public func face(of item: ConversationItem) -> ConversationCardFace? {
        guard let layout, let engine else { return nil }
        return ConversationCardFace(of: item, in: layout, engine: engine)
    }

    public func look(of item: ConversationItem, palette: ConversationPalette) -> ConversationCardLook {
        let frame = geometry.frame(of: item.rect)
        let tone = palette.tone(item.tone)
        let isSelected = selected.contains(item.id)
        let isPartner = partners.contains(item.id)
        let header = item.span == .allColumns || item.lines.total == 1 ? frame.height : (Self.layoutMetrics.cardPadding + 1) * geometry.line
        var fills: [ConversationFill]
        let textLeft: Double
        let outlineAlpha: Double
        switch item.span {
        case .column:
            fills = streamCardFills(of: item, frame: frame, header: header, tone: tone, palette: palette)
            textLeft = frame.x + geometry.inset
            outlineAlpha = 0.7
        case .allColumns:
            fills = [ConversationFill(frame: frame, color: palette.note.mixed(with: tone, by: 0.08))]
            textLeft = max(frame.x, viewport.x + geometry.gap) + geometry.inset
            outlineAlpha = 0.35
        }
        if isSelected {
            fills.append(ConversationFill(frame: frame, color: palette.accent.with(alpha: 0.12)))
        } else if item.id == hovered {
            fills.append(ConversationFill(frame: frame, color: palette.text.with(alpha: 0.04)))
        }
        return ConversationCardLook(
            frame: frame, fills: fills,
            outline: ConversationStroke(
                width: isSelected ? 2 : 1, color: isSelected || isPartner ? palette.accent : tone.with(alpha: outlineAlpha)),
            tone: tone, textLeft: textLeft, textWidth: textWidth(of: item, frame: frame),
            headline: frame.y + (header - geometry.line) / 2, body: frame.y + Self.layoutMetrics.cardPadding * geometry.line,
            line: geometry.line)
    }

    private var partners: Set<ConversationEntryID> {
        Set([focused, hovered].compactMap { $0.flatMap { layout?.partner(of: $0)?.id } })
    }

    private func streamCardFills(
        of item: ConversationItem, frame: ConversationFrame, header: Double, tone: ConversationColor, palette: ConversationPalette
    ) -> [ConversationFill] {
        var fills = [
            ConversationFill(frame: frame, color: palette.card),
            ConversationFill(frame: ConversationFrame(x: frame.x, y: frame.y, width: frame.width, height: header), color: tone.with(alpha: 0.16)),
        ]
        let headerLines = Double(item.lines.fields + (item.lines.hiddenFields > 0 ? 1 : 0))
        if headerLines > 0 {
            fills.append(
                ConversationFill(
                    frame: ConversationFrame(x: frame.x, y: frame.y + header, width: frame.width, height: headerLines * geometry.line),
                    color: tone.with(alpha: 0.06)))
        }
        return fills
    }

    private func textWidth(of item: ConversationItem, frame: ConversationFrame) -> Double {
        switch item.span {
        case .column:
            return geometry.column - 2 * geometry.inset
        case .allColumns:
            return min(frame.width, viewport.width - 2 * geometry.gap) - 2 * geometry.inset
        }
    }

    public func links(palette: ConversationPalette) -> [ConversationFill] {
        guard let layout else { return [] }
        var fills: [ConversationFill] = []
        if let hovered, hovered != focused, let item = layout.item(hovered), let partner = layout.partner(of: hovered) {
            fills += link(item, partner, color: palette.hoverLink)
        }
        if let focused, let item = layout.item(focused), let partner = layout.partner(of: focused) {
            fills += link(item, partner, color: palette.accent)
        }
        return fills
    }

    private func link(_ item: ConversationItem, _ partner: ConversationItem, color: ConversationColor) -> [ConversationFill] {
        let frames = [geometry.frame(of: item.rect), geometry.frame(of: partner.rect)]
        let ends = frames.map { $0.y + min($0.height, geometry.line * 2) / 2 }
        let spine = min(frames[0].x, frames[1].x) - geometry.gap / 2
        let top = ends.min()!
        let bottom = ends.max()!
        let trunk = ConversationFill(frame: ConversationFrame(x: spine - 1, y: top - 1, width: 2, height: bottom - top + 2), color: color)
        let branches = zip(frames, ends).map { frame, end in
            ConversationFill(frame: ConversationFrame(x: spine - 1, y: end - 1, width: frame.x - spine + 1, height: 2), color: color)
        }
        return [trunk] + branches
    }

    public func drew() {
        revealing = nil
    }

    public var rulerLabels: [ConversationRulerLabel] {
        guard let layout else { return [] }
        let top = (viewport.y - geometry.top) / geometry.line
        let pinned = layout.rulerMark(before: top)
        let marks =
            [pinned].compactMap { $0 } + layout.rulerMarks(in: top..<(top + viewport.height / geometry.line + 1)).filter { $0.y > top }
        var labels: [ConversationRulerLabel] = []
        var previous: Date?
        for (index, mark) in marks.enumerated() {
            var y = geometry.top + mark.y * geometry.line - viewport.y
            if index == 0, pinned != nil {
                y = max(y, 0)
                if marks.count > 1 {
                    y = min(y, geometry.top + marks[1].y * geometry.line - viewport.y - geometry.line)
                }
            }
            let isNewSecond = previous.map { Int($0.timeIntervalSince1970) != Int(mark.time.timeIntervalSince1970) } ?? true
            let instant = Date(timeIntervalSince1970: (mark.time.timeIntervalSince1970 * 1000).rounded(.down) / 1000)
            let precision: ConversationRulerLabel.Precision = isNewSecond ? .full : .fraction
            labels.append(ConversationRulerLabel(y: y, text: Self.formatter(precision).string(from: instant), precision: precision))
            previous = mark.time
        }
        return labels
    }

    private static func formatter(_ precision: ConversationRulerLabel.Precision) -> DateFormatter {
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

    public var headings: [ConversationHeading] {
        guard let layout else { return [] }
        return layout.columns.enumerated().compactMap { index, stream in
            let x = geometry.x(of: Double(index)) - viewport.x
            guard x + geometry.column > 0, x < viewport.width else { return nil }
            let closer = geometry.line
            let start = max(x, 0)
            let labelWidth = x + geometry.column - start - closer - 2 * geometry.inset
            return ConversationHeading(
                stream: stream, x: x, width: geometry.column, labelX: start + geometry.inset,
                labelWidth: labelWidth > geometry.inset ? labelWidth : nil, closerCenter: x + geometry.column - closer / 2 - 4,
                closerRadius: closer / 2, isHovered: hoveredHeading == .heading(index), isCloserHovered: hoveredHeading == .closer(index))
        }
    }
}

public struct ConversationCardLook: Sendable {
    public let frame: ConversationFrame
    public let fills: [ConversationFill]
    public let outline: ConversationStroke
    public let tone: ConversationColor
    public let textLeft: Double
    public let textWidth: Double
    let headline: Double
    let body: Double
    let line: Double

    public func top(ofLine line: Int) -> Double {
        line == 0 ? headline : body + Double(line) * self.line
    }
}

public struct ConversationFill: Sendable {
    public let frame: ConversationFrame
    public let color: ConversationColor
}

public struct ConversationStroke: Sendable {
    public let width: Double
    public let color: ConversationColor
}

public struct ConversationRulerLabel: Sendable {
    public let y: Double
    public let text: String
    public let precision: Precision

    public enum Precision: Sendable {
        case full
        case fraction
    }
}

public struct ConversationHeading: Sendable {
    public let stream: ConversationStream
    public let x: Double
    public let width: Double
    public let labelX: Double
    public let labelWidth: Double?
    public let closerCenter: Double
    public let closerRadius: Double
    public let isHovered: Bool
    public let isCloserHovered: Bool
}

public enum ConversationHeadingSpot: Equatable, Sendable {
    case heading(Int)
    case closer(Int)
}

public enum ConversationFollowing: Sendable {
    case newest
    case reader
}

public enum ConversationRevealing: Sendable {
    case centered
    case none
}

public enum ConversationPlacement: Sendable {
    case centered
    case nearest
}

public enum ConversationClicks: Sendable {
    case single
    case double
}

public enum ConversationKey: Sendable {
    case arrow(ConversationDirection)
    case activate
}

public enum ConversationKeyOutcome: Sendable {
    case handled
    case ignored
}

public enum ConversationRedraw: Sendable {
    case needed
    case unchanged
}
