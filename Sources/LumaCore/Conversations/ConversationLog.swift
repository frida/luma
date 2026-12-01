import Foundation

@MainActor
public final class ConversationLog {
    public private(set) var streams: [UUID: ConversationStream] = [:]
    private var messages: [ConversationEntryID: ProtocolMessage] = [:]
    private var events: [ConversationEntryID: RuntimeEvent] = [:]
    private var order: [ConversationEntryID] = []
    private var orderStart = 0
    private var lingering: [ConversationEntryID] = []
    private var dissections: [UUID: StreamDissection] = [:]
    private var awaitingReplies: [UUID: [Int: ProtocolMessage.ID]] = [:]
    private var carriedBytes: [RuntimeEvent.ID: ProtocolMessage.ID] = [:]
    private var nextID = 1
    private var nextStreamOrder = 0
    private var change = ConversationChange()
    private var observers: [WeakObserver] = []
    private(set) var current: RuntimeEvent!
    private var currentDissection: StreamDissection!
    var onBodyPlaced: (@MainActor (ProtocolMessage.ID, PatternPlacement, [UInt8], UUID?) -> Void)?

    public init() {}

    public var entryIDs: [ConversationEntryID] {
        lingering + order[orderStart...]
    }

    public func entry(_ id: ConversationEntryID) -> ConversationEntry? {
        if let message = messages[id] {
            return .message(message)
        }
        return events[id].map { .event(id: id, $0) }
    }

    public func message(_ id: ProtocolMessage.ID) -> ProtocolMessage? {
        messages[id]
    }

    func take(_ arrivals: some Sequence<RuntimeEvent>) {
        for event in arrivals {
            take(event)
        }
        publish()
    }

    func evict(through index: Int) {
        var survivors: [ConversationEntryID] = []
        for id in lingering {
            dropOrKeep(id, through: index, keeping: &survivors)
        }
        while orderStart < order.count, firstEventIndex(of: order[orderStart]) <= index {
            dropOrKeep(order[orderStart], through: index, keeping: &survivors)
            orderStart += 1
        }
        lingering = survivors
        if orderStart > 1024, orderStart * 2 > order.count {
            order.removeFirst(orderStart)
            orderStart = 0
        }
        publish()
    }

    func placementsChanged(in event: RuntimeEvent) {
        guard let id = carriedBytes[event.id] else { return }
        if let placement = event.placements.placed(at: nil).first {
            onBodyPlaced?(id, placement, event.data ?? [], event.sessionID)
        } else {
            show(decoded: [], asBodyOf: id)
        }
    }

    func show(decoded lines: [String], asBodyOf id: ProtocolMessage.ID) {
        revise(id) { $0.decodedBody = lines }
        publish()
    }

    func reset() {
        streams.removeAll()
        messages.removeAll()
        events.removeAll()
        order.removeAll()
        orderStart = 0
        lingering.removeAll()
        dissections.removeAll()
        awaitingReplies.removeAll()
        carriedBytes.removeAll()
        nextStreamOrder = 0
        change = ConversationChange()
        change.isReset = true
        publish()
    }

    func observe(_ observer: ConversationObserver) {
        observers.removeAll { $0.observer == nil }
        observers.append(WeakObserver(observer: observer))
    }

    private func take(_ event: RuntimeEvent) {
        guard let traffic = event.traffic else {
            addEvent(event)
            return
        }
        current = event
        switch traffic.kind {
        case .opened:
            note(stream: traffic, of: event)
            dissections[traffic.streamID] = StreamDissection(streamID: traffic.streamID, declared: traffic.streamProtocol)
            addEvent(event)
        case .updated:
            update(stream: traffic)
            addEvent(event)
        case .sent, .received:
            note(stream: traffic, of: event)
            if let carried = traffic.message {
                addCarried(carried, of: event, traffic: traffic)
            } else {
                dissect(event, traffic: traffic)
            }
        case .closed:
            if let dissection = dissections.removeValue(forKey: traffic.streamID) {
                currentDissection = dissection
                dissection.end(log: self)
                currentDissection = nil
            }
            awaitingReplies[traffic.streamID] = nil
            note(stream: traffic, of: event)
            streams[traffic.streamID]?.isOpen = false
            change.streams.insert(traffic.streamID)
            addEvent(event)
        }
        current = nil
    }

    private func note(stream traffic: RuntimeEvent.Traffic, of event: RuntimeEvent) {
        guard streams[traffic.streamID] == nil else { return }
        streams[traffic.streamID] = ConversationStream(
            id: traffic.streamID, label: traffic.label, source: event.source, sessionID: event.sessionID, order: nextStreamOrder,
            opened: event.timestamp, streamProtocol: traffic.streamProtocol, messageProtocol: traffic.messageProtocol, local: traffic.local,
            remote: traffic.remote)
        nextStreamOrder += 1
    }

    private func update(stream traffic: RuntimeEvent.Traffic) {
        guard var stream = streams[traffic.streamID] else { return }
        stream.label = traffic.label
        stream.local = traffic.local
        stream.remote = traffic.remote
        streams[traffic.streamID] = stream
        change.streams.insert(traffic.streamID)
    }

