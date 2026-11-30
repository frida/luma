import Foundation
import Observation

@Observable
@MainActor
public final class EventLog {
    public private(set) var events: [RuntimeEvent] = []
    public private(set) var totalReceived: Int = 0
    public private(set) var flushVersion: Int = 0
    public private(set) var updateVersion: Int = 0
    public private(set) var lastUpdated: RuntimeEvent?

    public let maxInMemory: Int
    @ObservationIgnored public let conversations = ConversationLog()

    @ObservationIgnored public var onEventsAppended: ((@MainActor (ArraySlice<RuntimeEvent>) -> Void))?
    @ObservationIgnored public var onEventUpdated: ((@MainActor (RuntimeEvent) -> Void))?
    @ObservationIgnored public var onEventsCleared: ((@MainActor () -> Void))?
    @ObservationIgnored public var onEventsToPersist: ((@MainActor ([RuntimeEvent]) -> Void))?
    @ObservationIgnored private var summaries: [RuntimeEvent.ID: EventSummary] = [:]
    @ObservationIgnored private var transfers = TransferIndex()
    @ObservationIgnored private var arrived: [RuntimeEvent] = []
    @ObservationIgnored private var pendingPersist: [RuntimeEvent] = []
    @ObservationIgnored private var isFlushScheduled = false
    @ObservationIgnored private var droppedAtSource = 0
    @ObservationIgnored private var nextIndex = 1

    private static let flushInterval = Duration.milliseconds(100)

    public init(maxInMemory: Int = 10_000) {
        self.maxInMemory = maxInMemory
    }

    public var notShown: String? {
        let earlier = totalReceived - events.count
        return earlier > 0 ? "\(earlier.formatted()) earlier events not shown" : nil
    }

    public func append(_ event: RuntimeEvent) {
        var numbered = event
        numbered.index = nextIndex
        nextIndex += 1
        arrived.append(numbered)
        scheduleFlush()
    }

    public func countDroppedAtSource(_ count: Int) {
        droppedAtSource += count
        scheduleFlush()
    }

    public func event(id: RuntimeEvent.ID) -> RuntimeEvent? {
        arrived.last { $0.id == id } ?? events.last { $0.id == id }
    }

    public func events(inStream streamID: UUID) -> [RuntimeEvent] {
        events.filter { $0.traffic?.streamID == streamID }
    }

    public func bytesContinuingFrames(placedIn event: RuntimeEvent) -> [UInt8] {
        guard let traffic = event.traffic, let data = event.data, data.count == traffic.length,
            let later = transfers.transfers(after: event)
        else { return [] }
        let frameStarts = frameStarts(placedIn: event)
        var bytes: [UInt8] = []
        var frameStart: Int?
        var expectedPosition = traffic.position + traffic.length
        for transfer in later {
            let piece = events[transfers.offset(of: transfer)]
            guard let pieceTraffic = piece.traffic, let continuation = pieceTraffic.continuation,
                frameStart.map({ $0 == continuation.frameStart }) ?? frameStarts.contains(continuation.frameStart),
                pieceTraffic.position == expectedPosition, let pieceData = piece.data
            else { break }
            frameStart = continuation.frameStart
            bytes += pieceData[..<continuation.length]
            guard pieceData.count == pieceTraffic.length else { break }
            expectedPosition += pieceTraffic.length
        }
        return bytes
    }

    public func mayContinueFrames(placedIn event: RuntimeEvent) -> Bool {
        guard !event.placements.isEmpty, let traffic = event.traffic, let latest = transfers.latest(in: traffic.direction) else {
            return false
        }
        let last = events[transfers.offset(of: latest)]
        guard last.id != event.id else { return true }
        guard let lastTraffic = last.traffic, let continuation = lastTraffic.continuation else { return false }
        return continuation.length == lastTraffic.length && frameStarts(placedIn: event).contains(continuation.frameStart)
    }

    public func continuesFrames(placedIn event: RuntimeEvent, in arrivals: ArraySlice<RuntimeEvent>) -> Bool {
        let direction = event.traffic!.direction
        let frameStarts = frameStarts(placedIn: event)
        return arrivals.contains { arrival in
            guard let traffic = arrival.traffic, let continuation = traffic.continuation else { return false }
            return traffic.direction == direction && frameStarts.contains(continuation.frameStart)
        }
    }

    private func frameStarts(placedIn event: RuntimeEvent) -> Set<Int> {
        Set(event.placements.map { event.traffic!.position + $0.offset })
    }

    public func continuation(of event: RuntimeEvent) -> FrameContinuation? {
        guard let traffic = event.traffic, let continuation = traffic.continuation else { return nil }
        return FrameContinuation(length: continuation.length, origin: origin(ofFrameAt: continuation.frameStart, in: traffic.direction))
    }

    private func origin(ofFrameAt frameStart: Int, in direction: RuntimeEvent.Traffic.Direction) -> FrameContinuation.Origin? {
        guard let transfer = transfers.transfer(holding: frameStart, in: direction) else { return nil }
        let origin = events[transfers.offset(of: transfer)]
        guard let traffic = origin.traffic, frameStart < traffic.position + traffic.length else { return nil }
        return FrameContinuation.Origin(id: origin.id, index: origin.index)
    }

    func summary(of event: RuntimeEvent, making summarize: (RuntimeEvent) -> EventSummary) -> EventSummary {
        if let cached = summaries[event.id], cached.revision == event.revision {
            return cached
        }
        let summary = summarize(event)
        summaries[event.id] = summary
        return summary
    }

