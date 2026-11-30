import Foundation

@MainActor
public final class ConversationLayout: ConversationObserver {
    public let metrics: Metrics
    public var admission: ConversationAdmission {
        didSet { rebuild() }
    }
    public var onChange: (@MainActor (ConversationLayoutChange) -> Void)?
    public private(set) var columns: [ConversationStream] = []
    public let minimap = ConversationMinimap()

    private let log: ConversationLog
    private var placed: [ConversationEntryID: Placement] = [:]
    private var bands: [Band] = []
    private var settledThrough = 0
    private var columnIndex: [UUID: Int] = [:]
    private var columnCounts: [UUID: Int] = [:]
    private var columnsMoved = false
    private var holders: [RuntimeEvent.ID: [ConversationEntryID]] = [:]
    private var pending = ConversationLayoutChange()

    public struct Metrics: Sendable {
        public var maxFields: Int
        public var maxBodyLines: Int
        public var bytesPerHexLine: Int
        public var cardPadding: Double
        public var cardSpacing: Double
        public var notePadding: Double
        public var bandSpacing: Double

        public init(
            maxFields: Int = 6, maxBodyLines: Int = 4, bytesPerHexLine: Int = 16, cardPadding: Double = 0.5, cardSpacing: Double = 0.5,
            notePadding: Double = 0.25, bandSpacing: Double = 1
        ) {
            self.maxFields = maxFields
            self.maxBodyLines = maxBodyLines
            self.bytesPerHexLine = bytesPerHexLine
            self.cardPadding = cardPadding
            self.cardSpacing = cardSpacing
            self.notePadding = notePadding
            self.bandSpacing = bandSpacing
        }
    }

    private struct Placement {
        let lane: Lane
        let instant: Int64
        var lines: ConversationCardLines
        var tone: ConversationTone
        var height: Double
        var eventIDs: [RuntimeEvent.ID]
    }

    private enum Lane: Hashable {
        case stream(UUID)
        case timeline
    }

    private struct Band {
        let instant: Int64
        let time: Date
        var y = 0.0
        var height = 0.0
        var cardsOffset = 0.0
        var notes: [ConversationEntryID] = []
        var stacks: [UUID: [ConversationEntryID]] = [:]

        var isEmpty: Bool {
            notes.isEmpty && stacks.isEmpty
        }
    }

    public init(log: ConversationLog, admission: ConversationAdmission, metrics: Metrics = Metrics()) {
        self.log = log
        self.admission = admission
        self.metrics = metrics
        log.observe(self)
        rebuild()
    }

    public var width: Double {
        Double(max(columns.count, 1))
    }

    public var height: Double {
        settle()
        guard let last = bands.last else { return 0 }
        return last.y + last.height
    }

    public func items(in rect: ConversationRect) -> [ConversationItem] {
        settle()
        let columnRange = Int(rect.x.rounded(.down))..<Int((rect.x + rect.width).rounded(.up))
        var found: [ConversationItem] = []
        var band = firstBand(endingAfter: rect.y)
        while band < bands.endIndex, bands[band].y < rect.y + rect.height {
            for item in items(of: band) where item.rect.y < rect.y + rect.height && item.rect.y + item.rect.height > rect.y {
                switch item.span {
                case .column(let column) where !columnRange.contains(column):
                    continue
                case .column, .allColumns:
                    found.append(item)
                }
            }
            band += 1
        }
        return found
    }

    public func item(at point: ConversationPoint) -> ConversationItem? {
        settle()
        let band = firstBand(endingAfter: point.y)
        guard band < bands.endIndex, bands[band].y <= point.y else { return nil }
        return items(of: band).first { $0.rect.contains(point) }
    }

    public func item(_ id: ConversationEntryID) -> ConversationItem? {
        settle()
        guard let placement = placed[id], let band = band(at: placement.instant) else { return nil }
        switch placement.lane {
        case .timeline:
            return item(id, among: bands[band].notes, from: bands[band].y, span: .allColumns)
        case .stream(let stream):
            return item(
                id, among: bands[band].stacks[stream]!, from: bands[band].y + bands[band].cardsOffset, span: .column(columnIndex[stream]!))
        }
    }