    private func addCarried(_ carried: RuntimeEvent.Traffic.Message, of event: RuntimeEvent, traffic: RuntimeEvent.Traffic) {
        var message = ProtocolMessage(
            id: allocateID(), streamID: traffic.streamID, direction: traffic.kind == .sent ? .sent : .received, channel: traffic.channel,
            streamProtocol: nil, kind: carried.kind, start: event.timestamp, headline: carried.headline)
        message.fields = carried.fields
        let bytes = event.data ?? []
        message.sources = [source(of: 0..<bytes.count)]
        message.carryBody(carried.body, bytes: bytes)
        message.finish()
        insert(message)
        if let replyTo = carried.replyTo, let request = awaitingReplies[traffic.streamID]?.removeValue(forKey: replyTo) {
            pair(request, with: message.id)
        }
        if carried.kind == .request {
            awaitingReplies[traffic.streamID, default: [:]][carried.number] = message.id
        }
        guard carried.body == .bytes else { return }
        carriedBytes[event.id] = message.id
        if let placement = event.placements.placed(at: nil).first {
            onBodyPlaced?(message.id, placement, bytes, event.sessionID)
        }
    }

    private func dissect(_ event: RuntimeEvent, traffic: RuntimeEvent.Traffic) {
        currentDissection = dissections[traffic.streamID] ?? openDissection(for: traffic)
        currentDissection.take(event, traffic: traffic, log: self)
        learnProtocol(of: currentDissection)
        currentDissection = nil
    }

    private func openDissection(for traffic: RuntimeEvent.Traffic) -> StreamDissection {
        let dissection = StreamDissection(streamID: traffic.streamID, declared: nil)
        dissections[traffic.streamID] = dissection
        return dissection
    }

    private func learnProtocol(of dissection: StreamDissection) {
        guard let learned = dissection.streamProtocol, streams[dissection.streamID]?.streamProtocol != learned else { return }
        streams[dissection.streamID]?.streamProtocol = learned
        change.streams.insert(dissection.streamID)
    }

    private func addEvent(_ event: RuntimeEvent) {
        let id = allocateID()
        events[id] = event
        if let streamID = event.traffic?.streamID {
            streams[streamID]?.entryCount += 1
        }
        change.add(id)
    }

    func beginMessage(
        _ kind: ProtocolMessage.Kind, headline: String, in lane: LaneKey, protocol streamProtocol: StreamProtocol?,
        provenance: Provenance
    ) -> ProtocolMessage.ID {
        var message = ProtocolMessage(
            id: allocateID(), streamID: currentDissection.streamID, direction: lane.direction, channel: lane.channel,
            streamProtocol: streamProtocol, kind: kind, start: provenance.start ?? current.timestamp, headline: headline)
        message.sources = provenance.sources
        insert(message)
        return message.id
    }

    func beginMessage(
        _ kind: ProtocolMessage.Kind, headline: String, in lane: LaneKey, protocol streamProtocol: StreamProtocol?,
        covering bytes: Range<Int>
    ) -> ProtocolMessage.ID {
        var provenance = Provenance()
        provenance.add(bytes, of: self)
        return beginMessage(kind, headline: headline, in: lane, protocol: streamProtocol, provenance: provenance)
    }

    private func insert(_ message: ProtocolMessage) {
        messages[message.id] = message
        streams[message.streamID]?.entryCount += 1
        change.add(message.id)
    }

    func revise(_ id: ProtocolMessage.ID, covering bytes: Range<Int>? = nil, _ update: (inout ProtocolMessage) -> Void) {
        guard var message = messages[id] else { return }
        if let bytes, !bytes.isEmpty {
            message.sources.cover(source(of: bytes))
        }
        update(&message)
        messages[id] = message
        change.revise(id)
    }

    func revise(_ id: ProtocolMessage.ID, adding provenance: Provenance) {
        revise(id) { message in
            for source in provenance.sources {
                message.sources.cover(source)
            }
        }
    }

    func pair(_ request: ProtocolMessage.ID, with response: ProtocolMessage.ID) {
        revise(request) { $0.partner = response }
        revise(response) { $0.partner = request }
    }

    func takeOutOfSync(
        _ bytes: ArraySlice<UInt8>, into card: inout ProtocolMessage.ID?, in lane: LaneKey, protocol streamProtocol: StreamProtocol
    ) {
        let id =
            card ?? beginMessage(.notification, headline: "Bytes out of sync", in: lane, protocol: streamProtocol, covering: bytes.indices)
        revise(id, covering: card == nil ? nil : bytes.indices) { $0.appendBody(bytes) }
        card = id
    }

    func switchLane(_ lane: LaneKey, to mode: LaneMode) {
        currentDissection.switchLane(lane, to: mode, log: self)
    }

    func framing(of lane: LaneKey) -> PatternPlacement? {
        currentDissection.framing(of: lane)
    }

    func source(of bytes: Range<Int>) -> ProtocolMessage.Source {
        ProtocolMessage.Source(eventID: current.id, eventIndex: current.index, bytes: bytes)
    }

