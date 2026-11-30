import Foundation

@MainActor
public final class ConversationLayout: ConversationObserver {
    public let metrics: Metrics
    public var admission: ConversationAdmission {
        didSet { rebuild() }
    }
    public var onChange: (@MainActor (ConversationLayoutChange) -> Void)?
    public private(set) var columns: [ConversationColumn] = []
    public private(set) var version = 0

    private let log: ConversationLog
    private var placed: [ConversationEntryID: Placement] = [:]
    private var bands: [Band] = []
    private var settledThrough = 0
    private var columnIndex: [ConversationColumn.Key: Int] = [:]
    private var columnCounts: [ConversationColumn.Key: Int] = [:]
    private var holders: [RuntimeEvent.ID: [ConversationEntryID]] = [:]
    private var pending = ConversationLayoutChange()

    public struct Metrics: Sendable {
        public var maxFields: Int
        public var maxBodyLines: Int
        public var bytesPerHexLine: Int
        public var cardPadding: Double
        public var cardSpacing: Double
        public var bandSpacing: Double

        public init(
            maxFields: Int = 6, maxBodyLines: Int = 4, bytesPerHexLine: Int = 16, cardPadding: Double = 0.5, cardSpacing: Double = 0.5,
            bandSpacing: Double = 1
        ) {
            self.maxFields = maxFields
            self.maxBodyLines = maxBodyLines
            self.bytesPerHexLine = bytesPerHexLine
            self.cardPadding = cardPadding
            self.cardSpacing = cardSpacing
            self.bandSpacing = bandSpacing
        }
    }

    private struct Placement {
        let column: ConversationColumn.Key
        let instant: Int64
        var lines: ConversationCardLines
        var tone: ConversationTone
        var height: Double
        var eventIDs: [RuntimeEvent.ID]
    }

    private struct Band {
        let instant: Int64
        let time: Date
        var y = 0.0
        var height = 0.0
        var stacks: [ConversationColumn.Key: [ConversationEntryID]] = [:]
    }

