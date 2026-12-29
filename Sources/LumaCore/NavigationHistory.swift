import Foundation
import Observation

@Observable
@MainActor
public final class NavigationHistory<Place: Hashable> {
    public struct Entry {
        public let place: Place
        public let spot: NavigationSpot?
    }

    public struct Restoration: Equatable {
        public let place: Place
        public let spot: NavigationSpot
    }

    public private(set) var backEntries: [Entry] = []
    public private(set) var forwardEntries: [Entry] = []
    public private(set) var restoration: Restoration?

    @ObservationIgnored private var spots: [Place: NavigationSpot] = [:]
    @ObservationIgnored private var arrival: Place?

    public init() {}

    public var canGoBack: Bool { !backEntries.isEmpty }
    public var canGoForward: Bool { !forwardEntries.isEmpty }

    public func didMove(from origin: Place?, to destination: Place) {
        let isArrival = arrival == destination
        arrival = nil
        guard !isArrival, let origin, origin != destination else { return }
        record(leaving: origin)
    }

    public func willJump(within place: Place) {
        record(leaving: place)
    }

    public func note(_ spot: NavigationSpot, at place: Place) {
        spots[place] = spot
    }

    public func spot(at place: Place) -> NavigationSpot? {
        spots[place]
    }

    public func goBack(from current: Place, skipping isGone: (Place) -> Bool) -> Place? {
        guard let entry = Self.popLiveEntry(from: &backEntries, skipping: isGone) else { return nil }
        forwardEntries.append(snapshot(of: current))
        return arrive(at: entry, from: current)
    }

    public func goForward(from current: Place, skipping isGone: (Place) -> Bool) -> Place? {
        guard let entry = Self.popLiveEntry(from: &forwardEntries, skipping: isGone) else { return nil }
        backEntries.append(snapshot(of: current))
        return arrive(at: entry, from: current)
    }

    public func takeRestoration(for place: Place) -> NavigationSpot? {
        guard let restoration, restoration.place == place else { return nil }
        self.restoration = nil
        return restoration.spot
    }

    private func record(leaving place: Place) {
        backEntries.append(snapshot(of: place))
        if backEntries.count > Self.depth {
            backEntries.removeFirst(backEntries.count - Self.depth)
        }
        forwardEntries.removeAll()
    }

    private func snapshot(of place: Place) -> Entry {
        Entry(place: place, spot: spots[place])
    }

    private func arrive(at entry: Entry, from current: Place) -> Place {
        if entry.place != current {
            arrival = entry.place
        }
        restoration = entry.spot.map { Restoration(place: entry.place, spot: $0) }
        return entry.place
    }

    private static func popLiveEntry(from entries: inout [Entry], skipping isGone: (Place) -> Bool) -> Entry? {
        while let entry = entries.popLast() {
            if !isGone(entry.place) {
                return entry
            }
        }
        return nil
    }

    private static var depth: Int { 100 }
}

public enum NavigationSpot: Hashable, Sendable {
    case trace(TraceSpot)
}

public struct TraceSpot: Hashable, Sendable {
    public var callIndex: Int
    public var block: UInt64?
    public var viewport: GraphViewport?
    public var timeline: FlameChartViewport?

    public init(callIndex: Int, block: UInt64? = nil, viewport: GraphViewport? = nil, timeline: FlameChartViewport? = nil) {
        self.callIndex = callIndex
        self.block = block
        self.viewport = viewport
        self.timeline = timeline
    }
}

public struct FlameChartViewport: Hashable, Sendable {
    public var window: EntryWindow?
    public var depthOffset: Double

    public struct EntryWindow: Hashable, Sendable {
        public var start: Double
        public var count: Double

        public init(start: Double, count: Double) {
            self.start = start
            self.count = count
        }
    }

    public init(window: EntryWindow?, depthOffset: Double) {
        self.window = window
        self.depthOffset = depthOffset
    }
}

public struct GraphViewport: Hashable, Sendable {
    public var x: Double
    public var y: Double
    public var zoom: Double

    public init(x: Double, y: Double, zoom: Double) {
        self.x = x
        self.y = y
        self.zoom = zoom
    }
}