    public var newestItem: ConversationItem? {
        settle()
        guard !bands.isEmpty else { return nil }
        return items(of: bands.endIndex - 1).max { $0.rect.y + $0.rect.height < $1.rect.y + $1.rect.height }
    }

    public func neighbour(of id: ConversationEntryID, toward direction: ConversationDirection) -> ConversationItem? {
        guard let current = item(id) else { return nil }
        switch (direction, current.span) {
        case (.up, _):
            return vertical(from: current, step: -1)
        case (.down, _):
            return vertical(from: current, step: 1)
        case (.left, .column(let column)):
            return nearest(to: current, inColumn: column - 1)
        case (.right, .column(let column)):
            return nearest(to: current, inColumn: column + 1)
        case (.left, .allColumns), (.right, .allColumns):
            return nil
        }
    }

    public func firstItem(below y: Double) -> ConversationItem? {
        settle()
        var band = firstBand(endingAfter: y)
        while band < bands.endIndex {
            if let first = items(of: band).filter({ $0.rect.y + $0.rect.height > y }).min(by: Self.readingOrder) {
                return first
            }
            band += 1
        }
        return nil
    }

    public func stream(of id: ConversationEntryID) -> ConversationStream? {
        guard case .stream(let stream) = placed[id]?.lane else { return nil }
        return columns[columnIndex[stream]!]
    }

    public func text(of id: ConversationEntryID) -> ConversationCardText? {
        guard let lines = placed[id]?.lines, let entry = log.entry(id) else { return nil }
        switch entry {
        case .message(let message):
            return ConversationCardText(
                headline: message.headline,
                fields: message.fields.prefix(lines.fields).map { $0.withValue(String($0.value.withoutTrailing(where: \.isWhitespace))) },
                moreFields: lines.hiddenFields > 0 ? "\(lines.hiddenFields) more \(lines.hiddenFields == 1 ? "field" : "fields")" : nil,
                body: bodyText(of: message, lines: lines.body), cut: lines.isBodyCut ? cutText(of: message) : nil)
        case .event(_, let event):
            let headline = event.traffic.map { lifecycleText(of: $0, at: event.timestamp) }
                ?? event.summaryText.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
            return ConversationCardText(headline: headline, fields: [], moreFields: nil, body: [], cut: nil)
        }
    }

    public func partner(of id: ConversationEntryID) -> ConversationItem? {
        log.message(id)?.partner.flatMap(item)
    }

    public func events(of id: ConversationEntryID) -> [RuntimeEvent.ID] {
        placed[id]?.eventIDs ?? []
    }

    public func items(holding eventID: RuntimeEvent.ID) -> [ConversationItem] {
        (holders[eventID] ?? []).compactMap(item)
    }

    public func rulerMarks(in range: Range<Double>) -> [ConversationRulerMark] {
        settle()
        var marks: [ConversationRulerMark] = []
        var band = firstBand(endingAfter: range.lowerBound)
        while band < bands.endIndex, bands[band].y < range.upperBound {
            marks.append(mark(of: bands[band]))
            band += 1
        }
        return marks
    }

    public func rulerMark(before y: Double) -> ConversationRulerMark? {
        settle()
        let after = bands.partitioningIndex { $0.y > y }
        return after > bands.startIndex ? mark(of: bands[after - 1]) : nil
    }

    func conversationsChanged(_ change: ConversationChange, in log: ConversationLog) {
        guard !change.isReset else {
            rebuild()
            return
        }
        for id in change.added {
            place(id)
        }
        for id in change.revised {
            replace(id)
        }
        for id in change.removed {
            unplace(id)
        }
        if change.streams.contains(where: { columnIndex[$0] != nil }) {
            pending.columnsChanged = true
        }
        dropEmptyBands()
        publish()
    }

