import Foundation

@MainActor
final class FallbackDissector: ProtocolDissector {
    private var latest: [LaneKey: ProtocolMessage.ID] = [:]

    func take(_ bytes: ArraySlice<UInt8>, at position: Int, in lane: LaneKey, log: ConversationLog) -> Handoff? {
        if let framing = log.framing(of: lane) {
            takeFrames(bytes, framedBy: framing, in: lane, log: log)
        } else {
            addCard(bytes, headline: packetHeadline(of: bytes, in: log.current), in: lane, log: log)
        }
        return nil
    }

    func lose(_ count: Int, in lane: LaneKey, log: ConversationLog) {
        guard let id = latest[lane] else { return }
        log.revise(id) { $0.loseBody(count) }
    }

    func end(_ lane: LaneKey, log: ConversationLog) {
        latest[lane] = nil
    }

    private func takeFrames(_ bytes: ArraySlice<UInt8>, framedBy framing: PatternPlacement, in lane: LaneKey, log: ConversationLog) {
        let event = log.current!
        let starts = event.placements
            .filter { $0.sourceID == framing.sourceID && $0.typeName == framing.typeName && bytes.indices.contains($0.offset) }
            .map(\.offset)
            .sorted()
        var leadStart = bytes.startIndex
        let leadEnd = starts.first ?? bytes.endIndex
        if let continuation = event.traffic?.continuation, let id = latest[lane], leadStart == 0 {
            let continued = bytes[..<min(continuation.length, leadEnd)]
            log.revise(id, covering: continued.indices) { $0.appendBody(continued) }
            leadStart = continued.endIndex
        }
        if leadStart < leadEnd {
            let lead = bytes[leadStart..<leadEnd]
            addCard(lead, headline: packetHeadline(of: lead, in: event), in: lane, log: log)
        }
        for (i, start) in starts.enumerated() {
            let end = i + 1 < starts.count ? starts[i + 1] : bytes.endIndex
            addCard(bytes[start..<end], headline: framing.typeName, in: lane, log: log)
        }
    }

    private func addCard(_ bytes: ArraySlice<UInt8>, headline: String, in lane: LaneKey, log: ConversationLog) {
        let id = log.beginMessage(.notification, headline: headline, in: lane, protocol: nil, covering: bytes.indices)
        log.revise(id) { message in
            message.appendBody(bytes)
            message.settleBodyEncoding()
            message.finish()
        }
        latest[lane] = id
    }

    private func packetHeadline(of bytes: ArraySlice<UInt8>, in event: RuntimeEvent) -> String {
        if bytes.startIndex == 0, let details = event.trafficDetails {
            return details.summaryText
        }
        if let line = printableText(Data(bytes.prefix(256)))?.split(whereSeparator: \.isNewline).first {
            return String(line)
        }
        return bytes.count == 1 ? "1 byte" : "\(bytes.count) bytes"
    }
}
