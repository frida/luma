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

    @ObservationIgnored public var onEventsAppended: ((@MainActor (ArraySlice<RuntimeEvent>) -> Void))?
    @ObservationIgnored public var onEventUpdated: ((@MainActor (RuntimeEvent) -> Void))?
    @ObservationIgnored public var onEventsCleared: ((@MainActor () -> Void))?
    @ObservationIgnored public var onEventsToPersist: ((@MainActor ([RuntimeEvent]) -> Void))?
    @ObservationIgnored private var summaries: [RuntimeEvent.ID: EventSummary] = [:]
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
        lastUpdated = revised
        updateVersion &+= 1
        pendingPersist.append(revised)
        persistPending()
        onEventUpdated?(revised)
    }

    public func restore(_ events: [RuntimeEvent]) {
        self.events = Array(events.suffix(maxInMemory))
        summaries.removeAll()
        totalReceived = events.count
        nextIndex = (events.last?.index ?? 0) + 1
        flushVersion &+= 1
    }

    public func clear() {
        arrived.removeAll()
        events.removeAll()
        summaries.removeAll()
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
            if events.count > maxInMemory {
                let excess = events.count - maxInMemory
                for evicted in events.prefix(excess) {
                    summaries.removeValue(forKey: evicted.id)
                }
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