    private func rebuild() {
        placed.removeAll()
        bands.removeAll()
        holders.removeAll()
        columnCounts.removeAll()
        settledThrough = 0
        for id in log.entryIDs.sorted() {
            place(id)
        }
        pending = ConversationLayoutChange()
        pending.isReset = true
        refreshColumns()
        publish()
    }

    private func place(_ id: ConversationEntryID) {
        guard let entry = log.entry(id), admits(entry) else { return }
        let placement = measure(entry)
        placed[id] = placement
        if case .stream(let stream) = placement.lane {
            columnCounts[stream, default: 0] += 1
            if columnCounts[stream] == 1 {
                pending.columnsChanged = true
            }
        }
        for eventID in placement.eventIDs {
            holders[eventID, default: []].append(id)
        }
        let band = bandIndex(for: placement.instant, at: entry.start)
        switch placement.lane {
        case .timeline:
            bands[band].notes.insertSorted(id)
        case .stream(let stream):
            bands[band].stacks[stream, default: []].insertSorted(id)
        }
        restack(band)
    }

    private func replace(_ id: ConversationEntryID) {
        guard let entry = log.entry(id) else { return }
        guard let previous = placed[id] else {
            place(id)
            return
        }
        guard admits(entry) else {
            unplace(id)
            return
        }
        let placement = measure(entry)
        for eventID in placement.eventIDs.dropFirst(previous.eventIDs.count) {
            holders[eventID, default: []].append(id)
        }
        placed[id] = placement
        if placement.height != previous.height {
            restack(band(at: placement.instant)!)
        } else {
            pending.revised.insert(id)
        }
    }

    private func unplace(_ id: ConversationEntryID) {
        guard let placement = placed.removeValue(forKey: id) else { return }
        pending.revised.remove(id)
        for eventID in placement.eventIDs {
            holders[eventID]?.removeAll { $0 == id }
            if holders[eventID]?.isEmpty == true {
                holders[eventID] = nil
            }
        }
        let band = band(at: placement.instant)!
        switch placement.lane {
        case .timeline:
            bands[band].notes.removeAll { $0 == id }
        case .stream(let stream):
            columnCounts[stream]! -= 1
            if columnCounts[stream] == 0 {
                columnCounts[stream] = nil
                pending.columnsChanged = true
            }
            bands[band].stacks[stream]!.removeAll { $0 == id }
            if bands[band].stacks[stream]!.isEmpty {
                bands[band].stacks[stream] = nil
            }
        }
        restack(band)
    }

    private func dropEmptyBands() {
        guard let first = bands.firstIndex(where: \.isEmpty) else { return }
        markDirty(from: first)
        bands.removeAll { $0.isEmpty }
    }

    private func publish() {
        if pending.columnsChanged {
            refreshColumns()
        }
        guard pending.isReset || pending.columnsChanged || pending.dirtyFrom != nil || !pending.revised.isEmpty else { return }
        settle()
        refreshMinimap()
        let change = pending
        pending = ConversationLayoutChange()
        onChange?(change)
    }

    private func refreshColumns() {
        let previous = columns.map(\.id)
        columns = columnCounts.keys.compactMap { log.streams[$0] }.sorted { $0.order < $1.order }
        columnIndex = Dictionary(uniqueKeysWithValues: columns.enumerated().map { ($1.id, $0) })
        columnsMoved = columnsMoved || !zip(previous, columns.map(\.id)).allSatisfy { $0 == $1 }
    }

    private func refreshMinimap() {
        if pending.isReset || columnsMoved {
            minimap.replaceCards(from: -.infinity, with: minimapCards(from: bands.startIndex))
        } else if let dirtyFrom = pending.dirtyFrom {
            minimap.replaceCards(from: dirtyFrom, with: minimapCards(from: bands.partitioningIndex { $0.y >= dirtyFrom }))
        }
        for id in pending.revised {
            minimap.retone(id, to: placed[id]!.tone)
        }
        minimap.resize(width: width, height: height)
        columnsMoved = false
    }