    private func allocateID() -> ConversationEntryID {
        let id = nextID
        nextID += 1
        order.append(id)
        return id
    }

    private func firstEventIndex(of id: ConversationEntryID) -> Int {
        messages[id]?.firstEventIndex ?? events[id]?.index ?? 0
    }

    private func dropOrKeep(_ id: ConversationEntryID, through index: Int, keeping survivors: inout [ConversationEntryID]) {
        if let message = messages[id] {
            guard message.lastEventIndex <= index else {
                survivors.append(id)
                return
            }
            messages[id] = nil
            for source in message.sources {
                carriedBytes[source.eventID] = nil
            }
            forget(entryOf: message.streamID)
        } else if let event = events.removeValue(forKey: id), let streamID = event.traffic?.streamID {
            forget(entryOf: streamID)
        }
        change.removed.append(id)
    }

    private func forget(entryOf streamID: UUID) {
        guard var stream = streams[streamID] else { return }
        stream.entryCount -= 1
        streams[streamID] = stream.entryCount == 0 && !stream.isOpen ? nil : stream
    }

    private func publish() {
        guard !change.isEmpty else { return }
        let published = change
        change = ConversationChange()
        observers.removeAll { $0.observer == nil }
        for observer in observers {
            observer.observer?.conversationsChanged(published, in: self)
        }
    }
}

public typealias ConversationEntryID = Int

public enum ConversationEntry: Sendable {
    case message(ProtocolMessage)
    case event(id: ConversationEntryID, RuntimeEvent)

    public var id: ConversationEntryID {
        switch self {
        case .message(let message): return message.id
        case .event(let id, _): return id
        }
    }

    public var streamID: UUID? {
        switch self {
        case .message(let message): return message.streamID
        case .event(_, let event): return event.traffic?.streamID
        }
    }

    public var start: Date {
        switch self {
        case .message(let message): return message.start
        case .event(_, let event): return event.timestamp
        }
    }

    public var eventIDs: [RuntimeEvent.ID] {
        switch self {
        case .message(let message):
            var seen = Set<RuntimeEvent.ID>()
            return message.sources.map(\.eventID).filter { seen.insert($0).inserted }
        case .event(_, let event):
            return [event.id]
        }
    }
}

public struct ConversationStream: Identifiable, Sendable {
    public let id: UUID
    public internal(set) var label: String
    public let source: RuntimeEvent.Source
    public let sessionID: UUID?
    public let order: Int
    public let opened: Date
    public internal(set) var streamProtocol: StreamProtocol?
    public let messageProtocol: String?
    public internal(set) var local: StreamEndpoint?
    public internal(set) var remote: StreamEndpoint?
    public internal(set) var isOpen = true
    var entryCount = 0

    public var caption: String? {
        let parts = [messageProtocol ?? streamProtocol?.displayName, route].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " \u{00b7} ")
    }

    public var route: String? {
        switch (local, remote) {
        case (let local?, let remote?): return "\(local) \u{2192} \(remote)"
        case (let local?, nil): return "\(local) \u{2192}"
        case (nil, let remote?): return "\u{2192} \(remote)"
        case (nil, nil): return nil
        }
    }
}

public struct ConversationChange: Sendable {
    public internal(set) var added: [ConversationEntryID] = []
    public internal(set) var revised: Set<ConversationEntryID> = []
    public internal(set) var removed: [ConversationEntryID] = []
    public internal(set) var streams: Set<UUID> = []
    public internal(set) var isReset = false
    private var addedIDs: Set<ConversationEntryID> = []

    var isEmpty: Bool {
        added.isEmpty && revised.isEmpty && removed.isEmpty && streams.isEmpty && !isReset
    }

    mutating func add(_ id: ConversationEntryID) {
        added.append(id)
        addedIDs.insert(id)
    }

    mutating func revise(_ id: ConversationEntryID) {
        if !addedIDs.contains(id) {
            revised.insert(id)
        }
    }
}

@MainActor
protocol ConversationObserver: AnyObject {
    func conversationsChanged(_ change: ConversationChange, in log: ConversationLog)
}

private struct WeakObserver {
    weak var observer: (any ConversationObserver)?
}

struct Provenance {
    private(set) var start: Date?
    private(set) var sources: [ProtocolMessage.Source] = []

    @MainActor
    mutating func add(_ bytes: Range<Int>, of log: ConversationLog) {
        guard !bytes.isEmpty else { return }
        if start == nil {
            start = log.current.timestamp
        }
        sources.cover(log.source(of: bytes))
    }

    mutating func append(_ other: Provenance) {
        if start == nil {
            start = other.start
        }
        for source in other.sources {
            sources.cover(source)
        }
    }
}

extension Array where Element == ProtocolMessage.Source {
    mutating func cover(_ source: Element) {
        if let last = self.last, last.eventID == source.eventID, last.bytes.upperBound == source.bytes.lowerBound {
            self[count - 1].bytes = last.bytes.lowerBound..<source.bytes.upperBound
        } else {
            append(source)
        }
    }
}