    public init(log: ConversationLog, admission: ConversationAdmission, metrics: Metrics = Metrics()) {
        self.log = log
        self.admission = admission
        self.metrics = metrics
        log.observe(self)
        rebuild()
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
            for (key, stack) in bands[band].stacks {
                guard let column = columnIndex[key], columnRange.contains(column) else { continue }
                var y = bands[band].y
                for id in stack {
                    let placement = placed[id]!
                    if y < rect.y + rect.height, y + placement.height > rect.y {
                        found.append(item(id, placement, column: column, y: y))
                    }
                    y += placement.height + metrics.cardSpacing
                }
            }
            band += 1
        }
        return found
    }

    public func item(at point: ConversationPoint) -> ConversationItem? {
        settle()
        let band = firstBand(endingAfter: point.y)
        guard band < bands.endIndex, bands[band].y <= point.y,
            let key = columns.indices.contains(Int(point.x.rounded(.down))) ? columns[Int(point.x.rounded(.down))].key : nil,
            let stack = bands[band].stacks[key]
        else { return nil }
        return stack.lazy.compactMap(item).first { $0.rect.contains(point) }
    }

    public func item(_ id: ConversationEntryID) -> ConversationItem? {
        settle()
        guard let placement = placed[id], let column = columnIndex[placement.column], let band = band(at: placement.instant) else {
            return nil
        }
        var y = bands[band].y
        for stacked in bands[band].stacks[placement.column]! {
            if stacked == id {
                return item(id, placement, column: column, y: y)
            }
            y += placed[stacked]!.height + metrics.cardSpacing
        }
        return nil
    }

    public func text(of id: ConversationEntryID) -> ConversationCardText? {
        guard let lines = placed[id]?.lines, let entry = log.entry(id) else { return nil }
        switch entry {
        case .message(let message):
            return ConversationCardText(
                headline: message.headline, fields: Array(message.fields.prefix(lines.fields)),
                moreFields: lines.hiddenFields > 0 ? "\(lines.hiddenFields) more \(lines.hiddenFields == 1 ? "field" : "fields")" : nil,
                body: bodyText(of: message, lines: lines.body), cut: lines.isBodyCut ? cutText(of: message) : nil)
        case .event(_, let event):
            let paragraphs = event.summaryText.split(whereSeparator: \.isNewline)
            let hidden = paragraphs.count - 1 - lines.body
            return ConversationCardText(
                headline: paragraphs.first.map(String.init) ?? "", fields: [], moreFields: nil,
                body: paragraphs.dropFirst().prefix(lines.body).map(String.init),
                cut: lines.isBodyCut ? "\(hidden) more \(hidden == 1 ? "line" : "lines")" : nil)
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
            marks.append(ConversationRulerMark(y: bands[band].y, height: bands[band].height, time: bands[band].time))
            band += 1
        }
        return marks
    }

    public var minimap: ConversationMinimap {
        settle()
        var cards: [ConversationMinimap.Card] = []
        cards.reserveCapacity(placed.count)
        for band in bands {
            for (key, stack) in band.stacks {
                let column = Double(columnIndex[key]!)
                var y = band.y
                for id in stack {
                    let placement = placed[id]!
                    cards.append(
                        ConversationMinimap.Card(
                            id: id, rect: ConversationRect(x: column, y: y, width: 1, height: placement.height), tone: placement.tone))
                    y += placement.height + metrics.cardSpacing
                }
            }
        }
        return ConversationMinimap(columns: columns.count, height: height, cards: cards)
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
        columnCounts[placement.column, default: 0] += 1
        if columnCounts[placement.column] == 1 {
            pending.columnsChanged = true
        }
        for eventID in placement.eventIDs {
            holders[eventID, default: []].append(id)
        }
        let band = bandIndex(for: placement.instant, at: entry.start)
        bands[band].stacks[placement.column, default: []].insertSorted(id)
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
        columnCounts[placement.column]! -= 1
        if columnCounts[placement.column] == 0 {
            columnCounts[placement.column] = nil
            pending.columnsChanged = true
        }
        for eventID in placement.eventIDs {
            holders[eventID]?.removeAll { $0 == id }
            if holders[eventID]?.isEmpty == true {
                holders[eventID] = nil
            }
        }
        let band = band(at: placement.instant)!
        bands[band].stacks[placement.column]!.removeAll { $0 == id }
        if bands[band].stacks[placement.column]!.isEmpty {
            bands[band].stacks[placement.column] = nil
        }
        restack(band)
    }

    private func dropEmptyBands() {
        guard let first = bands.firstIndex(where: \.stacks.isEmpty) else { return }
        markDirty(from: first)
        bands.removeAll { $0.stacks.isEmpty }
    }

    private func admits(_ entry: ConversationEntry) -> Bool {
        switch entry {
        case .message(let message):
            guard let stream = log.streams[message.streamID], admission.streams(stream) else { return false }
            return admission.query.isEmpty || matches(message, of: stream, query: admission.query)
        case .event(_, let event):
            if let streamID = event.traffic?.streamID {
                guard let stream = log.streams[streamID], admission.streams(stream) else { return false }
            }
            return admission.events(event)
        }
    }

    private func matches(_ message: ProtocolMessage, of stream: ConversationStream, query: String) -> Bool {
        func has(_ text: String) -> Bool {
            text.range(of: query, options: .caseInsensitive) != nil
        }
        if has(message.headline) || has(stream.label) || message.fields.contains(where: { has($0.name) || has($0.value) }) {
            return true
        }
        return message.body.encoding == .text && has(String(decoding: message.body.bytes.prefix(1 << 16), as: UTF8.self))
    }

    private func measure(_ entry: ConversationEntry) -> Placement {
        let lines: ConversationCardLines
        let tone: ConversationTone
        let column: ConversationColumn.Key
        switch entry {
        case .message(let message):
            let shownFields = min(message.fields.count, metrics.maxFields)
            let body = bodyLines(of: message)
            lines = ConversationCardLines(
                fields: shownFields, hiddenFields: message.fields.count - shownFields, body: body.shown, isBodyCut: body.isCut)
            tone = Self.tone(of: message)
            column = .stream(message.streamID)
        case .event(_, let event):
            let extra = event.summaryText.split(whereSeparator: \.isNewline).count - 1
            lines = ConversationCardLines(
                fields: 0, hiddenFields: 0, body: min(max(extra, 0), metrics.maxBodyLines), isBodyCut: extra > metrics.maxBodyLines)
            tone = Self.tone(of: event)
            column = event.traffic.map { .stream($0.streamID) } ?? .events
        }
        return Placement(
            column: column, instant: Int64((entry.start.timeIntervalSince1970 * 1000).rounded(.down)), lines: lines, tone: tone,
            height: Double(lines.total) + 2 * metrics.cardPadding, eventIDs: entry.eventIDs)
    }

    private func bodyLines(of message: ProtocolMessage) -> (shown: Int, isCut: Bool) {
        let bytes = message.body.bytes
        guard !bytes.isEmpty else { return (0, false) }
        switch message.body.encoding {
        case .text:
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
        let bytes = message.body.bytes
        switch message.body.encoding {
        case .text:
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

    private func cutText(of message: ProtocolMessage) -> String {
        let length = message.body.length
        if message.missingBytes > 0 {
            return "\(message.missingBytes) of \(length) bytes missing"
        }
        return "\(length) \(length == 1 ? "byte" : "bytes") in all"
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
        var height = 0.0
        for stack in bands[band].stacks.values {
            let stackHeight = stack.reduce(0) { $0 + placed[$1]!.height } + Double(stack.count - 1) * metrics.cardSpacing
            height = max(height, stackHeight)
        }
        bands[band].height = height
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

    private func refreshColumns() {
        let streams = columnCounts.keys.compactMap { key -> ConversationStream? in
            guard case .stream(let id) = key else { return nil }
            return log.streams[id]
        }
        columns =
            [ConversationColumn(key: .events, stream: nil)]
            + streams.sorted { $0.order < $1.order }.map {
                ConversationColumn(key: .stream($0.id), stream: $0)
            }
        columnIndex = Dictionary(uniqueKeysWithValues: columns.enumerated().map { ($1.key, $0) })
    }

    private func item(_ id: ConversationEntryID, _ placement: Placement, column: Int, y: Double) -> ConversationItem {
        ConversationItem(
            id: id, rect: ConversationRect(x: Double(column), y: y, width: 1, height: placement.height), lines: placement.lines,
            tone: placement.tone)
    }

    private func publish() {
        if pending.columnsChanged {
            refreshColumns()
        }
        guard pending.isReset || pending.columnsChanged || pending.dirtyFrom != nil || !pending.revised.isEmpty else { return }
        settle()
        version &+= 1
        let change = pending
        pending = ConversationLayoutChange()
        onChange?(change)
    }
}

public struct ConversationAdmission {
    public let events: @MainActor (RuntimeEvent) -> Bool
    public let streams: @MainActor (ConversationStream) -> Bool
    public let query: String

    public init(
        events: @escaping @MainActor (RuntimeEvent) -> Bool, streams: @escaping @MainActor (ConversationStream) -> Bool, query: String
    ) {
        self.events = events
        self.streams = streams
        self.query = query
    }

    public static var everything: ConversationAdmission {
        ConversationAdmission(events: { _ in true }, streams: { _ in true }, query: "")
    }
}

public struct ConversationColumn: Sendable {
    public let key: Key
    public let stream: ConversationStream?

    public enum Key: Hashable, Sendable {
        case events
        case stream(UUID)
    }
}

public struct ConversationItem: Identifiable, Sendable {
    public let id: ConversationEntryID
    public let rect: ConversationRect
    public let lines: ConversationCardLines
    public let tone: ConversationTone
}

public struct ConversationCardLines: Equatable, Sendable {
    public let fields: Int
    public let hiddenFields: Int
    public let body: Int
    public let isBodyCut: Bool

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

public enum ConversationTone: Sendable {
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

public struct ConversationMinimap: Sendable {
    public let columns: Int
    public let height: Double
    public let cards: [Card]

    public struct Card: Sendable {
        public let id: ConversationEntryID
        public let rect: ConversationRect
        public let tone: ConversationTone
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