    private func minimapCards(from band: Int) -> [ConversationMinimap.Card] {
        (band..<bands.endIndex).flatMap { items(of: $0) }.map {
            ConversationMinimap.Card(id: $0.id, span: $0.span, y: $0.rect.y, height: $0.rect.height, tone: $0.tone)
        }
    }

    private func admits(_ entry: ConversationEntry) -> Bool {
        switch entry {
        case .message(let message):
            guard let stream = log.streams[message.streamID], admission.admits(stream) else { return false }
            return admission.query.isEmpty || matches(message, of: stream, query: admission.query)
        case .event(_, let event):
            if let streamID = event.traffic?.streamID {
                guard let stream = log.streams[streamID], admission.admits(stream) else { return false }
            }
            return admission.events(event)
        }
    }

    private func matches(_ message: ProtocolMessage, of stream: ConversationStream, query: String) -> Bool {
        func has(_ text: String) -> Bool {
            text.range(of: query, options: .caseInsensitive) != nil
        }
        if has(message.headline) || has(stream.label) || message.fields.contains(where: { has($0.name) || has($0.value) })
            || message.decodedBody.contains(where: has)
        {
            return true
        }
        return message.body.encoding != .binary && has(String(decoding: message.body.bytes.prefix(1 << 16), as: UTF8.self))
    }

    private func measure(_ entry: ConversationEntry) -> Placement {
        let instant = Int64((entry.start.timeIntervalSince1970 * 1000).rounded(.down))
        switch entry {
        case .message(let message):
            let shownFields = min(message.fields.count, metrics.maxFields)
            let body = bodyLines(of: message)
            let lines = ConversationCardLines(
                fields: shownFields, hiddenFields: message.fields.count - shownFields, body: body.shown, isBodyCut: body.isCut)
            return Placement(
                lane: .stream(message.streamID), instant: instant, lines: lines, tone: Self.tone(of: message),
                height: Double(lines.total) + 2 * metrics.cardPadding, eventIDs: entry.eventIDs)
        case .event(_, let event):
            guard let traffic = event.traffic else {
                return Placement(
                    lane: .timeline, instant: instant, lines: .headline, tone: Self.tone(of: event),
                    height: Double(ConversationCardLines.headline.total) + 2 * metrics.notePadding, eventIDs: entry.eventIDs)
            }
            return Placement(
                lane: .stream(traffic.streamID), instant: instant, lines: .headline, tone: Self.tone(of: event),
                height: Double(ConversationCardLines.headline.total) + 2 * metrics.cardPadding, eventIDs: entry.eventIDs)
        }
    }

    private func bodyLines(of message: ProtocolMessage) -> (shown: Int, isCut: Bool) {
        if !message.decodedBody.isEmpty {
            let count = message.decodedBody.count
            return (min(count, metrics.maxBodyLines), count > metrics.maxBodyLines)
        }
        let bytes = shownBytes(of: message.body)
        guard !bytes.isEmpty else { return (0, false) }
        switch message.body.encoding {
        case .text, .value:
            var lines = 1
            for byte in bytes where byte == 0x0a {
                lines += 1
                if lines > metrics.maxBodyLines {
                    return (metrics.maxBodyLines, true)
                }
            }
            return (lines, message.body.isCut)
        case .binary:
            let lines = (bytes.count + metrics.bytesPerHexLine - 1) / metrics.bytesPerHexLine
            return (min(lines, metrics.maxBodyLines), lines > metrics.maxBodyLines || message.body.isCut)
        }
    }

