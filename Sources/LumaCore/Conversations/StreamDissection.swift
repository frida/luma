import Foundation

@MainActor
final class StreamDissection {
    let streamID: UUID
    private(set) var streamProtocol: StreamProtocol?
    private let declared: StreamProtocol?
    private var lanes: [LaneKey: Lane] = [:]
    private var dissectors: [DissectorKey: any ProtocolDissector] = [:]

    private struct Lane {
        var mode: LaneMode
        var expected = 0
        var framing: PatternPlacement?
    }

    private struct DissectorKey: Hashable {
        let mode: LaneMode
        let channel: Int?
    }

    init(streamID: UUID, declared: StreamProtocol?) {
        self.streamID = streamID
        self.streamProtocol = declared
        self.declared = declared
    }

    func take(_ event: RuntimeEvent, traffic: RuntimeEvent.Traffic, log: ConversationLog) {
        let key = LaneKey(direction: traffic.kind == .sent ? .sent : .received, channel: traffic.channel)
        var lane = lanes[key] ?? Lane(mode: declared.map(LaneMode.dissected) ?? .undecided)
        var switchOffset = 0
        switch traffic.framing {
        case .frames(let frames):
            lane.framing = frames
            switchOffset = frames.offset
        case .ended:
            lane.framing = nil
        case nil:
            break
        }
        let gap = traffic.position - lane.expected
        lane.expected = traffic.position + traffic.length
        lanes[key] = lane
        if gap > 0 {
            lose(gap, in: key, log: log)
        }
        let bytes = (event.data ?? [])[...]
        let switchAt = traffic.streamProtocol == nil ? traffic.length : min(switchOffset, traffic.length)
        feed(bytes[..<min(switchAt, bytes.count)], at: traffic.position, in: key, log: log)
        if switchAt > bytes.count {
            lose(switchAt - bytes.count, in: key, log: log)
        }
        guard let switched = traffic.streamProtocol else { return }
        switchLane(key, to: .dissected(switched), log: log)
        feed(bytes[min(switchAt, bytes.count)...], at: traffic.position, in: key, log: log)
        let cut = traffic.length - max(switchAt, bytes.count)
        if cut > 0 {
            lose(cut, in: key, log: log)
        }
    }

    func end(log: ConversationLog) {
        for (key, lane) in lanes {
            dissectors[DissectorKey(mode: lane.mode, channel: dissectorChannel(of: lane.mode, in: key))]?.end(key, log: log)
        }
    }

    func switchLane(_ key: LaneKey, to mode: LaneMode, log: ConversationLog) {
        guard let lane = lanes[key], lane.mode != mode else { return }
        if let previous = dissectors[DissectorKey(mode: lane.mode, channel: dissectorChannel(of: lane.mode, in: key))] {
            previous.end(key, log: log)
        }
        set(mode, of: key)
    }

    func framing(of key: LaneKey) -> PatternPlacement? {
        lanes[key]?.framing
    }

    private func feed(_ bytes: ArraySlice<UInt8>, at position: Int, in key: LaneKey, log: ConversationLog) {
        var rest = bytes
        while !rest.isEmpty {
            if lanes[key]!.mode == .undecided {
                set(ProtocolSniffer.sniff(rest, at: position + rest.startIndex, in: key, opposite: lanes[key.opposite]?.mode), of: key)
            }
            let mode = lanes[key]!.mode
            guard let handoff = dissector(for: mode, in: key).take(rest, in: key, log: log) else {
                return
            }
            switchLane(key, to: handoff.mode, log: log)
            rest = rest[handoff.resumeAt...]
        }
    }

    private func set(_ mode: LaneMode, of key: LaneKey) {
        lanes[key]!.mode = mode
        if case .dissected(let learned) = mode {
            streamProtocol = learned
        }
    }

    private func lose(_ count: Int, in key: LaneKey, log: ConversationLog) {
        let mode = lanes[key]!.mode
        guard mode != .undecided else { return }
        dissector(for: mode, in: key).lose(count, in: key, log: log)
    }

    private func dissector(for mode: LaneMode, in key: LaneKey) -> any ProtocolDissector {
        let dissectorKey = DissectorKey(mode: mode, channel: dissectorChannel(of: mode, in: key))
        if let existing = dissectors[dissectorKey] {
            return existing
        }
        let made = makeDissector(for: mode)
        dissectors[dissectorKey] = made
        return made
    }

    private func dissectorChannel(of mode: LaneMode, in key: LaneKey) -> Int? {
        mode == .dissected(.http3) ? nil : key.channel
    }

    private func makeDissector(for mode: LaneMode) -> any ProtocolDissector {
        switch mode {
        case .dissected(.http1):
            return HTTP1Dissector()
        case .dissected(.http2):
            return HTTP2Dissector()
        case .dissected(.webSocket):
            return WebSocketDissector()
        case .dissected(.http3):
            return HTTP3Dissector()
        case .undecided, .fallback:
            return FallbackDissector()
        }
    }
}

struct LaneKey: Hashable {
    let direction: StreamDirection
    let channel: Int?

    var opposite: LaneKey {
        LaneKey(direction: direction.opposite, channel: channel)
    }
}

enum LaneMode: Hashable {
    case undecided
    case dissected(StreamProtocol)
    case fallback
}

struct Handoff {
    let resumeAt: Int
    let mode: LaneMode
}

@MainActor
protocol ProtocolDissector: AnyObject {
    func take(_ bytes: ArraySlice<UInt8>, in lane: LaneKey, log: ConversationLog) -> Handoff?
    func lose(_ count: Int, in lane: LaneKey, log: ConversationLog)
    func end(_ lane: LaneKey, log: ConversationLog)
}