    public func update(_ event: RuntimeEvent) {
        if let index = arrived.lastIndex(where: { $0.id == event.id }) {
            var revised = event
            revised.index = arrived[index].index
            revised.revision = arrived[index].revision &+ 1
            arrived[index] = revised
            return
        }
        guard let index = events.lastIndex(where: { $0.id == event.id }) else { return }
        var revised = event
        revised.index = events[index].index
        revised.revision = events[index].revision &+ 1
        events[index] = revised
        conversations.placementsChanged(in: revised)
        lastUpdated = revised
        updateVersion &+= 1
        pendingPersist.append(revised)
        persistPending()
        onEventUpdated?(revised)
    }

    public func restore(_ events: [RuntimeEvent]) {
        self.events = Array(events.suffix(maxInMemory))
        summaries.removeAll()
        transfers = TransferIndex()
        transfers.note(self.events)
        conversations.reset()
        conversations.take(self.events)
        totalReceived = events.count
        nextIndex = (events.last?.index ?? 0) + 1
        flushVersion &+= 1
    }

    public func clear() {
        arrived.removeAll()
        events.removeAll()
        summaries.removeAll()
        transfers = TransferIndex()
        conversations.reset()
        pendingPersist.removeAll()
        totalReceived = 0
        nextIndex = 1
        flushVersion = 0
        isFlushScheduled = false
        onEventsCleared?()
    }

    public func flushNow() {
        isFlushScheduled = false
        flush()
    }

    private func scheduleFlush() {
        guard !isFlushScheduled else { return }
        isFlushScheduled = true

        Task { [weak self] in
            try? await Task.sleep(for: Self.flushInterval)
            self?.flush()
        }
    }

    private func flush() {
        isFlushScheduled = false
        if !arrived.isEmpty {
            let batch = arrived
            arrived.removeAll(keepingCapacity: true)
            events.append(contentsOf: batch)
            transfers.note(batch)
            conversations.take(batch)
            if events.count > maxInMemory {
                let excess = events.count - maxInMemory
                for evicted in events.prefix(excess) {
                    summaries.removeValue(forKey: evicted.id)
                }
                transfers.evict(events.prefix(excess))
                conversations.evict(through: events[excess - 1].index)
                events.removeFirst(excess)
            }
            pendingPersist.append(contentsOf: batch)
            totalReceived += batch.count
            flushVersion &+= 1
            onEventsAppended?(events.suffix(batch.count))
        }
        if droppedAtSource > 0 {
            totalReceived += droppedAtSource
            droppedAtSource = 0
        }
        persistPending()
    }

    private func persistPending() {
        guard !pendingPersist.isEmpty else { return }
        let batch = pendingPersist
        pendingPersist.removeAll(keepingCapacity: true)
        onEventsToPersist?(batch)
    }
}

public struct FrameContinuation: Equatable, Sendable {
    public let length: Int
    public let origin: Origin?

    public struct Origin: Equatable, Sendable {
        public let id: RuntimeEvent.ID
        public let index: Int
    }
}

private struct TransferIndex {
    private var directions: [RuntimeEvent.Traffic.Direction: [Transfer]] = [:]
    private var appended = 0
    private var evicted = 0

    struct Transfer {
        let sequence: Int
        let index: Int
        let position: Int
    }

    mutating func note(_ events: [RuntimeEvent]) {
        for event in events {
            if let traffic = event.traffic, traffic.carriesBytes {
                directions[traffic.direction, default: []].append(Transfer(sequence: appended, index: event.index, position: traffic.position))
            }
            appended += 1
        }
    }

    mutating func evict(_ events: ArraySlice<RuntimeEvent>) {
        var counts: [RuntimeEvent.Traffic.Direction: Int] = [:]
        for traffic in events.compactMap(\.traffic) where traffic.carriesBytes {
            counts[traffic.direction, default: 0] += 1
        }
        for (direction, count) in counts {
            directions[direction]!.removeFirst(count)
            if directions[direction]!.isEmpty {
                directions[direction] = nil
            }
        }
        evicted += events.count
    }

    func offset(of transfer: Transfer) -> Int {
        transfer.sequence - evicted
    }

    func transfers(after event: RuntimeEvent) -> ArraySlice<Transfer>? {
        guard let transfers = directions[event.traffic!.direction] else { return nil }
        let slot = transfers.partitioningIndex { $0.index >= event.index }
        guard slot < transfers.endIndex, transfers[slot].index == event.index else { return nil }
        return transfers[(slot + 1)...]
    }

    func latest(in direction: RuntimeEvent.Traffic.Direction) -> Transfer? {
        directions[direction]?.last
    }

    func transfer(holding position: Int, in direction: RuntimeEvent.Traffic.Direction) -> Transfer? {
        guard let transfers = directions[direction] else { return nil }
        let slot = transfers.partitioningIndex { $0.position > position }
        return slot > transfers.startIndex ? transfers[slot - 1] : nil
    }
}

extension RuntimeEvent.Traffic {
    fileprivate var carriesBytes: Bool {
        (kind == .sent || kind == .received) && message == nil
    }
}

extension RandomAccessCollection {
    func partitioningIndex(where belongsInSecondPartition: (Element) -> Bool) -> Index {
        var low = startIndex
        var count = distance(from: low, to: endIndex)
        while count > 0 {
            let half = count / 2
            let middle = index(low, offsetBy: half)
            if belongsInSecondPartition(self[middle]) {
                count = half
            } else {
                low = index(after: middle)
                count -= half + 1
            }
        }
        return low
    }
}