    private func bodyText(of message: ProtocolMessage, lines: Int) -> [String] {
        if !message.decodedBody.isEmpty {
            return Array(message.decodedBody.prefix(lines))
        }
        let bytes = shownBytes(of: message.body)
        switch message.body.encoding {
        case .text, .value:
            return bytes.split(separator: 0x0a, maxSplits: lines, omittingEmptySubsequences: false).prefix(lines).map { line in
                String(decoding: line.last == 0x0d ? line.dropLast() : line, as: UTF8.self)
            }
        case .binary:
            let width = metrics.bytesPerHexLine
            return (0..<lines).map { row in
                let chunk = bytes[(row * width)..<min((row + 1) * width, bytes.count)]
                let hex = chunk.map { String(format: "%02x", $0) }.joined(separator: " ")
                let padding = String(repeating: " ", count: (width - chunk.count) * 3)
                let ascii = String(chunk.map { (0x20...0x7e).contains($0) ? Character(UnicodeScalar($0)) : "." })
                return "\(hex)\(padding)  \(ascii)"
            }
        }
    }

    private func shownBytes(of body: ProtocolMessage.Body) -> ArraySlice<UInt8> {
        switch body.encoding {
        case .text, .value: return body.bytes.withoutTrailing { $0 < 0x80 && Character(Unicode.Scalar($0)).isWhitespace }
        case .binary: return body.bytes[...]
        }
    }

    private func cutText(of message: ProtocolMessage) -> String {
        if !message.decodedBody.isEmpty {
            return "\(message.decodedBody.count) decoded fields in all"
        }
        if message.body.encoding == .value {
            let lines = message.body.bytes.count { $0 == 0x0a } + 1
            return "\(lines) lines in all"
        }
        let length = message.body.length
        if message.missingBytes > 0 {
            return "\(message.missingBytes) of \(length) bytes missing"
        }
        return "\(length) \(length == 1 ? "byte" : "bytes") in all"
    }

    private func lifecycleText(of traffic: RuntimeEvent.Traffic, at time: Date) -> String {
        guard traffic.kind == .closed, let opened = log.streams[traffic.streamID]?.opened,
            let lifetime = EventSummary.delta(from: opened, to: time)
        else { return traffic.kind == .opened ? "Opened" : "Closed" }
        return "Closed after \(lifetime.dropFirst())"
    }

    private static func tone(of message: ProtocolMessage) -> ConversationTone {
        switch message.status {
        case .truncated, .incomplete:
            return .warning
        case .arriving, .complete:
            break
        }
        switch message.kind {
        case .request: return .request
        case .response: return .response
        case .notification: return .notification
        }
    }

    private static func tone(of event: RuntimeEvent) -> ConversationTone {
        if case .jsError = event.payload {
            return .error
        }
        switch event.level {
        case .error: return .error
        case .warning: return .warning
        default: return .event
        }
    }

    private func vertical(from current: ConversationItem, step: Int) -> ConversationItem? {
        let column: UUID?
        switch current.span {
        case .column(let index): column = columns[index].id
        case .allColumns: column = nil
        }
        var band = band(at: placed[current.id]!.instant)!
        var sequence = verticalSequence(of: band, column: column)
        var position = sequence.firstIndex(of: current.id)! + step
        while !sequence.indices.contains(position) {
            band += step
            guard bands.indices.contains(band) else { return nil }
            sequence = verticalSequence(of: band, column: column)
            position = step > 0 ? sequence.startIndex : sequence.endIndex - 1
        }
        return item(sequence[position])
    }

    private func verticalSequence(of band: Int, column: UUID?) -> [ConversationEntryID] {
        guard let column else {
            return items(of: band).sorted(by: Self.readingOrder).map(\.id)
        }
        return bands[band].notes + (bands[band].stacks[column] ?? [])
    }

    private func nearest(to current: ConversationItem, inColumn column: Int) -> ConversationItem? {
        guard columns.indices.contains(column) else { return nil }
        let stream = columns[column].id
        let home = band(at: placed[current.id]!.instant)!
        let candidates = [
            bands[...home].lastIndex { $0.stacks[stream] != nil }.map { band in
                band == home ? bands[band].stacks[stream]! : Array(bands[band].stacks[stream]!.suffix(1))
            },
            bands[(home + 1)...].firstIndex { $0.stacks[stream] != nil }.map { Array(bands[$0].stacks[stream]!.prefix(1)) },
        ]
        return candidates.compactMap { $0 }.joined().compactMap { item($0) }.min {
            abs($0.rect.y - current.rect.y) < abs($1.rect.y - current.rect.y)
        }
    }

    private func items(of band: Int) -> [ConversationItem] {
        var found: [ConversationItem] = []
        var y = bands[band].y
        for id in bands[band].notes {
            let placement = placed[id]!
            found.append(item(id, placement, span: .allColumns, y: y))
            y += placement.height + metrics.cardSpacing
        }
        for (stream, stack) in bands[band].stacks {
            let column = columnIndex[stream]!
            var y = bands[band].y + bands[band].cardsOffset
            for id in stack {
                let placement = placed[id]!
                found.append(item(id, placement, span: .column(column), y: y))
                y += placement.height + metrics.cardSpacing
            }
        }
        return found
    }

    private func item(_ id: ConversationEntryID, among stack: [ConversationEntryID], from top: Double, span: ConversationSpan)
        -> ConversationItem
    {
        var y = top
        for stacked in stack.prefix(while: { $0 != id }) {
            y += placed[stacked]!.height + metrics.cardSpacing
        }
        return item(id, placed[id]!, span: span, y: y)
    }

    private func item(_ id: ConversationEntryID, _ placement: Placement, span: ConversationSpan, y: Double) -> ConversationItem {
        let rect: ConversationRect
        switch span {
        case .column(let column):
            rect = ConversationRect(x: Double(column), y: y, width: 1, height: placement.height)
        case .allColumns:
            rect = ConversationRect(x: 0, y: y, width: width, height: placement.height)
        }
        return ConversationItem(id: id, span: span, rect: rect, lines: placement.lines, tone: placement.tone)
    }

    private static func readingOrder(_ a: ConversationItem, _ b: ConversationItem) -> Bool {
        (a.rect.y, a.rect.x) < (b.rect.y, b.rect.x)
    }

    private func mark(of band: Band) -> ConversationRulerMark {
        ConversationRulerMark(y: band.y, height: band.height, time: band.time)
    }

    private func band(at instant: Int64) -> Int? {
        let index = bands.partitioningIndex { $0.instant >= instant }
        return index < bands.endIndex && bands[index].instant == instant ? index : nil
    }

    private func bandIndex(for instant: Int64, at time: Date) -> Int {
        let index = bands.partitioningIndex { $0.instant >= instant }
        if index < bands.endIndex, bands[index].instant == instant {
            return index
        }
        bands.insert(Band(instant: instant, time: time), at: index)
        markDirty(from: index)
        return index
    }

    private func restack(_ band: Int) {
        let notes = bands[band].notes.reduce(0) { $0 + placed[$1]!.height + metrics.cardSpacing }
        var cards = 0.0
        for stack in bands[band].stacks.values {
            let stackHeight = stack.reduce(0) { $0 + placed[$1]!.height } + Double(stack.count - 1) * metrics.cardSpacing
            cards = max(cards, stackHeight)
        }
        bands[band].cardsOffset = notes
        bands[band].height = cards > 0 ? notes + cards : max(notes - metrics.cardSpacing, 0)
        markDirty(from: band)
    }

    private func markDirty(from band: Int) {
        let y: Double
        if band == 0 {
            y = 0
        } else if band - 1 < settledThrough {
            y = bands[band - 1].y + bands[band - 1].height + metrics.bandSpacing
        } else {
            y = pending.dirtyFrom!
        }
        settledThrough = min(settledThrough, band)
        pending.dirtyFrom = min(pending.dirtyFrom ?? .infinity, y)
    }

    private func settle() {
        guard settledThrough < bands.endIndex else { return }
        var y = settledThrough == 0 ? 0 : bands[settledThrough - 1].y + bands[settledThrough - 1].height + metrics.bandSpacing
        for band in settledThrough..<bands.endIndex {
            bands[band].y = y
            y += bands[band].height + metrics.bandSpacing
        }
        settledThrough = bands.endIndex
    }

    private func firstBand(endingAfter y: Double) -> Int {
        bands.partitioningIndex { $0.y + $0.height >= y }
    }
}

public struct ConversationAdmission {
    public let events: @MainActor (RuntimeEvent) -> Bool
    public let streams: @MainActor (ConversationStream) -> Bool
    public let query: String
    public var hiddenStreams: Set<UUID>

    public init(
        events: @escaping @MainActor (RuntimeEvent) -> Bool, streams: @escaping @MainActor (ConversationStream) -> Bool, query: String,
        hiddenStreams: Set<UUID> = []
    ) {
        self.events = events
        self.streams = streams
        self.query = query
        self.hiddenStreams = hiddenStreams
    }

    public static var everything: ConversationAdmission {
        ConversationAdmission(events: { _ in true }, streams: { _ in true }, query: "")
    }

    @MainActor
    func admits(_ stream: ConversationStream) -> Bool {
        !hiddenStreams.contains(stream.id) && streams(stream)
    }
}

public struct ConversationItem: Identifiable, Sendable {
    public let id: ConversationEntryID
    public let span: ConversationSpan
    public let rect: ConversationRect
    public let lines: ConversationCardLines
    public let tone: ConversationTone
}

public enum ConversationSpan: Equatable, Sendable {
    case column(Int)
    case allColumns
}

public enum ConversationDirection: Sendable {
    case up
    case down
    case left
    case right
}

public struct ConversationCardLines: Equatable, Sendable {
    public let fields: Int
    public let hiddenFields: Int
    public let body: Int
    public let isBodyCut: Bool

    static let headline = ConversationCardLines(fields: 0, hiddenFields: 0, body: 0, isBodyCut: false)

    public var total: Int {
        1 + fields + (hiddenFields > 0 ? 1 : 0) + body + (isBodyCut ? 1 : 0)
    }
}

public struct ConversationCardText: Sendable {
    public let headline: String
    public let fields: [HeaderField]
    public let moreFields: String?
    public let body: [String]
    public let cut: String?
}

public enum ConversationTone: CaseIterable, Sendable {
    case request
    case response
    case notification
    case event
    case warning
    case error
}

public struct ConversationRect: Equatable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public func contains(_ point: ConversationPoint) -> Bool {
        point.x >= x && point.x < x + width && point.y >= y && point.y < y + height
    }
}

public struct ConversationPoint: Equatable, Sendable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }
}

public struct ConversationRulerMark: Sendable {
    public let y: Double
    public let height: Double
    public let time: Date
}

@MainActor
public final class ConversationMinimap {
    public private(set) var width = 0.0
    public private(set) var height = 0.0
    public private(set) var cards: [Card] = []
    public private(set) var version = 0
    private var positions: [ConversationEntryID: Int] = [:]

    public struct Card: Sendable {
        public let id: ConversationEntryID
        public let span: ConversationSpan
        public let y: Double
        public let height: Double
        public internal(set) var tone: ConversationTone
    }

    func replaceCards(from y: Double, with fresh: [Card]) {
        let cut = cards.partitioningIndex { $0.y >= y }
        for card in cards[cut...] {
            positions[card.id] = nil
        }
        cards.removeSubrange(cut...)
        for card in fresh {
            positions[card.id] = cards.endIndex
            cards.append(card)
        }
    }

    func retone(_ id: ConversationEntryID, to tone: ConversationTone) {
        cards[positions[id]!].tone = tone
    }

    func resize(width: Double, height: Double) {
        self.width = width
        self.height = height
        version &+= 1
    }
}

public struct ConversationLayoutChange: Sendable {
    public internal(set) var isReset = false
    public internal(set) var columnsChanged = false
    public internal(set) var dirtyFrom: Double?
    public internal(set) var revised: Set<ConversationEntryID> = []
}

extension Array where Element == ConversationEntryID {
    fileprivate mutating func insertSorted(_ id: ConversationEntryID) {
        if let last, last > id {
            insert(id, at: partitioningIndex { $0 > id })
        } else {
            append(id)
        }
    }
}
